import Foundation

nonisolated struct MoodleErrorResponseDTO: Codable, Sendable, Equatable {
    let exception: String?
    let errorcode: String?
    let message: String?
    let debuginfo: String?
}
