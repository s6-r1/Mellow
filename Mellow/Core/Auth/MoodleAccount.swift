import Foundation

nonisolated struct MoodleAccount: Identifiable, Codable, Sendable, Hashable {
    let id: String
    let siteURL: URL
    let siteName: String
    let userID: Int
    let username: String
    let fullName: String
    let avatarURL: URL?
    var authKind: MoodleAuthKind
    var lastSyncedAt: Date?

    var siteHost: String {
        siteURL.host() ?? siteURL.absoluteString
    }

    init(
        siteURL: URL,
        siteName: String,
        userID: Int,
        username: String,
        fullName: String,
        avatarURL: URL? = nil,
        authKind: MoodleAuthKind = .mobileToken,
        lastSyncedAt: Date? = nil
    ) {
        let normalizedURL = MoodleEndpoint.normalizeBaseURL(siteURL)
        self.siteURL = normalizedURL
        self.siteName = siteName
        self.userID = userID
        self.username = username
        self.fullName = fullName
        self.avatarURL = avatarURL
        self.authKind = authKind
        self.lastSyncedAt = lastSyncedAt
        self.id = Self.makeAccountID(siteURL: normalizedURL, userID: userID)
    }

    private enum CodingKeys: String, CodingKey {
        case id, siteURL, siteName, userID, username, fullName, avatarURL, authKind, lastSyncedAt
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.siteURL = try container.decode(URL.self, forKey: .siteURL)
        self.siteName = try container.decode(String.self, forKey: .siteName)
        self.userID = try container.decode(Int.self, forKey: .userID)
        self.username = try container.decode(String.self, forKey: .username)
        self.fullName = try container.decode(String.self, forKey: .fullName)
        self.avatarURL = try container.decodeIfPresent(URL.self, forKey: .avatarURL)
        self.authKind = try container.decodeIfPresent(MoodleAuthKind.self, forKey: .authKind) ?? .mobileToken
        self.lastSyncedAt = try container.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
    }

    static func makeAccountID(siteURL: URL, userID: Int) -> String {
        let normalized = MoodleEndpoint.normalizeBaseURL(siteURL)
        let host = (normalized.host() ?? normalized.absoluteString).lowercased()
        let path = normalized.path(percentEncoded: false)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        if path.isEmpty {
            return "\(host)::\(userID)"
        }
        return "\(host)/\(path)::\(userID)"
    }
}
