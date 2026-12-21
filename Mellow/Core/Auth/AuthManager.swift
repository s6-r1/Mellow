import Foundation
import Observation

enum QRScanOutcome: Sendable, Equatable {
    case decodedAutoLogin(siteURL: URL, userID: Int, qrLoginKey: String)
    case decodedDirectToken(siteURL: URL?, siteSignature: String?, tokenPreview: String)
    case detectedSiteURLOnly(siteURL: URL)
}

@MainActor
@Observable
final class AuthManager {
    private(set) var accounts: [MoodleAccount] = []
    private(set) var activeAccountID: String?
    private(set) var sessionVersion: Int = 0

    var isProcessingAuth = false
    var authErrorMessage: String?
    var lastQRScanOutcome: QRScanOutcome?
    var pendingSiteURLString = ""

    var rememberLoginInfo: Bool {
        didSet {
            userDefaults.set(rememberLoginInfo, forKey: Self.rememberLoginInfoStorageKey)
        }
    }

    private(set) var lastPortalURLString: String
    private(set) var lastPreferredTabRawValue: String?

    private let apiClient: any MoodleAPIClientProtocol
    private let keychain: any KeychainStoring
    private let scanner: QRCodeScanner
    private let parser: MoodleQRPayloadParser
    private let ssoSession: SSOWebAuthSession
    private let userDefaults: UserDefaults

    private static let accountsStorageKey = "mellow.savedAccounts.v1"
    private static let activeAccountStorageKey = "mellow.activeAccountID.v1"
    private static let lastPortalURLStorageKey = "mellow.lastPortalURL.v1"
    private static let lastPreferredTabStorageKey = "mellow.lastLoginTab.v1"
    private static let rememberLoginInfoStorageKey = "mellow.rememberLoginInfo.v1"

    var activeAccount: MoodleAccount? {
        guard let activeAccountID else { return nil }
        return accounts.first(where: { $0.id == activeAccountID })
    }

    var isSignedIn: Bool {
        activeAccount != nil
    }

    init(
        apiClient: any MoodleAPIClientProtocol = MoodleAPIClient(),
        keychain: any KeychainStoring = KeychainStore(),
        scanner: QRCodeScanner = QRCodeScanner(),
        parser: MoodleQRPayloadParser = MoodleQRPayloadParser(),
        ssoSession: SSOWebAuthSession = SSOWebAuthSession(),
        userDefaults: UserDefaults = .standard
    ) {
        self.apiClient = apiClient
        self.keychain = keychain
        self.scanner = scanner
        self.parser = parser
        self.ssoSession = ssoSession
        self.userDefaults = userDefaults

        if userDefaults.object(forKey: Self.rememberLoginInfoStorageKey) != nil {
            self.rememberLoginInfo = userDefaults.bool(forKey: Self.rememberLoginInfoStorageKey)
        } else {
            self.rememberLoginInfo = true
        }
        self.lastPortalURLString = userDefaults.string(forKey: Self.lastPortalURLStorageKey) ?? ""
        self.lastPreferredTabRawValue = userDefaults.string(forKey: Self.lastPreferredTabStorageKey)

        loadPersistedAccounts()

        if self.lastPortalURLString.isEmpty {
            if let existingPortal = accounts.compactMap(\.portalURL).first?.absoluteString {
                self.lastPortalURLString = existingPortal
            } else if let existingSite = accounts.first?.siteURL.absoluteString {
                self.lastPortalURLString = existingSite
            }
        }
        if !self.lastPortalURLString.isEmpty {
            self.pendingSiteURLString = self.lastPortalURLString
        }
    }

    func switchAccount(to accountID: String) {
        guard accounts.contains(where: { $0.id == accountID }) else { return }
        activeAccountID = accountID
        userDefaults.set(accountID, forKey: Self.activeAccountStorageKey)
    }

    func signOut(accountID: String) {
        accounts.removeAll { $0.id == accountID }
        if activeAccountID == accountID {
            activeAccountID = accounts.first?.id
        }
        persistAccounts()
        Task {
            try? await keychain.deleteCredentials(for: accountID)
        }
    }

    func signOutAll() {
        let removedIDs = accounts.map(\.id)
        accounts.removeAll()
        activeAccountID = nil
        persistAccounts()
        Task {
            for accountID in removedIDs {
                try? await keychain.deleteCredentials(for: accountID)
            }
        }
    }

    func markAccountSynced(accountID: String, date: Date = .now) {
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else { return }
        accounts[index].lastSyncedAt = date
        persistAccounts()
    }

    func credentials(for accountID: String) async throws -> KeychainCredentials {
        try await keychain.loadCredentials(for: accountID)
    }

    func rememberLastPortalURL(_ url: URL) {
        let value = url.absoluteString
        lastPortalURLString = value
        pendingSiteURLString = value
        userDefaults.set(value, forKey: Self.lastPortalURLStorageKey)
    }

    func rememberSelectedLoginTab(_ rawValue: String) {
        lastPreferredTabRawValue = rawValue
        userDefaults.set(rawValue, forKey: Self.lastPreferredTabStorageKey)
    }

    func savePortalLoginInfo(
        portalURL: URL,
        additionalHosts: [String] = [],
        username: String,
        password: String,
        cookies: [CodableHTTPCookie] = []
    ) async {
        let hosts = Self.normalizedHosts(from: portalURL, extra: additionalHosts)
        guard !hosts.isEmpty else { return }

        let existing = await loadSavedPortalLogin(for: hosts)
        let resolvedUsername = username.isEmpty ? (existing?.username ?? "") : username
        let resolvedPassword = password.isEmpty ? (existing?.password ?? "") : password
        let mergedCookies = CodableHTTPCookie.merge(existing: existing?.cookies ?? [], incoming: cookies)

        let record = SavedPortalLogin(
            portalURL: portalURL,
            username: resolvedUsername,
            password: resolvedPassword,
            cookies: mergedCookies,
            updatedAt: .now
        )

        for host in hosts {
            try? await keychain.savePortalLogin(record, for: host)
        }
    }

    func loadSavedPortalLogin(for hosts: [String]) async -> SavedPortalLogin? {
        for rawHost in hosts {
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !host.isEmpty else { continue }
            if let record = try? await keychain.loadPortalLogin(for: host) {
                return record
            }
        }
        return nil
    }

    func deleteSavedPortalLogin(for hosts: [String]) async {
        for rawHost in hosts {
            let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !host.isEmpty else { continue }
            try? await keychain.deletePortalLogin(for: host)
        }
    }

    func clearErrors() {
        authErrorMessage = nil
    }

    func processQRImageData(_ data: Data) async {
        isProcessingAuth = true
        authErrorMessage = nil
        lastQRScanOutcome = nil
        defer { isProcessingAuth = false }

        do {
            let rawString = try await scanner.scanFirstQRPayload(from: data)
            let payload = try parser.parse(rawString)
            try await handleDecodedQRPayload(payload)
        } catch {
            authErrorMessage = error.localizedDescription
        }
    }

    func processQRImageFile(_ url: URL) async {
        isProcessingAuth = true
        authErrorMessage = nil
        lastQRScanOutcome = nil
        defer { isProcessingAuth = false }

        do {
            let rawString = try await scanner.scanFirstQRPayload(from: url)
            let payload = try parser.parse(rawString)
            try await handleDecodedQRPayload(payload)
        } catch {
            authErrorMessage = error.localizedDescription
        }
    }

    func signInDirect(
        siteURLString: String,
        username: String,
        password: String,
        saveLoginInfo: Bool? = nil
    ) async {
        isProcessingAuth = true
        authErrorMessage = nil
        defer { isProcessingAuth = false }

        let shouldSave = saveLoginInfo ?? rememberLoginInfo

        do {
            let siteURL = try validateSiteURL(siteURLString)
            rememberLastPortalURL(siteURL)
            let tokens = try await apiClient.directLogin(
                siteURL: siteURL,
                username: username,
                password: password
            )
            try await completeLogin(
                siteURL: siteURL,
                token: tokens.token,
                privateToken: tokens.privatetoken,
                loginMethod: .directLogin,
                loginUsername: shouldSave ? username : nil,
                loginPassword: shouldSave ? password : nil
            )
            if shouldSave {
                let extraHosts = activeAccount.map { [$0.siteHost] } ?? []
                await savePortalLoginInfo(
                    portalURL: siteURL,
                    additionalHosts: extraHosts,
                    username: username,
                    password: password
                )
            }
        } catch {
            authErrorMessage = error.localizedDescription
        }
    }

    func signInWithSSO(siteURLString: String) async {
        isProcessingAuth = true
        authErrorMessage = nil
        defer { isProcessingAuth = false }

        do {
            let siteURL = try validateSiteURL(siteURLString)
            rememberLastPortalURL(siteURL)
            let tokens = try await ssoSession.authenticate(siteURL: siteURL)
            try await completeLogin(
                siteURL: siteURL,
                token: tokens.token,
                privateToken: tokens.privatetoken,
                portalURL: siteURL,
                loginMethod: .universitySSO
            )
        } catch {
            authErrorMessage = error.localizedDescription
        }
    }

    func signInWithCapturedTokens(
        siteURL: URL,
        token: String,
        privateToken: String?,
        portalURL: URL? = nil,
        portalCookies: [CodableHTTPCookie]? = nil,
        loginMethod: MoodleLoginMethod = .portalWeb,
        loginUsername: String? = nil,
        loginPassword: String? = nil
    ) async throws {
        isProcessingAuth = true
        authErrorMessage = nil
        defer { isProcessingAuth = false }

        do {
            if let portalURL {
                rememberLastPortalURL(portalURL)
            }
            try await completeLogin(
                siteURL: siteURL,
                token: token,
                privateToken: privateToken,
                portalURL: portalURL,
                portalCookies: portalCookies,
                loginMethod: loginMethod,
                loginUsername: loginUsername,
                loginPassword: loginPassword
            )
        } catch {
            authErrorMessage = error.localizedDescription
            throw error
        }
    }

    func signInWithPortalQRPayload(
        _ rawPayload: String,
        fallbackSiteURL: URL,
        portalURL: URL? = nil,
        portalCookies: [CodableHTTPCookie]? = nil,
        loginUsername: String? = nil,
        loginPassword: String? = nil
    ) async throws {
        isProcessingAuth = true
        authErrorMessage = nil
        defer { isProcessingAuth = false }

        do {
            if let portalURL {
                rememberLastPortalURL(portalURL)
            }
            let parsed = try parser.parse(rawPayload)
            switch parsed {
            case .autoLogin(let siteURL, let qrLoginKey, let userID):
                let tokens = try await apiClient.exchangeQRLoginTokens(
                    siteURL: siteURL,
                    qrLoginKey: qrLoginKey,
                    userID: userID
                )
                try await completeLogin(
                    siteURL: siteURL,
                    token: tokens.token,
                    privateToken: tokens.privatetoken,
                    portalURL: portalURL,
                    portalCookies: portalCookies,
                    loginMethod: .portalWeb,
                    loginUsername: loginUsername,
                    loginPassword: loginPassword
                )
            case .directToken(let siteURL, _, let token, let privateToken):
                try await completeLogin(
                    siteURL: siteURL ?? fallbackSiteURL,
                    token: token,
                    privateToken: privateToken,
                    portalURL: portalURL,
                    portalCookies: portalCookies,
                    loginMethod: .portalWeb,
                    loginUsername: loginUsername,
                    loginPassword: loginPassword
                )
            case .siteURLOnly:
                throw MoodleAPIError.unauthorized
            }
        } catch {
            authErrorMessage = error.localizedDescription
            throw error
        }
    }

    func signInWithWebSession(
        siteURL: URL,
        cookies: [CodableHTTPCookie],
        portalCookies: [CodableHTTPCookie]? = nil,
        portalURL: URL? = nil,
        sesskey: String?,
        userID: Int,
        username: String,
        fullName: String,
        siteName: String,
        avatarURL: URL?,
        loginUsername: String? = nil,
        loginPassword: String? = nil
    ) async throws {
        isProcessingAuth = true
        authErrorMessage = nil
        defer { isProcessingAuth = false }

        let resolvedSiteURL = MoodleEndpoint.normalizeBaseURL(siteURL)
        let effectiveUserID = userID > 0 ? userID : Self.deterministicUserID(
            siteHost: resolvedSiteURL.host() ?? "",
            fullName: fullName
        )
        let accountID = MoodleAccount.makeAccountID(siteURL: resolvedSiteURL, userID: effectiveUserID)
        let existingCredentials = try? await keychain.loadCredentials(for: accountID)
        let existingAccount = accounts.first(where: { $0.id == accountID })

        let resolvedPortalURL = portalURL ?? existingAccount?.portalURL ?? existingCredentials?.portalURL
        if let resolvedPortalURL {
            rememberLastPortalURL(resolvedPortalURL)
        }

        let resolvedUsername = nonEmpty(username)
            ?? nonEmpty(loginUsername)
            ?? nonEmpty(existingAccount?.username, excluding: "portal-user")
            ?? nonEmpty(existingCredentials?.loginUsername)
            ?? "portal-user"

        let savedLoginUser = nonEmpty(loginUsername) ?? existingCredentials?.loginUsername
        let savedLoginPass = nonEmpty(loginPassword) ?? existingCredentials?.loginPassword

        let mergedPortalCookies = CodableHTTPCookie.merge(
            existing: existingCredentials?.portalCookies ?? [],
            incoming: portalCookies ?? cookies
        )
        let mergedMoodleCookies = CodableHTTPCookie.merge(
            existing: existingCredentials?.cookies ?? [],
            incoming: cookies
        )

        let account = MoodleAccount(
            siteURL: resolvedSiteURL,
            siteName: siteName.isEmpty ? (resolvedSiteURL.host() ?? "Moodle") : siteName,
            userID: effectiveUserID,
            username: resolvedUsername,
            fullName: fullName.isEmpty ? (existingAccount?.fullName ?? "Moodle Student") : fullName,
            avatarURL: avatarURL ?? existingAccount?.avatarURL,
            authKind: .webSession,
            lastSyncedAt: existingAccount?.lastSyncedAt,
            portalURL: resolvedPortalURL,
            loginMethod: .portalWeb
        )

        let credentials = KeychainCredentials(
            authKind: .webSession,
            siteURL: resolvedSiteURL,
            token: "",
            privateToken: nil,
            userID: effectiveUserID,
            cookies: mergedMoodleCookies,
            sesskey: sesskey,
            portalURL: resolvedPortalURL,
            portalCookies: mergedPortalCookies,
            loginUsername: savedLoginUser,
            loginPassword: savedLoginPass
        )
        try await keychain.saveCredentials(credentials, for: account.id)
        upsertAccount(account)
    }

    func validateSiteURL(_ rawString: String) throws -> URL {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MoodleAPIError.invalidBaseURL("Please enter your university Moodle URL.")
        }

        let withScheme: String
        if trimmed.contains("://") {
            withScheme = trimmed
        } else {
            withScheme = "https://\(trimmed)"
        }

        guard let url = URL(string: withScheme),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host(), !host.isEmpty else {
            throw MoodleAPIError.invalidBaseURL(trimmed)
        }

        return MoodleEndpoint.normalizeBaseURL(url)
    }

    private func handleDecodedQRPayload(_ payload: MoodleQRPayload) async throws {
        switch payload {
        case .autoLogin(let siteURL, let qrLoginKey, let userID):
            pendingSiteURLString = siteURL.absoluteString
            lastQRScanOutcome = .decodedAutoLogin(
                siteURL: siteURL,
                userID: userID,
                qrLoginKey: qrLoginKey
            )
            let tokens = try await apiClient.exchangeQRLoginTokens(
                siteURL: siteURL,
                qrLoginKey: qrLoginKey,
                userID: userID
            )
            try await completeLogin(
                siteURL: siteURL,
                token: tokens.token,
                privateToken: tokens.privatetoken,
                loginMethod: .qrScreenshot
            )

        case .directToken(let siteURL, let siteSignature, let token, let privateToken):
            if let siteURL {
                pendingSiteURLString = siteURL.absoluteString
            }
            let preview = String(token.prefix(8)) + "…"
            lastQRScanOutcome = .decodedDirectToken(
                siteURL: siteURL,
                siteSignature: siteSignature,
                tokenPreview: preview
            )
            let resolvedURL = try siteURL ?? validateSiteURL(pendingSiteURLString)
            try await completeLogin(
                siteURL: resolvedURL,
                token: token,
                privateToken: privateToken,
                loginMethod: .qrScreenshot
            )

        case .siteURLOnly(let siteURL):
            pendingSiteURLString = siteURL.absoluteString
            lastQRScanOutcome = .detectedSiteURLOnly(siteURL: siteURL)
        }
    }

    private func completeLogin(
        siteURL: URL,
        token: String,
        privateToken: String?,
        portalURL: URL? = nil,
        portalCookies: [CodableHTTPCookie]? = nil,
        loginMethod: MoodleLoginMethod = .mobileTokenFallback,
        loginUsername: String? = nil,
        loginPassword: String? = nil
    ) async throws {
        let siteInfo = try await apiClient.fetchSiteInfo(siteURL: siteURL, token: token)
        let resolvedSiteURL = URL(string: siteInfo.siteurl).map(MoodleEndpoint.normalizeBaseURL) ?? siteURL
        let avatarURL = siteInfo.userpictureurl.flatMap(URL.init(string:))
        let accountID = MoodleAccount.makeAccountID(siteURL: resolvedSiteURL, userID: siteInfo.userid)
        let existingCredentials = try? await keychain.loadCredentials(for: accountID)
        let existingAccount = accounts.first(where: { $0.id == accountID })

        let resolvedPortalURL = portalURL ?? existingAccount?.portalURL ?? existingCredentials?.portalURL
        let mergedPortalCookies: [CodableHTTPCookie]? = {
            let incoming = portalCookies ?? []
            let existing = existingCredentials?.portalCookies ?? []
            let merged = CodableHTTPCookie.merge(existing: existing, incoming: incoming)
            return merged.isEmpty ? nil : merged
        }()

        let savedLoginUser = nonEmpty(loginUsername)
            ?? nonEmpty(existingCredentials?.loginUsername)
            ?? nonEmpty(siteInfo.username)
        let savedLoginPass = nonEmpty(loginPassword) ?? existingCredentials?.loginPassword

        let account = MoodleAccount(
            siteURL: resolvedSiteURL,
            siteName: siteInfo.sitename,
            userID: siteInfo.userid,
            username: siteInfo.username,
            fullName: siteInfo.fullname,
            avatarURL: avatarURL,
            authKind: .mobileToken,
            lastSyncedAt: existingAccount?.lastSyncedAt,
            portalURL: resolvedPortalURL,
            loginMethod: loginMethod
        )

        let credentials = KeychainCredentials(
            authKind: .mobileToken,
            siteURL: resolvedSiteURL,
            token: token,
            privateToken: privateToken,
            userID: siteInfo.userid,
            cookies: existingCredentials?.cookies,
            sesskey: existingCredentials?.sesskey,
            portalURL: resolvedPortalURL,
            portalCookies: mergedPortalCookies,
            loginUsername: savedLoginUser,
            loginPassword: savedLoginPass
        )
        try await keychain.saveCredentials(credentials, for: account.id)

        upsertAccount(account)
    }

    private func upsertAccount(_ account: MoodleAccount) {
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        activeAccountID = account.id
        sessionVersion &+= 1
        persistAccounts()
    }

    private func loadPersistedAccounts() {
        migrateLegacySandboxAccountsIfNeeded()
        if let data = userDefaults.data(forKey: Self.accountsStorageKey),
           let decoded = try? JSONDecoder().decode([MoodleAccount].self, from: data) {
            accounts = decoded
        }
        let storedActive = userDefaults.string(forKey: Self.activeAccountStorageKey)
        if let storedActive, accounts.contains(where: { $0.id == storedActive }) {
            activeAccountID = storedActive
        } else {
            activeAccountID = accounts.first?.id
        }
    }

    private func migrateLegacySandboxAccountsIfNeeded() {
        guard userDefaults === UserDefaults.standard,
              userDefaults.data(forKey: Self.accountsStorageKey) == nil else {
            return
        }

        let legacyPlistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/sa.Mellow/Data/Library/Preferences/sa.Mellow.plist")
        guard let plistData = try? Data(contentsOf: legacyPlistURL),
              let dict = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let accountsData = dict[Self.accountsStorageKey] as? Data else {
            return
        }

        userDefaults.set(accountsData, forKey: Self.accountsStorageKey)
        if let activeID = dict[Self.activeAccountStorageKey] as? String {
            userDefaults.set(activeID, forKey: Self.activeAccountStorageKey)
        }
    }

    private func persistAccounts() {
        if let data = try? JSONEncoder().encode(accounts) {
            userDefaults.set(data, forKey: Self.accountsStorageKey)
        }
        if let activeAccountID {
            userDefaults.set(activeAccountID, forKey: Self.activeAccountStorageKey)
        } else {
            userDefaults.removeObject(forKey: Self.activeAccountStorageKey)
        }
    }

    private nonisolated static func deterministicUserID(siteHost: String, fullName: String) -> Int {
        let seed = "\(siteHost.lowercased())|\(fullName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
        var hash: UInt64 = 14695981039346656037
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return Int(hash & 0x7FFF_FFFF)
    }

    private nonisolated static func normalizedHosts(from url: URL, extra: [String]) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []
        let candidates = ([url.host()].compactMap { $0 }) + extra
        for candidate in candidates {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty && !seen.contains(trimmed) {
                seen.insert(trimmed)
                result.append(trimmed)
            }
        }
        return result
    }

    private func nonEmpty(_ value: String?, excluding excluded: String? = nil) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != excluded else {
            return nil
        }
        return trimmed
    }

    #if DEBUG
    static func previewAuthenticated(accounts: [MoodleAccount]) -> AuthManager {
        let suiteName = "mellow.preview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let manager = AuthManager(
            apiClient: UnconfiguredMoodleAPIClient(),
            keychain: InMemoryKeychainStore(),
            userDefaults: defaults
        )
        manager.accounts = accounts
        manager.activeAccountID = accounts.first?.id
        return manager
    }
    #endif
}

private extension MoodleLoginMethod {
    static let mobileTokenFallback: MoodleLoginMethod = .directLogin
}

#if DEBUG
private actor InMemoryKeychainStore: KeychainStoring {
    private var storage: [String: KeychainCredentials] = [:]
    private var portalLogins: [String: SavedPortalLogin] = [:]

    func saveCredentials(_ credentials: KeychainCredentials, for accountID: String) async throws {
        storage[accountID] = credentials
    }

    func loadCredentials(for accountID: String) async throws -> KeychainCredentials {
        guard let item = storage[accountID] else {
            throw KeychainError.itemNotFound
        }
        return item
    }

    func deleteCredentials(for accountID: String) async throws {
        storage.removeValue(forKey: accountID)
    }

    func savePortalLogin(_ login: SavedPortalLogin, for host: String) async throws {
        portalLogins[host.lowercased()] = login
    }

    func loadPortalLogin(for host: String) async throws -> SavedPortalLogin {
        guard let item = portalLogins[host.lowercased()] else {
            throw KeychainError.itemNotFound
        }
        return item
    }

    func deletePortalLogin(for host: String) async throws {
        portalLogins.removeValue(forKey: host.lowercased())
    }
}
#endif
