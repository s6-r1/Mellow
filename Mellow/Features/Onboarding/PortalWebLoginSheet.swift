import AppKit
import Observation
import SwiftUI
import WebKit

@MainActor
@Observable
final class PortalWebLoginModel: NSObject {
    var currentURLString: String
    var pageTitle: String = "University Portal"
    var isLoading: Bool = false
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var detectedMoodleBaseURL: URL?
    var isLoggedIntoMoodle: Bool = false
    var extractionStatus: String?
    var errorMessage: String?
    var didCompleteLogin: Bool = false

    fileprivate weak var webView: WKWebView?

    private enum ExtractionPhase {
        case idle
        case tryingMobileLaunch
        case tryingManageToken
        case tryingProfileQR
    }

    private var extractionPhase: ExtractionPhase = .idle
    private var capturedSesskey: String?
    private var capturedUserID: Int = 0
    private var capturedFullName: String = ""
    private var capturedSiteName: String = ""
    private var capturedAvatarURL: URL?
    private let parser = MoodleQRPayloadParser()
    private let authManager: AuthManager

    init(initialURL: URL, authManager: AuthManager) {
        self.currentURLString = initialURL.absoluteString
        self.authManager = authManager
        super.init()
    }

    func load(urlString: String) {
        errorMessage = nil
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: withScheme) else {
            errorMessage = "Please enter a valid portal or Moodle URL."
            return
        }
        webView?.load(URLRequest(url: url))
    }

    func goBack() {
        webView?.goBack()
    }

    func goForward() {
        webView?.goForward()
    }

    func reload() {
        webView?.reload()
    }

    func beginMoodleTokenExtraction() {
        guard let moodleBaseURL = detectedMoodleBaseURL, let webView else {
            errorMessage = "Navigate to your Moodle site via the student portal first."
            return
        }

        errorMessage = nil
        extractionStatus = "Requesting Moodle mobile token…"
        extractionPhase = .tryingMobileLaunch

        let passport = String(Int.random(in: 100_000...999_999))
        do {
            let launchURL = try MoodleEndpoint.ssoLaunch(
                passport: passport,
                urlScheme: "moodlemobile"
            ).url(baseURL: moodleBaseURL)
            webView.load(URLRequest(url: launchURL))
        } catch {
            extractionPhase = .idle
            extractionStatus = nil
            errorMessage = error.localizedDescription
        }
    }

    private func inspectLoadedPage(_ webView: WKWebView) async {
        currentURLString = webView.url?.absoluteString ?? currentURLString
        pageTitle = webView.title ?? pageTitle
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward

        // Detect Moodle context via M.cfg.wwwroot (set on standard Moodle pages).
        let js = """
        (() => {
            const cfg = (window.M && window.M.cfg) ? window.M.cfg : {};
            const wwwroot = cfg.wwwroot || null;
            const sesskey = cfg.sesskey || null;
            const path = window.location.pathname || '';
            const isLoginPage = path.includes('/login/');
            const hasLogout = !!document.querySelector('a[href*="logout.php"], [data-title="logout,moodle"]');
            const userEl = document.querySelector('[data-userid]');
            const userID = userEl ? parseInt(userEl.getAttribute('data-userid') || '0', 10) : 0;
            const cfgUserID = parseInt(cfg.userId || cfg.userid || '0', 10) || 0;
            const profileLink = document.querySelector('a[href*="user/profile.php?id="], a[href*="user/edit.php?id="], a[href*="user/view.php?id="]');
            let profileID = 0;
            if (profileLink) {
                const m = profileLink.getAttribute('href').match(/id=(\\d+)/);
                if (m) profileID = parseInt(m[1], 10);
            }
            const nameEl = document.querySelector('.usertext, .usermenu .userbutton .usertext, .page-header-headings h1');
            const fullName = nameEl ? (nameEl.innerText || '').trim() : '';
            const brandEl = document.querySelector('.navbar-brand, .site-name');
            const siteName = brandEl ? (brandEl.innerText || '').trim() : (document.title || '');
            const avatarEl = document.querySelector('img.userpicture');
            const avatarURL = avatarEl ? avatarEl.src : null;
            return {
                wwwroot: wwwroot,
                sesskey: sesskey,
                isLoginPage: isLoginPage,
                hasLogout: hasLogout,
                userID: userID || cfgUserID || profileID,
                fullName: fullName,
                siteName: siteName,
                avatarURL: avatarURL
            };
        })();
        """

        guard let rawResult = try? await webView.evaluateJavaScript(js) as? [String: Any] else {
            return
        }

        if let wwwroot = rawResult["wwwroot"] as? String,
           let baseURL = URL(string: wwwroot) {
            detectedMoodleBaseURL = MoodleEndpoint.normalizeBaseURL(baseURL)
        }
        if let sesskey = rawResult["sesskey"] as? String, !sesskey.isEmpty {
            capturedSesskey = sesskey
        }
        if let userID = rawResult["userID"] as? Int, userID > 0 {
            capturedUserID = userID
        }
        if let fullName = rawResult["fullName"] as? String, !fullName.isEmpty {
            capturedFullName = fullName
        }
        if let siteName = rawResult["siteName"] as? String, !siteName.isEmpty {
            capturedSiteName = siteName
        }
        if let avatarStr = rawResult["avatarURL"] as? String, let avatarURL = URL(string: avatarStr) {
            capturedAvatarURL = avatarURL
        }

        let isLoginPage = (rawResult["isLoginPage"] as? Bool) ?? false
        let hasLogout = (rawResult["hasLogout"] as? Bool) ?? false
        isLoggedIntoMoodle = (detectedMoodleBaseURL != nil) && !isLoginPage && hasLogout

        switch extractionPhase {
        case .idle:
            break

        case .tryingMobileLaunch:
            // If launch.php stayed on an HTTP page instead of redirecting to moodlemobile://,
            // fall back to /user/managetoken.php to check for a Moodle Mobile Security Key.
            if let moodleBaseURL = detectedMoodleBaseURL {
                extractionPhase = .tryingManageToken
                extractionStatus = "Checking Moodle security keys…"
                let manageTokenURL = moodleBaseURL.appending(path: "user/managetoken.php")
                webView.load(URLRequest(url: manageTokenURL))
            } else {
                extractionPhase = .idle
                extractionStatus = nil
                errorMessage = "Could not retrieve a mobile token from this Moodle site."
            }

        case .tryingManageToken:
            if let token = await extractMobileSecurityKey(in: webView),
               let moodleBaseURL = detectedMoodleBaseURL {
                extractionPhase = .idle
                extractionStatus = "Signing in…"
                do {
                    try await authManager.signInWithCapturedTokens(
                        siteURL: moodleBaseURL,
                        token: token,
                        privateToken: nil
                    )
                    didCompleteLogin = true
                } catch {
                    extractionPhase = .tryingProfileQR
                    extractionStatus = "Checking Moodle profile QR code…"
                    let profileURL = moodleBaseURL.appending(path: "user/profile.php")
                    webView.load(URLRequest(url: profileURL))
                }
            } else if let moodleBaseURL = detectedMoodleBaseURL {
                // Final fallback: inspect /user/profile.php for a moodlemobile:// QR login link.
                extractionPhase = .tryingProfileQR
                extractionStatus = "Checking Moodle profile QR code…"
                let profileURL = moodleBaseURL.appending(path: "user/profile.php")
                webView.load(URLRequest(url: profileURL))
            } else {
                extractionPhase = .idle
                extractionStatus = nil
                errorMessage = "Mobile Web Services may be disabled on this Moodle server."
            }

        case .tryingProfileQR:
            if let qrLink = await extractProfileQRLink(in: webView),
               let moodleBaseURL = detectedMoodleBaseURL {
                extractionPhase = .idle
                extractionStatus = "Exchanging QR login key…"
                do {
                    try await authManager.signInWithPortalQRPayload(qrLink, fallbackSiteURL: moodleBaseURL)
                    didCompleteLogin = true
                } catch {
                    await completeWithWebSessionFallback(in: webView, moodleBaseURL: moodleBaseURL)
                }
            } else if let moodleBaseURL = detectedMoodleBaseURL {
                await completeWithWebSessionFallback(in: webView, moodleBaseURL: moodleBaseURL)
            } else {
                extractionPhase = .idle
                extractionStatus = nil
                errorMessage = "Could not detect a logged-in Moodle session."
            }
        }
    }

    private func completeWithWebSessionFallback(in webView: WKWebView, moodleBaseURL: URL) async {
        extractionPhase = .idle
        extractionStatus = "Connecting via Moodle web session…"

        let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let host = moodleBaseURL.host()?.lowercased() ?? ""
        let matchingCookies = allCookies.filter { cookie in
            let cookieDomain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return host == cookieDomain || host.hasSuffix("." + cookieDomain)
        }.compactMap(CodableHTTPCookie.init(cookie:))

        guard !matchingCookies.isEmpty else {
            extractionStatus = nil
            errorMessage = "Mobile Web Services are disabled and no browser session cookies were found."
            return
        }

        do {
            try await authManager.signInWithWebSession(
                siteURL: moodleBaseURL,
                cookies: matchingCookies,
                sesskey: capturedSesskey,
                userID: capturedUserID,
                username: "",
                fullName: capturedFullName,
                siteName: capturedSiteName,
                avatarURL: capturedAvatarURL
            )
            didCompleteLogin = true
        } catch {
            extractionStatus = nil
            errorMessage = error.localizedDescription
        }
    }

    private func extractMobileSecurityKey(in webView: WKWebView) async -> String? {
        let js = """
        (() => {
            const rows = Array.from(document.querySelectorAll('table tr'));
            for (const row of rows) {
                const text = row.innerText || '';
                if (text.toLowerCase().includes('moodle mobile') || text.toLowerCase().includes('moodle_mobile_app')) {
                    const cells = row.querySelectorAll('td');
                    for (const cell of cells) {
                        const candidate = (cell.innerText || '').trim();
                        if (/^[a-f0-9]{32}$/i.test(candidate)) {
                            return candidate;
                        }
                    }
                }
            }
            return null;
        })();
        """
        return try? await webView.evaluateJavaScript(js) as? String
    }

    private func extractProfileQRLink(in webView: WKWebView) async -> String? {
        let js = """
        (() => {
            const link = document.querySelector('a[href^="moodlemobile://"]');
            if (link) return link.getAttribute('href');
            const html = document.documentElement ? document.documentElement.innerHTML : '';
            const match = html.match(/moodlemobile:\\/\\/[^"'\\s<>]+/);
            return match ? match[0] : null;
        })();
        """
        return try? await webView.evaluateJavaScript(js) as? String
    }

    private func handleCapturedCallbackURL(_ url: URL) async {
        extractionPhase = .idle
        extractionStatus = "Completing Moodle sign-in…"
        do {
            let parsed = try parser.parse(url.absoluteString)
            guard case .directToken(let parsedSiteURL, _, let token, let privateToken) = parsed else {
                extractionStatus = nil
                errorMessage = "Unexpected callback received from Moodle."
                return
            }

            guard let resolvedURL = parsedSiteURL ?? detectedMoodleBaseURL else {
                extractionStatus = nil
                errorMessage = "Could not determine the Moodle site URL for the captured token."
                return
            }

            try await authManager.signInWithCapturedTokens(
                siteURL: resolvedURL,
                token: token,
                privateToken: privateToken
            )
            didCompleteLogin = true
        } catch {
            extractionStatus = nil
            errorMessage = error.localizedDescription
        }
    }
}

extension PortalWebLoginModel: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "moodlemobile" || scheme == "mellow" {
                decisionHandler(.cancel)
                Task { @MainActor in
                    await handleCapturedCallbackURL(url)
                }
                return
            }

            // Handle target="_blank" or external window links inside the same sheet.
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
                decisionHandler(.cancel)
                return
            }
        }

        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "moodlemobile" || scheme == "mellow" {
                Task { @MainActor in
                    await handleCapturedCallbackURL(url)
                }
                return nil
            }
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        currentURLString = webView.url?.absoluteString ?? currentURLString
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        Task { @MainActor in
            await inspectLoadedPage(webView)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        isLoading = false
        let nsError = error as NSError
        if nsError.code != NSURLErrorCancelled {
            errorMessage = error.localizedDescription
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        isLoading = false
        let nsError = error as NSError
        if nsError.code != NSURLErrorCancelled && nsError.code != 102 {
            errorMessage = error.localizedDescription
        }
    }
}

struct PortalWebLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: PortalWebLoginModel
    @State private var addressBarText: String

    init(initialURL: URL, authManager: AuthManager) {
        _model = State(initialValue: PortalWebLoginModel(
            initialURL: initialURL,
            authManager: authManager
        ))
        _addressBarText = State(initialValue: initialURL.absoluteString)
    }

    var body: some View {
        VStack(spacing: 0) {
            browserToolbar

            if model.isLoggedIntoMoodle, let moodleURL = model.detectedMoodleBaseURL {
                moodleDetectedBanner(moodleURL: moodleURL)
            } else {
                guidanceBanner
            }

            if let errorMessage = model.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(.orange.opacity(0.12))
            }

            PortalWKWebViewRepresentable(model: model, initialURLString: addressBarText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 920, minHeight: 680)
        .onChange(of: model.currentURLString) { _, newValue in
            addressBarText = newValue
        }
        .onChange(of: model.didCompleteLogin) { _, isCompleted in
            if isCompleted {
                dismiss()
            }
        }
    }

    private var browserToolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Button {
                    model.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!model.canGoBack)

                Button {
                    model.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!model.canGoForward)

                Button {
                    model.reload()
                } label: {
                    Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                }
            }
            .buttonStyle(.glass)

            TextField("University Portal or Moodle URL", text: $addressBarText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    model.load(urlString: addressBarText)
                }

            if model.isLoading {
                ProgressView()
                    .controlSize(.small)
            }

            Button("Cancel") {
                dismiss()
            }
            .buttonStyle(.glass)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var guidanceBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.tint)
            Text("Log in to your university's student services portal and click the Moodle link. Once Moodle opens logged in, click Connect Moodle.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if model.detectedMoodleBaseURL != nil {
                Button("Connect Moodle") {
                    model.beginMoodleTokenExtraction()
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.08))
    }

    private func moodleDetectedBanner(moodleURL: URL) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 1) {
                Text("Moodle Session Detected (\(moodleURL.host() ?? moodleURL.absoluteString))")
                    .font(.caption.weight(.semibold))
                if let status = model.extractionStatus {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Click Connect Moodle to finish linking your account.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button("Connect Moodle") {
                model.beginMoodleTokenExtraction()
            }
            .buttonStyle(.glassProminent)
            .controlSize(.small)
            .disabled(model.extractionStatus != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.green.opacity(0.12))
    }
}

private struct PortalWKWebViewRepresentable: NSViewRepresentable {
    let model: PortalWebLoginModel
    let initialURLString: String

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = model
        webView.uiDelegate = model
        model.webView = webView
        if let url = URL(string: initialURLString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
