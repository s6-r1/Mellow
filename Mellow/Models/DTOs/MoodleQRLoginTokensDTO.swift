import Foundation

nonisolated struct MoodleQRLoginTokensDTO: Codable, Sendable, Equatable {
    let token: String
    let privatetoken: String?
}

nonisolated struct MoodleDirectTokenDTO: Codable, Sendable, Equatable {
    let token: String?
    let privatetoken: String?
    let error: String?
    let errorcode: String?
    let stacktrace: String?
    let debuginfo: String?
    let reproductionlink: String?
}

nonisolated struct MoodleAJAXServiceResponseDTO<Payload: Decodable & Sendable>: Decodable, Sendable {
    let error: Bool
    let data: Payload?
    let exception: MoodleErrorResponseDTO?
}
