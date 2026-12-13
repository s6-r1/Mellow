import Foundation

nonisolated struct MoodleResponseDecoder: Sendable {
    private let decoder: JSONDecoder

    init() {
        self.decoder = JSONDecoder()
    }

    func decodeREST<T: Decodable & Sendable>(_ type: T.Type, from data: Data) throws -> T {
        try interceptMoodleErrorIfPresent(in: data)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw MoodleAPIError.decodingFailed(error.localizedDescription)
        }
    }

    func decodeDirectToken(from data: Data) throws -> MoodleQRLoginTokensDTO {
        try interceptMoodleErrorIfPresent(in: data)
        let dto: MoodleDirectTokenDTO
        do {
            dto = try decoder.decode(MoodleDirectTokenDTO.self, from: data)
        } catch {
            throw MoodleAPIError.decodingFailed(error.localizedDescription)
        }

        if let errorMessage = dto.error, !errorMessage.isEmpty {
            let code = dto.errorcode ?? "invalidlogin"
            throw mapMoodleException(errorCode: code, exception: "moodle_login_exception", message: errorMessage)
        }

        guard let token = dto.token, !token.isEmpty else {
            throw MoodleAPIError.decodingFailed("Missing token in Moodle login response.")
        }

        return MoodleQRLoginTokensDTO(token: token, privatetoken: dto.privatetoken)
    }

    func decodeAJAXEnvelope<T: Decodable & Sendable>(_ type: T.Type, from data: Data) throws -> T {
        try interceptMoodleErrorIfPresent(in: data)

        let envelopes: [MoodleAJAXServiceResponseDTO<T>]
        do {
            envelopes = try decoder.decode([MoodleAJAXServiceResponseDTO<T>].self, from: data)
        } catch {
            throw MoodleAPIError.decodingFailed(error.localizedDescription)
        }

        guard let first = envelopes.first else {
            throw MoodleAPIError.decodingFailed("Empty Moodle AJAX response.")
        }

        if first.error {
            let code = first.exception?.errorcode ?? "ajaxerror"
            let exception = first.exception?.exception ?? "moodle_ajax_exception"
            let message = first.exception?.message ?? "Moodle rejected the request."
            throw mapMoodleException(errorCode: code, exception: exception, message: message)
        }

        guard let payload = first.data else {
            throw MoodleAPIError.decodingFailed("Missing data payload in Moodle AJAX response.")
        }

        return payload
    }

    func interceptMoodleErrorIfPresent(in data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        if let exception = object["exception"] as? String {
            let errorCode = (object["errorcode"] as? String) ?? "unknown"
            let message = (object["message"] as? String) ?? "Moodle returned an error (\(errorCode))."
            throw mapMoodleException(errorCode: errorCode, exception: exception, message: message)
        }

        if let errorText = object["error"] as? String, !errorText.isEmpty {
            let errorCode = (object["errorcode"] as? String) ?? "unknown"
            throw mapMoodleException(errorCode: errorCode, exception: "moodle_error", message: errorText)
        }
    }

    private func mapMoodleException(errorCode: String, exception: String, message: String) -> MoodleAPIError {
        let normalizedCode = errorCode.lowercased()
        if normalizedCode == "invalidtoken" || normalizedCode == "accessexception" {
            return .unauthorized
        }
        if normalizedCode.contains("qrloginkey") ||
           normalizedCode == "invalidrecordunknown" ||
           message.localizedStandardContains("qr login key") {
            return .qrLoginExpired
        }
        return .moodleException(errorCode: errorCode, exception: exception, message: message)
    }
}
