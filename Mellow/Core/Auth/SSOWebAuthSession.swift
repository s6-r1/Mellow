import AppKit
import AuthenticationServices
import Foundation

nonisolated enum SSOWebAuthError: LocalizedError, Sendable, Equatable {
    case canceledByUser
    case missingCallbackURL
    case sessionFailedToStart
    case invalidCallbackPayload

    var errorDescription: String? {
        switch self {
        case .canceledByUser:
            return "University sign-in was canceled."
        case .missingCallbackURL:
            return "University sign-in completed without returning a Moodle token."
        case .sessionFailedToStart:
            return "Could not launch the browser authentication session."
        case .invalidCallbackPayload:
            return "The Moodle SSO callback did not contain a valid token."
        }
    }
}

@MainActor
final class SSOWebAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let callbackScheme = "mellow"

    private let parser = MoodleQRPayloadParser()

    func authenticate(siteURL: URL) async throws -> MoodleQRLoginTokensDTO {
        let passport = String(Int.random(in: 100_000...999_999))
        let launchURL = try MoodleEndpoint.ssoLaunch(
            passport: passport,
            urlScheme: Self.callbackScheme
        ).url(baseURL: siteURL)

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: launchURL,
                callback: .customScheme(Self.callbackScheme)
            ) { url, error in
                if let error {
                    if let authError = error as? ASWebAuthenticationSessionError,
                       authError.code == .canceledLogin {
                        continuation.resume(throwing: SSOWebAuthError.canceledByUser)
                    } else {
                        continuation.resume(throwing: error)
                    }
                    return
                }

                guard let url else {
                    continuation.resume(throwing: SSOWebAuthError.missingCallbackURL)
                    return
                }

                continuation.resume(returning: url)
            }

            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false

            if !session.start() {
                continuation.resume(throwing: SSOWebAuthError.sessionFailedToStart)
            }
        }

        let payload = try parser.parse(callbackURL.absoluteString)
        guard case .directToken(_, _, let token, let privateToken) = payload else {
            throw SSOWebAuthError.invalidCallbackPayload
        }

        return MoodleQRLoginTokensDTO(token: token, privatetoken: privateToken)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
}
