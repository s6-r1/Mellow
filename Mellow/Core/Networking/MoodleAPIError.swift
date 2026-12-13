import Foundation

nonisolated enum MoodleAPIError: LocalizedError, Sendable, Equatable {
    case invalidBaseURL(String)
    case invalidEndpointURL
    case httpError(statusCode: Int)
    case moodleException(errorCode: String, exception: String, message: String)
    case decodingFailed(String)
    case unauthorized
    case qrLoginExpired
    case networkUnavailable(String)
    case notImplementedInPhase1

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let raw):
            return "Invalid Moodle site URL: \(raw)"
        case .invalidEndpointURL:
            return "Failed to construct the Moodle Web Service URL."
        case .httpError(let statusCode):
            return "Moodle server returned HTTP \(statusCode)."
        case .moodleException(_, _, let message):
            return message
        case .decodingFailed(let detail):
            return "Could not parse Moodle response: \(detail)"
        case .unauthorized:
            return "Your Moodle session has expired. Please sign in again."
        case .qrLoginExpired:
            return "This Moodle QR login code has expired. Generate a fresh QR code in Moodle and try again."
        case .networkUnavailable(let detail):
            return "Network error: \(detail)"
        case .notImplementedInPhase1:
            return "Live Moodle networking will be enabled in Phase 2."
        }
    }
}
