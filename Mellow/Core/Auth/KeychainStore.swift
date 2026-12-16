import Foundation
import Security

nonisolated enum MoodleAuthKind: String, Codable, Sendable, Hashable {
    case mobileToken
    case webSession
}

nonisolated struct CodableHTTPCookie: Codable, Sendable, Equatable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiresDate: Date?
    let isSecure: Bool
    let isHTTPOnly: Bool

    init?(cookie: HTTPCookie) {
        self.name = cookie.name
        self.value = cookie.value
        self.domain = cookie.domain
        self.path = cookie.path
        self.expiresDate = cookie.expiresDate
        self.isSecure = cookie.isSecure
        self.isHTTPOnly = cookie.isHTTPOnly
    }

    init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresDate: Date? = nil,
        isSecure: Bool = true,
        isHTTPOnly: Bool = true
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresDate = expiresDate
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }

    func toHTTPCookie() -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path
        ]
        if let expiresDate {
            properties[.expires] = expiresDate
        }
        if isSecure {
            properties[.secure] = "TRUE"
        }
        return HTTPCookie(properties: properties)
    }

    private var mergeKey: String {
        "\(name)|\(domain.lowercased())|\(path)"
    }

    static func merge(existing: [CodableHTTPCookie], incoming: [CodableHTTPCookie]) -> [CodableHTTPCookie] {
        var merged: [CodableHTTPCookie] = []
        var indexByKey: [String: Int] = [:]

        for cookie in existing + incoming {
            let key = cookie.mergeKey
            if let existingIndex = indexByKey[key] {
                merged[existingIndex] = cookie
            } else {
                indexByKey[key] = merged.count
                merged.append(cookie)
            }
        }
        return merged
    }
}

nonisolated struct SavedPortalLogin: Codable, Sendable, Equatable {
    let portalURL: URL
    let username: String
    let password: String
    let cookies: [CodableHTTPCookie]
    let updatedAt: Date

    init(
        portalURL: URL,
        username: String,
        password: String,
        cookies: [CodableHTTPCookie] = [],
        updatedAt: Date = .now
    ) {
        self.portalURL = portalURL
        self.username = username
        self.password = password
        self.cookies = cookies
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case portalURL, username, password, cookies, updatedAt
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.portalURL = try container.decode(URL.self, forKey: .portalURL)
        self.username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        self.password = try container.decodeIfPresent(String.self, forKey: .password) ?? ""
        self.cookies = try container.decodeIfPresent([CodableHTTPCookie].self, forKey: .cookies) ?? []
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .now
    }
}

nonisolated struct KeychainCredentials: Codable, Sendable, Equatable {
    let authKind: MoodleAuthKind
    let siteURL: URL
    let token: String
    let privateToken: String?
    let userID: Int
    let cookies: [CodableHTTPCookie]?
    let sesskey: String?
    let portalURL: URL?
    let portalCookies: [CodableHTTPCookie]?
    let loginUsername: String?
    let loginPassword: String?

    init(
        authKind: MoodleAuthKind = .mobileToken,
        siteURL: URL,
        token: String,
        privateToken: String? = nil,
        userID: Int,
        cookies: [CodableHTTPCookie]? = nil,
        sesskey: String? = nil,
        portalURL: URL? = nil,
        portalCookies: [CodableHTTPCookie]? = nil,
        loginUsername: String? = nil,
        loginPassword: String? = nil
    ) {
        self.authKind = authKind
        self.siteURL = siteURL
        self.token = token
        self.privateToken = privateToken
        self.userID = userID
        self.cookies = cookies
        self.sesskey = sesskey
        self.portalURL = portalURL
        self.portalCookies = portalCookies
        self.loginUsername = loginUsername
        self.loginPassword = loginPassword
    }

    private enum CodingKeys: String, CodingKey {
        case authKind, siteURL, token, privateToken, userID, cookies, sesskey
        case portalURL, portalCookies, loginUsername, loginPassword
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.authKind = try container.decodeIfPresent(MoodleAuthKind.self, forKey: .authKind) ?? .mobileToken
        self.siteURL = try container.decode(URL.self, forKey: .siteURL)
        self.token = try container.decode(String.self, forKey: .token)
        self.privateToken = try container.decodeIfPresent(String.self, forKey: .privateToken)
        self.userID = try container.decode(Int.self, forKey: .userID)
        self.cookies = try container.decodeIfPresent([CodableHTTPCookie].self, forKey: .cookies)
        self.sesskey = try container.decodeIfPresent(String.self, forKey: .sesskey)
        self.portalURL = try container.decodeIfPresent(URL.self, forKey: .portalURL)
        self.portalCookies = try container.decodeIfPresent([CodableHTTPCookie].self, forKey: .portalCookies)
        self.loginUsername = try container.decodeIfPresent(String.self, forKey: .loginUsername)
        self.loginPassword = try container.decodeIfPresent(String.self, forKey: .loginPassword)
    }

    func withUpdatedWebSession(
        cookies updatedCookies: [CodableHTTPCookie],
        sesskey updatedSesskey: String?
    ) -> KeychainCredentials {
        let mergedCookies = CodableHTTPCookie.merge(existing: cookies ?? [], incoming: updatedCookies)
        let mergedPortalCookies = portalCookies.map {
            CodableHTTPCookie.merge(existing: $0, incoming: updatedCookies)
        } ?? (updatedCookies.isEmpty ? nil : updatedCookies)

        return KeychainCredentials(
            authKind: authKind,
            siteURL: siteURL,
            token: token,
            privateToken: privateToken,
            userID: userID,
            cookies: mergedCookies,
            sesskey: updatedSesskey ?? sesskey,
            portalURL: portalURL,
            portalCookies: mergedPortalCookies,
            loginUsername: loginUsername,
            loginPassword: loginPassword
        )
    }

    func mergedPortalAndMoodleCookies() -> [CodableHTTPCookie] {
        CodableHTTPCookie.merge(existing: portalCookies ?? [], incoming: cookies ?? [])
    }
}

nonisolated enum KeychainError: LocalizedError, Sendable, Equatable {
    case encodingFailed
    case decodingFailed
    case itemNotFound
    case unexpectedStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .encodingFailed:
            return "Could not encode Moodle credentials for Keychain storage."
        case .decodingFailed:
            return "Stored Keychain credentials could not be read."
        case .itemNotFound:
            return "No saved Moodle token was found in the Keychain for this account."
        case .unexpectedStatus(let status):
            return "Keychain error (OSStatus \(status))."
        }
    }
}

nonisolated protocol KeychainStoring: Sendable {
    func saveCredentials(_ credentials: KeychainCredentials, for accountID: String) async throws
    func loadCredentials(for accountID: String) async throws -> KeychainCredentials
    func deleteCredentials(for accountID: String) async throws

    func savePortalLogin(_ login: SavedPortalLogin, for host: String) async throws
    func loadPortalLogin(for host: String) async throws -> SavedPortalLogin
    func deletePortalLogin(for host: String) async throws
}

actor KeychainStore: KeychainStoring {
    private let service: String
    private let portalService: String

    init(
        service: String = "sa.Mellow.moodle-credentials",
        portalService: String = "sa.Mellow.portal-logins"
    ) {
        self.service = service
        self.portalService = portalService
    }

    func saveCredentials(_ credentials: KeychainCredentials, for accountID: String) async throws {
        guard let data = try? JSONEncoder().encode(credentials) else {
            throw KeychainError.encodingFailed
        }
        try saveEncodedData(data, service: service, account: accountID, label: "Mellow Moodle (\(accountID))")
    }

    func loadCredentials(for accountID: String) async throws -> KeychainCredentials {
        let data = try loadEncodedData(service: service, account: accountID)
        guard let credentials = try? JSONDecoder().decode(KeychainCredentials.self, from: data) else {
            throw KeychainError.decodingFailed
        }
        return credentials
    }

    func deleteCredentials(for accountID: String) async throws {
        try deleteItem(service: service, account: accountID)
    }

    func savePortalLogin(_ login: SavedPortalLogin, for host: String) async throws {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedHost.isEmpty else { return }
        guard let data = try? JSONEncoder().encode(login) else {
            throw KeychainError.encodingFailed
        }
        try saveEncodedData(
            data,
            service: portalService,
            account: normalizedHost,
            label: "Mellow Portal Login (\(normalizedHost))"
        )
    }

    func loadPortalLogin(for host: String) async throws -> SavedPortalLogin {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedHost.isEmpty else {
            throw KeychainError.itemNotFound
        }
        let data = try loadEncodedData(service: portalService, account: normalizedHost)
        guard let login = try? JSONDecoder().decode(SavedPortalLogin.self, from: data) else {
            throw KeychainError.decodingFailed
        }
        return login
    }

    func deletePortalLogin(for host: String) async throws {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedHost.isEmpty else { return }
        try deleteItem(service: portalService, account: normalizedHost)
    }

    private func saveEncodedData(_ data: Data, service: String, account: String, label: String) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            addQuery[kSecAttrLabel as String] = label

            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            return
        }

        throw KeychainError.unexpectedStatus(updateStatus)
    }

    private func loadEncodedData(service: String, account: String) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        if status == errSecItemNotFound {
            throw KeychainError.itemNotFound
        }

        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }

        guard let data = result as? Data else {
            throw KeychainError.decodingFailed
        }

        return data
    }

    private func deleteItem(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
