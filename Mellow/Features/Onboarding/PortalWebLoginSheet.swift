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
    var availableSavedUsername: String?
    var hasPasswordFieldOnPage: Bool = false
    var didSaveCredentialsBanner: Bool = false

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

    private var capturedLoginUsername: String?
    private var capturedLoginPassword: String?
    private var capturedLoginHost: String?
    private var visitedHosts: Set<String> = []
    private var autoFilledPageURLs: Set<String> = []
    private var didStartInitialLoad: Bool = false
    private var didAutoTriggerReconnect: Bool = false

    private let initialURL: URL
    private var effectivePortalURL: URL
    private let reconnectAccount: MoodleAccount?
    private let parser = MoodleQRPayloadParser()
    let authManager: AuthManager

    init(
        initialURL: URL,
        authManager: AuthManager,
        reconnectAccount: MoodleAccount? = nil
    ) {
        self.initialURL = initialURL
        self.effectivePortalURL = initialURL
        self.currentURLString = initialURL.absoluteString
        self.authManager = authManager
        self.reconnectAccount = reconnectAccount
        super.init()

        if let host = initialURL.host()?.lowercased() {
            visitedHosts.insert(host)
        }
        if let accountHost = reconnectAccount?.siteURL.host()?.lowercased() {
            visitedHosts.insert(accountHost)
        }
        authManager.rememberLastPortalURL(initialURL)
    }

    func loadInitialURLWithSavedSession(in webView: WKWebView) {
        guard !didStartInitialLoad else { return }
        didStartInitialLoad = true
        isLoading = true

        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            let cookiesToRestore = await self.loadSavedCookiesForInitialSession()
            if !cookiesToRestore.isEmpty {
                let store = webView.configuration.websiteDataStore.httpCookieStore
                for cookie in cookiesToRestore.compactMap({ $0.toHTTPCookie() }) {
                    await store.setCookie(cookie)
                }
            }
            webView.load(URLRequest(url: self.initialURL))
        }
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
        if let host = url.host()?.lowercased() {
            visitedHosts.insert(host)
        }
        effectivePortalURL = url
        authManager.rememberLastPortalURL(url)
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

    func fillSavedLoginFromButton() {
        guard let webView else { return }
        Task { @MainActor [weak self] in
            await self?.fillSavedLogin(in: webView, force: true)
        }
    }

    func forgetSavedLoginForCurrentSite() {
        let hosts = currentCandidateHosts(for: webView?.url)
        capturedLoginUsername = nil
        capturedLoginPassword = nil
        availableSavedUsername = nil
        didSaveCredentialsBanner = false
        Task {
            await authManager.deleteSavedPortalLogin(for: hosts)
        }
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

    fileprivate func handleCapturedCredentials(username: String, password: String, host: String) {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty else { return }

        if !cleanUser.isEmpty {
            capturedLoginUsername = cleanUser
        }
        capturedLoginPassword = password
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !cleanHost.isEmpty {
            capturedLoginHost = cleanHost
            visitedHosts.insert(cleanHost)
        }

        guard authManager.rememberLoginInfo else { return }

        let targetURL = webView?.url ?? initialURL
        let extraHosts = currentCandidateHosts(for: targetURL)
        let savedUser = cleanUser.isEmpty ? (availableSavedUsername ?? "") : cleanUser
        availableSavedUsername = savedUser.isEmpty ? nil : savedUser
        didSaveCredentialsBanner = !savedUser.isEmpty

        Task { @MainActor [weak self] in
            guard let self else { return }
            let cookies = await self.collectRelevantCookies(from: self.webView, moodleBaseURL: self.detectedMoodleBaseURL)
            await self.authManager.savePortalLoginInfo(
                portalURL: self.initialURL,
                additionalHosts: extraHosts,
                username: savedUser,
                password: password,
                cookies: cookies.portalAndSSOCookies
            )
        }
    }

    private func loadSavedCookiesForInitialSession() async -> [CodableHTTPCookie] {
        var collected: [CodableHTTPCookie] = []

        if let reconnectAccount,
           let credentials = try? await authManager.credentials(for: reconnectAccount.id) {
            collected = CodableHTTPCookie.merge(
                existing: collected,
                incoming: credentials.mergedPortalAndMoodleCookies()
            )
            if let savedUser = credentials.loginUsername, !savedUser.isEmpty {
                capturedLoginUsername = savedUser
                availableSavedUsername = savedUser
            }
            if let savedPass = credentials.loginPassword, !savedPass.isEmpty {
                capturedLoginPassword = savedPass
            }
        }

        if let savedPortal = await authManager.loadSavedPortalLogin(
            for: currentCandidateHosts(for: initialURL)
        ) {
            collected = CodableHTTPCookie.merge(existing: collected, incoming: savedPortal.cookies)
            if capturedLoginUsername == nil, !savedPortal.username.isEmpty {
                capturedLoginUsername = savedPortal.username
                availableSavedUsername = savedPortal.username
            }
            if capturedLoginPassword == nil, !savedPortal.password.isEmpty {
                capturedLoginPassword = savedPortal.password
            }
        }

        return collected
    }

    private func resolveSavedLoginForCurrentPage(pageURL: URL?) async -> (username: String, password: String)? {
        if let saved = await authManager.loadSavedPortalLogin(for: currentCandidateHosts(for: pageURL)) {
            if !saved.username.isEmpty && !saved.password.isEmpty {
                return (saved.username, saved.password)
            }
        }
        if let reconnectAccount,
           let creds = try? await authManager.credentials(for: reconnectAccount.id),
           let user = creds.loginUsername, !user.isEmpty,
           let pass = creds.loginPassword, !pass.isEmpty {
            return (user, pass)
        }
        if let user = capturedLoginUsername, !user.isEmpty,
           let pass = capturedLoginPassword, !pass.isEmpty {
            return (user, pass)
        }
        return nil
    }

    private func fillSavedLogin(in webView: WKWebView, force: Bool) async {
        let pageKey = webView.url?.absoluteString ?? currentURLString
        if !force && autoFilledPageURLs.contains(pageKey) {
            return
        }

        guard let login = await resolveSavedLoginForCurrentPage(pageURL: webView.url) else {
            return
        }
        availableSavedUsername = login.username

        guard let userJSON = encodeJSString(login.username),
              let passJSON = encodeJSString(login.password) else {
            return
        }

        let fillJS = """
        (() => {
            const usernameValue = \(userJSON);
            const passwordValue = \(passJSON);
            const passInput = document.querySelector('input[type="password"]');
            if (!passInput) return false;

            const root = passInput.form || document;
            const candidates = Array.from(root.querySelectorAll('input')).filter(el => {
                if (el === passInput || el.disabled) return false;
                const t = (el.type || 'text').toLowerCase();
                if (!['text', 'email', 'tel', 'number', 'search', ''].includes(t)) return false;
                const style = window.getComputedStyle(el);
                return style.display !== 'none' && style.visibility !== 'hidden';
            });

            const preferred = candidates.find(el => {
                const hint = ((el.name || '') + ' ' + (el.id || '') + ' ' + (el.autocomplete || '') + ' ' + (el.placeholder || '')).toLowerCase();
                return /(user|email|login|code|national|nid|id|account)/.test(hint);
            }) || candidates[0] || null;

            const setNativeValue = (input, val) => {
                const descriptor = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
                if (descriptor && descriptor.set) {
                    descriptor.set.call(input, val);
                } else {
                    input.value = val;
                }
                input.dispatchEvent(new Event('input', { bubbles: true }));
                input.dispatchEvent(new Event('change', { bubbles: true }));
            };

            if (preferred && (!preferred.value || \(force ? "true" : "false"))) {
                setNativeValue(preferred, usernameValue);
            }
            if (!passInput.value || \(force ? "true" : "false")) {
                setNativeValue(passInput, passwordValue);
            }
            return true;
        })();
        """

        if let filled = try? await webView.evaluateJavaScript(fillJS) as? Bool, filled {
            autoFilledPageURLs.insert(pageKey)
            didSaveCredentialsBanner = true
        }
    }

    private func inspectLoadedPage(_ webView: WKWebView) async {
        currentURLString = webView.url?.absoluteString ?? currentURLString
        pageTitle = webView.title ?? pageTitle
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward

        if let host = webView.url?.host()?.lowercased() {
            visitedHosts.insert(host)
        }

        // Detect Moodle context via M.cfg.wwwroot (set on standard Moodle pages) and login inputs.
        let js = """
        (() => {
            const cfg = (window.M && window.M.cfg) ? window.M.cfg : {};
            const wwwroot = cfg.wwwroot || null;
            const sesskey = cfg.sesskey || null;
            const path = window.location.pathname || '';
            const isLoginPage = path.includes('/login/');
            const hasLogout = !!document.querySelector('a[href*="logout.php"], [data-title="logout,moodle"]');
            const hasPasswordField = !!document.querySelector('input[type="password"]');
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
                hasPasswordField: hasPasswordField,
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
            let normalized = MoodleEndpoint.normalizeBaseURL(baseURL)
            detectedMoodleBaseURL = normalized
            if let moodleHost = normalized.host()?.lowercased() {
                visitedHosts.insert(moodleHost)
            }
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
        hasPasswordFieldOnPage = (rawResult["hasPasswordField"] as? Bool) ?? false
        isLoggedIntoMoodle = (detectedMoodleBaseURL != nil) && !isLoginPage && hasLogout

        if hasPasswordFieldOnPage {
            if let saved = await resolveSavedLoginForCurrentPage(pageURL: webView.url) {
                availableSavedUsername = saved.username
                await fillSavedLogin(in: webView, force: false)
            } else {
                availableSavedUsername = nil
            }
        }

        switch extractionPhase {
        case .idle:
            if isLoggedIntoMoodle,
               let reconnectAccount,
               !didAutoTriggerReconnect,
               let detectedHost = detectedMoodleBaseURL?.host()?.lowercased(),
               detectedHost == reconnectAccount.siteURL.host()?.lowercased() {
                didAutoTriggerReconnect = true
                beginMoodleTokenExtraction()
            }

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
                let cookies = await collectRelevantCookies(from: webView, moodleBaseURL: moodleBaseURL)
                do {
                    try await authManager.signInWithCapturedTokens(
                        siteURL: moodleBaseURL,
                        token: token,
                        privateToken: nil,
                        portalURL: initialURL,
                        portalCookies: cookies.portalAndSSOCookies,
                        loginMethod: .portalWeb,
                        loginUsername: authManager.rememberLoginInfo ? capturedLoginUsername : nil,
                        loginPassword: authManager.rememberLoginInfo ? capturedLoginPassword : nil
                    )
                    await persistSavedPortalIfNeeded(cookies: cookies.portalAndSSOCookies)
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
                let cookies = await collectRelevantCookies(from: webView, moodleBaseURL: moodleBaseURL)
                do {
                    try await authManager.signInWithPortalQRPayload(
                        qrLink,
                        fallbackSiteURL: moodleBaseURL,
                        portalURL: initialURL,
                        portalCookies: cookies.portalAndSSOCookies,
                        loginUsername: authManager.rememberLoginInfo ? capturedLoginUsername : nil,
                        loginPassword: authManager.rememberLoginInfo ? capturedLoginPassword : nil
                    )
                    await persistSavedPortalIfNeeded(cookies: cookies.portalAndSSOCookies)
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

        let cookies = await collectRelevantCookies(from: webView, moodleBaseURL: moodleBaseURL)
        guard !cookies.moodleCookies.isEmpty else {
            extractionStatus = nil
            errorMessage = "Mobile Web Services are disabled and no browser session cookies were found."
            return
        }

        do {
            try await authManager.signInWithWebSession(
                siteURL: moodleBaseURL,
                cookies: cookies.moodleCookies,
                portalCookies: cookies.portalAndSSOCookies,
                portalURL: initialURL,
                sesskey: capturedSesskey,
                userID: capturedUserID,
                username: "",
                fullName: capturedFullName,
                siteName: capturedSiteName,
                avatarURL: capturedAvatarURL,
                loginUsername: authManager.rememberLoginInfo ? capturedLoginUsername : nil,
                loginPassword: authManager.rememberLoginInfo ? capturedLoginPassword : nil
            )
            await persistSavedPortalIfNeeded(cookies: cookies.portalAndSSOCookies)
            didCompleteLogin = true
        } catch {
            extractionStatus = nil
            errorMessage = error.localizedDescription
        }
    }

    private func collectRelevantCookies(
        from webView: WKWebView?,
        moodleBaseURL: URL?
    ) async -> (moodleCookies: [CodableHTTPCookie], portalAndSSOCookies: [CodableHTTPCookie]) {
        guard let webView else { return ([], []) }
        let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()

        let moodleHost = moodleBaseURL?.host()?.lowercased() ?? ""
        var relevantHosts = visitedHosts
        if !moodleHost.isEmpty {
            relevantHosts.insert(moodleHost)
        }
        if let initialHost = initialURL.host()?.lowercased() {
            relevantHosts.insert(initialHost)
        }

        let moodleCookies = allCookies.filter { cookie in
            guard !moodleHost.isEmpty else { return false }
            let cookieDomain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return moodleHost == cookieDomain || moodleHost.hasSuffix("." + cookieDomain)
        }.compactMap(CodableHTTPCookie.init(cookie:))

        let portalAndSSOCookies = allCookies.filter { cookie in
            let cookieDomain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            guard !cookieDomain.isEmpty else { return false }
            return relevantHosts.contains { host in
                host == cookieDomain || host.hasSuffix("." + cookieDomain) || cookieDomain.hasSuffix("." + host)
            }
        }.compactMap(CodableHTTPCookie.init(cookie:))

        return (moodleCookies, portalAndSSOCookies)
    }

    private func persistSavedPortalIfNeeded(cookies: [CodableHTTPCookie]) async {
        guard authManager.rememberLoginInfo else { return }
        let hosts = currentCandidateHosts(for: webView?.url)
        let savedUser = capturedLoginUsername ?? availableSavedUsername ?? ""
        let savedPass = capturedLoginPassword ?? ""
        await authManager.savePortalLoginInfo(
            portalURL: initialURL,
            additionalHosts: hosts,
            username: savedUser,
            password: savedPass,
            cookies: cookies
        )
    }

    private func currentCandidateHosts(for url: URL?) -> [String] {
        var hosts: [String] = []
        var seen: Set<String> = []
        let candidates: [String?] = [
            url?.host(),
            capturedLoginHost,
            initialURL.host(),
            reconnectAccount?.portalURL?.host(),
            reconnectAccount?.siteURL.host()
        ]
        for candidate in candidates {
            if let host = candidate?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               !host.isEmpty,
               !seen.contains(host) {
                seen.insert(host)
                hosts.append(host)
            }
        }
        return hosts
    }

    private func encodeJSString(_ value: String) -> String? {
        guard let data = try? JSONEncoder().encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }
        return string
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

            let cookies = await collectRelevantCookies(from: webView, moodleBaseURL: resolvedURL)
            try await authManager.signInWithCapturedTokens(
                siteURL: resolvedURL,
                token: token,
                privateToken: privateToken,
                portalURL: initialURL,
                portalCookies: cookies.portalAndSSOCookies,
                loginMethod: .portalWeb,
                loginUsername: authManager.rememberLoginInfo ? capturedLoginUsername : nil,
                loginPassword: authManager.rememberLoginInfo ? capturedLoginPassword : nil
            )
            await persistSavedPortalIfNeeded(cookies: cookies.portalAndSSOCookies)
            didCompleteLogin = true
        } catch {
            extractionStatus = nil
            errorMessage = error.localizedDescription
        }
    }

    fileprivate static let credentialCaptureScriptSource = """
    (() => {
        if (window.__mellowCredHooked) return;
        window.__mellowCredHooked = true;

        const findUsernameForPassword = (passInput) => {
            const root = passInput.form || document;
            const inputs = Array.from(root.querySelectorAll('input')).filter(el => {
                if (el === passInput || el.disabled) return false;
                const t = (el.type || 'text').toLowerCase();
                if (!['text', 'email', 'tel', 'number', 'search', ''].includes(t)) return false;
                const style = window.getComputedStyle(el);
                return style.display !== 'none' && style.visibility !== 'hidden';
            });
            const nonEmpty = inputs.filter(el => (el.value || '').trim().length > 0);
            const preferred = nonEmpty.find(el => {
                const hint = ((el.name || '') + ' ' + (el.id || '') + ' ' + (el.autocomplete || '') + ' ' + (el.placeholder || '')).toLowerCase();
                return /(user|email|login|code|national|nid|id|account)/.test(hint);
            });
            return (preferred || nonEmpty[0] || {}).value || '';
        };

        const captureFromPasswordInput = (passInput) => {
            if (!passInput || !passInput.value) return;
            const password = passInput.value;
            const username = String(findUsernameForPassword(passInput)).trim();
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mellowCredentialBridge) {
                window.webkit.messageHandlers.mellowCredentialBridge.postMessage({
                    username: username,
                    password: password,
                    host: window.location.hostname || ''
                });
            }
        };

        const scanAndCapture = (container) => {
            const root = (container && container.querySelector) ? container : document;
            const passInput = root.querySelector('input[type="password"]');
            if (passInput && passInput.value) {
                captureFromPasswordInput(passInput);
            }
        };

        document.addEventListener('submit', (e) => {
            scanAndCapture(e.target);
        }, true);

        document.addEventListener('click', (e) => {
            const btn = e.target && e.target.closest ? e.target.closest('button, input[type="submit"], a[role="button"]') : null;
            if (btn) {
                scanAndCapture(btn.form || document);
            }
        }, true);

        document.addEventListener('keydown', (e) => {
            if (e.key === 'Enter') {
                scanAndCapture((e.target && e.target.form) || document);
            }
        }, true);

        document.addEventListener('change', (e) => {
            if (e.target && e.target.tagName === 'INPUT' && (e.target.type || '').toLowerCase() === 'password') {
                captureFromPasswordInput(e.target);
            }
        }, true);
    })();
    """
}

private final class CredentialBridgeHandler: NSObject, WKScriptMessageHandler {
    weak var model: PortalWebLoginModel?

    init(model: PortalWebLoginModel) {
        self.model = model
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let password = dict["password"] as? String,
              !password.isEmpty else {
            return
        }
        let username = dict["username"] as? String ?? ""
        let host = dict["host"] as? String ?? ""
        Task { @MainActor [weak model] in
            model?.handleCapturedCredentials(username: username, password: password, host: host)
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

            if let host = url.host()?.lowercased() {
                visitedHosts.insert(host)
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
            if let host = url.host()?.lowercased() {
                visitedHosts.insert(host)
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

    init(
        initialURL: URL,
        authManager: AuthManager,
        reconnectAccount: MoodleAccount? = nil
    ) {
        _model = State(initialValue: PortalWebLoginModel(
            initialURL: initialURL,
            authManager: authManager,
            reconnectAccount: reconnectAccount
        ))
        _addressBarText = State(initialValue: initialURL.absoluteString)
    }

    var body: some View {
        @Bindable var bindableAuth = model.authManager

        VStack(spacing: 0) {
            browserToolbar

            if model.isLoggedIntoMoodle, let moodleURL = model.detectedMoodleBaseURL {
                moodleDetectedBanner(moodleURL: moodleURL)
            } else {
                guidanceBanner(rememberLoginInfo: $bindableAuth.rememberLoginInfo)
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

            PortalWKWebViewRepresentable(model: model)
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

    private func guidanceBanner(rememberLoginInfo: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.tint)
            Text("Log in to your university's student services portal and click the Moodle link. Once Moodle opens logged in, click Connect Moodle.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()

            if model.hasPasswordFieldOnPage, let savedUser = model.availableSavedUsername, !savedUser.isEmpty {
                Button {
                    model.fillSavedLoginFromButton()
                } label: {
                    Label("Fill \(savedUser)", systemImage: "key.fill")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .help("Fill saved login info from macOS Keychain")

                Button {
                    model.forgetSavedLoginForCurrentSite()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .help("Forget saved login info for this portal")
            }

            Toggle(isOn: rememberLoginInfo) {
                Label("Save Login", systemImage: "lock.shield")
                    .font(.caption)
            }
            .toggleStyle(.checkbox)
            .help("Save portal URL, session cookies, and login info in macOS Keychain")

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
                    Text("Click Connect Moodle to finish linking your account and saving session cookies.")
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

    func makeCoordinator() -> CredentialBridgeHandler {
        CredentialBridgeHandler(model: model)
    }

    func makeNSView(context: Context) -> WKWebView {
        let userContentController = WKUserContentController()
        let script = WKUserScript(
            source: PortalWebLoginModel.credentialCaptureScriptSource,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        userContentController.addUserScript(script)
        userContentController.add(context.coordinator, name: "mellowCredentialBridge")

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = model
        webView.uiDelegate = model
        model.webView = webView
        model.loadInitialURLWithSavedSession(in: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: CredentialBridgeHandler) {
        nsView.stopLoading()
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "mellowCredentialBridge")
    }
}
