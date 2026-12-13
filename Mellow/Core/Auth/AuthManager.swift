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

    var isProcessingAuth = false
    var authErrorMessage: String?
    var lastQRScanOutcome: QRScanOutcome?
    var pendingSiteURLString = ""

    private let apiClient: any MoodleAPIClientProtocol
    private let keychain: any KeychainStoring
    private let scanner: QRCodeScanner
    private let parser: MoodleQRPayloadParser
    private let ssoSession: SSOWebAuthSession
    private let userDefaults: UserDefaults

    private static let accountsStorageKey = "mellow.savedAccounts.v1"
    private static let activeAccountStorageKey = "mellow.activeAccountID.v1"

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
        loadPersistedAccounts()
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

    func signInDirect(siteURLString: String, username: String, password: String) async {
        isProcessingAuth = true
        authErrorMessage = nil
        defer { isProcessingAuth = false }

        do {
            let siteURL = try validateSiteURL(siteURLString)
            let tokens = try await apiClient.directLogin(
                siteURL: siteURL,
                username: username,
                password: password
            )
            try await completeLogin(siteURL: siteURL, token: tokens.token, privateToken: tokens.privatetoken)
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
            let tokens = try await ssoSession.authenticate(siteURL: siteURL)
            try await completeLogin(siteURL: siteURL, token: tokens.token, privateToken: tokens.privatetoken)
        } catch {
            authErrorMessage = error.localizedDescription
        }
    }

    func signInWithCapturedTokens(siteURL: URL, token: String, privateToken: String?) async throws {
        isProcessingAuth = true
        authErrorMessage = nil
        defer { isProcessingAuth = false }

        do {
            try await completeLogin(siteURL: siteURL, token: token, privateToken: privateToken)
        } catch {
            authErrorMessage = error.localizedDescription
            throw error
        }
    }

    func signInWithPortalQRPayload(_ rawPayload: String, fallbackSiteURL: URL) async throws {
        isProcessingAuth = true
        authErrorMessage = nil
        defer { isProcessingAuth = false }

        do {
            let parsed = try parser.parse(rawPayload)
            switch parsed {
            case .autoLogin(let siteURL, let qrLoginKey, let userID):
                let tokens = try await apiClient.exchangeQRLoginTokens(
                    siteURL: siteURL,
                    qrLoginKey: qrLoginKey,
                    userID: userID
                )
                try await completeLogin(siteURL: siteURL, token: tokens.token, privateToken: tokens.privatetoken)
            case .directToken(let siteURL, _, let token, let privateToken):
                try await completeLogin(siteURL: siteURL ?? fallbackSiteURL, token: token, privateToken: privateToken)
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
        sesskey: String?,
        userID: Int,
        username: String,
        fullName: String,
        siteName: String,
        avatarURL: URL?
    ) async throws {
        isProcessingAuth = true
        authErrorMessage = nil
        defer { isProcessingAuth = false }

        let resolvedSiteURL = MoodleEndpoint.normalizeBaseURL(siteURL)
        let effectiveUserID = userID > 0 ? userID : Self.deterministicUserID(
            siteHost: resolvedSiteURL.host() ?? "",
            fullName: fullName
        )

        let account = MoodleAccount(
            siteURL: resolvedSiteURL,
            siteName: siteName.isEmpty ? (resolvedSiteURL.host() ?? "Moodle") : siteName,
            userID: effectiveUserID,
            username: username.isEmpty ? "portal-user" : username,
            fullName: fullName.isEmpty ? "Moodle Student" : fullName,
            avatarURL: avatarURL,
            authKind: .webSession,
            lastSyncedAt: nil
        )

        let credentials = KeychainCredentials(
            authKind: .webSession,
            siteURL: resolvedSiteURL,
            token: "",
            privateToken: nil,
            userID: effectiveUserID,
            cookies: cookies,
            sesskey: sesskey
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
            try await completeLogin(siteURL: siteURL, token: tokens.token, privateToken: tokens.privatetoken)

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
            try await completeLogin(siteURL: resolvedURL, token: token, privateToken: privateToken)

        case .siteURLOnly(let siteURL):
            pendingSiteURLString = siteURL.absoluteString
            lastQRScanOutcome = .detectedSiteURLOnly(siteURL: siteURL)
        }
    }

    private func completeLogin(siteURL: URL, token: String, privateToken: String?) async throws {
        let siteInfo = try await apiClient.fetchSiteInfo(siteURL: siteURL, token: token)
        let resolvedSiteURL = URL(string: siteInfo.siteurl).map(MoodleEndpoint.normalizeBaseURL) ?? siteURL
        let avatarURL = siteInfo.userpictureurl.flatMap(URL.init(string:))

        let account = MoodleAccount(
            siteURL: resolvedSiteURL,
            siteName: siteInfo.sitename,
            userID: siteInfo.userid,
            username: siteInfo.username,
            fullName: siteInfo.fullname,
            avatarURL: avatarURL,
            lastSyncedAt: nil
        )

        let credentials = KeychainCredentials(
            siteURL: resolvedSiteURL,
            token: token,
            privateToken: privateToken,
            userID: siteInfo.userid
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

#if DEBUG
private actor InMemoryKeychainStore: KeychainStoring {
    private var storage: [String: KeychainCredentials] = [:]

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
}
#endif
