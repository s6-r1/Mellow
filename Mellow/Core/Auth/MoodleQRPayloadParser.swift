import Foundation

nonisolated enum MoodleQRPayload: Sendable, Equatable {
    case autoLogin(siteURL: URL, qrLoginKey: String, userID: Int)
    case directToken(siteURL: URL?, siteSignature: String?, token: String, privateToken: String?)
    case siteURLOnly(siteURL: URL)

    var suggestedSiteURL: URL? {
        switch self {
        case .autoLogin(let siteURL, _, _):
            return siteURL
        case .directToken(let siteURL, _, _, _):
            return siteURL
        case .siteURLOnly(let siteURL):
            return siteURL
        }
    }
}

nonisolated enum MoodleQRParseError: LocalizedError, Sendable, Equatable {
    case emptyPayload
    case unsupportedScheme(String)
    case invalidMoodleURL
    case missingQRLoginParameters
    case invalidUserID
    case invalidBase64TokenPayload
    case missingTokenInDirectPayload

    var errorDescription: String? {
        switch self {
        case .emptyPayload:
            return "The scanned QR code did not contain any text."
        case .unsupportedScheme(let scheme):
            return "Unsupported QR code URL scheme '\(scheme)'. Expected a Moodle site link or moodlemobile:// QR code."
        case .invalidMoodleURL:
            return "This QR code does not appear to be a valid Moodle website address."
        case .missingQRLoginParameters:
            return "The Moodle auto-login QR code is incomplete (missing qrlogin or userid)."
        case .invalidUserID:
            return "The Moodle QR code contains an invalid user ID."
        case .invalidBase64TokenPayload:
            return "The Moodle token QR code could not be decoded."
        case .missingTokenInDirectPayload:
            return "The Moodle token QR code did not include a valid access token."
        }
    }
}

nonisolated struct MoodleQRPayloadParser: Sendable {
    init() {}

    func parse(_ rawPayload: String) throws -> MoodleQRPayload {
        let trimmed = rawPayload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MoodleQRParseError.emptyPayload
        }

        let lowercased = trimmed.lowercased()

        // 1. Direct token QR: moodlemobile://token=<base64>
        if lowercased.hasPrefix("moodlemobile://token=") {
            let encodedToken = String(trimmed.dropFirst("moodlemobile://token=".count))
            return try parseDirectTokenPayload(encodedToken)
        }

        // 2. Unwrap moodlemobile:// wrappers (moodlemobile://https://... or moodlemobile://link=https://...)
        let unwrappedString: String
        if lowercased.hasPrefix("moodlemobile://") {
            let remainder = String(trimmed.dropFirst("moodlemobile://".count))
            if remainder.lowercased().hasPrefix("link=") {
                let rawLink = String(remainder.dropFirst("link=".count))
                unwrappedString = rawLink.removingPercentEncoding ?? rawLink
            } else {
                unwrappedString = remainder
            }
        } else {
            unwrappedString = trimmed
        }

        guard let components = URLComponents(string: unwrappedString),
              let scheme = components.scheme?.lowercased() else {
            throw MoodleQRParseError.invalidMoodleURL
        }

        guard scheme == "http" || scheme == "https" else {
            throw MoodleQRParseError.unsupportedScheme(scheme)
        }

        guard let host = components.host, !host.isEmpty else {
            throw MoodleQRParseError.invalidMoodleURL
        }

        let queryItems = components.queryItems ?? []
        let qrLoginValue = queryItems.first(where: {
            let name = $0.name.lowercased()
            return name == "qrlogin" || name == "qrloginkey"
        })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)

        let userIDValue = queryItems.first(where: {
            $0.name.lowercased() == "userid"
        })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)

        // 3. Auto-login QR: contains qrlogin / userid parameters
        if qrLoginValue != nil || userIDValue != nil {
            guard let qrKey = qrLoginValue, !qrKey.isEmpty,
                  let rawUserID = userIDValue, !rawUserID.isEmpty else {
                throw MoodleQRParseError.missingQRLoginParameters
            }

            guard let userID = Int(rawUserID), userID > 0 else {
                throw MoodleQRParseError.invalidUserID
            }

            let baseURL = extractBaseSiteURL(from: components)
            return .autoLogin(siteURL: baseURL, qrLoginKey: qrKey, userID: userID)
        }

        // 4. Site-URL-only QR
        let baseURL = extractBaseSiteURL(from: components)
        return .siteURLOnly(siteURL: baseURL)
    }

    private func parseDirectTokenPayload(_ rawEncoded: String) throws -> MoodleQRPayload {
        let percentDecoded = rawEncoded.removingPercentEncoding ?? rawEncoded
        let cleaned = percentDecoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let decodedData = decodeFlexibleBase64(cleaned),
              let decodedString = String(data: decodedData, encoding: .utf8) else {
            throw MoodleQRParseError.invalidBase64TokenPayload
        }

        let parts = decodedString.components(separatedBy: ":::")
        guard parts.count >= 2 else {
            throw MoodleQRParseError.invalidBase64TokenPayload
        }

        let firstField = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let token = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let privateToken: String? = if parts.count >= 3 {
            parts[2].trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        } else {
            nil
        }

        guard !token.isEmpty else {
            throw MoodleQRParseError.missingTokenInDirectPayload
        }

        let detectedSiteURL: URL?
        let siteSignature: String?
        if let candidateURL = URL(string: firstField),
           let scheme = candidateURL.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           let host = candidateURL.host(), !host.isEmpty {
            detectedSiteURL = MoodleEndpoint.normalizeBaseURL(candidateURL)
            siteSignature = nil
        } else {
            detectedSiteURL = nil
            siteSignature = firstField.nilIfEmpty
        }

        return .directToken(
            siteURL: detectedSiteURL,
            siteSignature: siteSignature,
            token: token,
            privateToken: privateToken
        )
    }

    private func decodeFlexibleBase64(_ input: String) -> Data? {
        var standard = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder != 0 {
            standard += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: standard)
    }

    private func extractBaseSiteURL(from components: URLComponents) -> URL {
        var normalized = components
        normalized.query = nil
        normalized.fragment = nil

        let launchSuffix = "/admin/tool/mobile/launch.php"
        if normalized.path.hasSuffix(launchSuffix) {
            normalized.path = String(normalized.path.dropLast(launchSuffix.count))
        }

        while normalized.path.hasSuffix("/") && normalized.path.count > 1 {
            normalized.path.removeLast()
        }
        if normalized.path == "/" {
            normalized.path = ""
        }

        return normalized.url ?? components.url!
    }
}

private extension String {
    nonisolated var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
