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
}

nonisolated struct KeychainCredentials: Codable, Sendable, Equatable {
    let authKind: MoodleAuthKind
    let siteURL: URL
    let token: String
    let privateToken: String?
    let userID: Int
    let cookies: [CodableHTTPCookie]?
    let sesskey: String?

    init(
        authKind: MoodleAuthKind = .mobileToken,
        siteURL: URL,
        token: String,
        privateToken: String? = nil,
        userID: Int,
        cookies: [CodableHTTPCookie]? = nil,
        sesskey: String? = nil
    ) {
        self.authKind = authKind
        self.siteURL = siteURL
        self.token = token
        self.privateToken = privateToken
        self.userID = userID
        self.cookies = cookies
        self.sesskey = sesskey
    }

    private enum CodingKeys: String, CodingKey {
        case authKind, siteURL, token, privateToken, userID, cookies, sesskey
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
}

actor KeychainStore: KeychainStoring {
    private let service: String

    init(service: String = "sa.Mellow.moodle-credentials") {
        self.service = service
    }

    func saveCredentials(_ credentials: KeychainCredentials, for accountID: String) async throws {
        guard let data = try? JSONEncoder().encode(credentials) else {
            throw KeychainError.encodingFailed
        }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID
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
            addQuery[kSecAttrLabel as String] = "Mellow Moodle (\(accountID))"

            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            return
        }

        throw KeychainError.unexpectedStatus(updateStatus)
    }

    func loadCredentials(for accountID: String) async throws -> KeychainCredentials {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID,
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

        guard let data = result as? Data,
              let credentials = try? JSONDecoder().decode(KeychainCredentials.self, from: data) else {
            throw KeychainError.decodingFailed
        }

        return credentials
    }

    func deleteCredentials(for accountID: String) async throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountID
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }
}
