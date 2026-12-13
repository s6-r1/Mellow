import Foundation
import Testing
@testable import Mellow

struct MoodleQRPayloadParserTests {
    private let parser = MoodleQRPayloadParser()

    @Test("Parses moodlemobile:// auto-login QR with qrlogin and userid")
    func parsesMoodleMobileAutoLoginQR() throws {
        let raw = "moodlemobile://https://moodle.example.edu?qrlogin=abc123key&userid=4209"
        let parsed = try parser.parse(raw)

        #expect(
            parsed == .autoLogin(
                siteURL: URL(string: "https://moodle.example.edu")!,
                qrLoginKey: "abc123key",
                userID: 4209
            )
        )
    }

    @Test("Parses percent-encoded moodlemobile://link= auto-login QR")
    func parsesLinkWrappedAutoLoginQR() throws {
        let raw = "moodlemobile://link=https%3A%2F%2Flibrary.example.edu%2Fmoodle%3Fqrloginkey%3Dxyz987%26userid%3D15"
        let parsed = try parser.parse(raw)

        #expect(
            parsed == .autoLogin(
                siteURL: URL(string: "https://library.example.edu/moodle")!,
                qrLoginKey: "xyz987",
                userID: 15
            )
        )
    }

    @Test("Parses HTTPS launch.php auto-login QR and normalizes base site URL")
    func parsesHTTPSLaunchAutoLoginQR() throws {
        let raw = "https://moodle.example.edu/admin/tool/mobile/launch.php?qrlogin=secretKey&userid=88"
        let parsed = try parser.parse(raw)

        #expect(
            parsed == .autoLogin(
                siteURL: URL(string: "https://moodle.example.edu")!,
                qrLoginKey: "secretKey",
                userID: 88
            )
        )
    }

    @Test("Parses moodlemobile://token= base64 direct token with signature and private token")
    func parsesDirectTokenWithSignatureAndPrivateToken() throws {
        let rawTokenString = "md5sitesignature:::ws_token_value_123:::private_token_456"
        let encoded = Data(rawTokenString.utf8).base64EncodedString()
        let parsed = try parser.parse("moodlemobile://token=\(encoded)")

        #expect(
            parsed == .directToken(
                siteURL: nil,
                siteSignature: "md5sitesignature",
                token: "ws_token_value_123",
                privateToken: "private_token_456"
            )
        )
    }

    @Test("Parses moodlemobile://token= when first field is a site URL and base64 lacks padding")
    func parsesDirectTokenWithURLAndUnpaddedBase64() throws {
        let rawTokenString = "https://moodle.example.edu/:::tok_abc"
        let unpadded = Data(rawTokenString.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        let parsed = try parser.parse("moodlemobile://token=\(unpadded)")

        #expect(
            parsed == .directToken(
                siteURL: URL(string: "https://moodle.example.edu")!,
                siteSignature: nil,
                token: "tok_abc",
                privateToken: nil
            )
        )
    }

    @Test("Parses site-URL-only QR and strips trailing slashes")
    func parsesSiteURLOnlyQR() throws {
        let parsed = try parser.parse("https://library.example.edu/")
        #expect(parsed == .siteURLOnly(siteURL: URL(string: "https://library.example.edu")!))

        let wrapped = try parser.parse("moodlemobile://link=https://moodle.example.edu/")
        #expect(wrapped == .siteURLOnly(siteURL: URL(string: "https://moodle.example.edu")!))
    }

    @Test("Rejects empty, invalid URL, unsupported scheme, and incomplete auto-login QR")
    func rejectsMalformedPayloads() {
        #expect(throws: MoodleQRParseError.emptyPayload) {
            try parser.parse("   \n ")
        }
        #expect(throws: MoodleQRParseError.invalidMoodleURL) {
            try parser.parse("not a url at all")
        }
        #expect(throws: MoodleQRParseError.unsupportedScheme("mailto")) {
            try parser.parse("mailto:student@example.edu")
        }
        #expect(throws: MoodleQRParseError.missingQRLoginParameters) {
            try parser.parse("https://moodle.example.edu?qrlogin=onlykey")
        }
        #expect(throws: MoodleQRParseError.invalidUserID) {
            try parser.parse("https://moodle.example.edu?qrlogin=key&userid=abc")
        }
        #expect(throws: MoodleQRParseError.invalidBase64TokenPayload) {
            try parser.parse("moodlemobile://token=%%%not-base64%%%")
        }
    }

    @Test("Rewrites Moodle pluginfile.php URLs to authenticated webservice/pluginfile.php")
    func rewritesPluginFileURL() {
        let raw = URL(string: "https://moodle.example.edu/pluginfile.php/123/mod_resource/content/1/slides.pdf?forcedownload=1")!
        let rewritten = MoodleEndpoint.authenticatedFileURL(from: raw, token: "abc123")

        #expect(rewritten?.path() == "/webservice/pluginfile.php/123/mod_resource/content/1/slides.pdf")
        #expect(rewritten?.query()?.contains("token=abc123") == true)
        #expect(rewritten?.query()?.contains("forcedownload=1") == true)
    }
}
