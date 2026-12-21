import AppKit
import Observation
import SwiftUI
import WebKit

struct WebActivitySavedLogin: Sendable, Equatable {
    let username: String
    let password: String
}

struct PreparedWebActivitySession: Sendable, Equatable {
    let url: URL
    let cookies: [CodableHTTPCookie]?
    let savedLogin: WebActivitySavedLogin?
    let moodleHost: String?
}

struct WebActivityRequest: Identifiable, Sendable, Equatable {
    var id = UUID()
    var title: String
    var targetURL: URL
    var cookies: [CodableHTTPCookie]?
    var savedLogin: WebActivitySavedLogin? = nil
    var moodleHost: String? = nil
    var isPreparing: Bool = false
    var statusMessage: String? = nil
    var onCookiesUpdated: (@MainActor @Sendable ([CodableHTTPCookie]) -> Void)? = nil

    static func == (lhs: WebActivityRequest, rhs: WebActivityRequest) -> Bool {
        lhs.id == rhs.id &&
            lhs.title == rhs.title &&
            lhs.targetURL == rhs.targetURL &&
            lhs.cookies == rhs.cookies &&
            lhs.savedLogin == rhs.savedLogin &&
            lhs.moodleHost == rhs.moodleHost &&
            lhs.isPreparing == rhs.isPreparing &&
            lhs.statusMessage == rhs.statusMessage
    }
}

@MainActor
@Observable
final class WebActivityModel: NSObject {
    var currentURL: URL
    var isLoading = true
    var isAutoSigningIn = false
    var canGoBack = false
    var canGoForward = false
    var errorMessage: String?

    fileprivate weak var webView: WKWebView?
    private var loadedSignature: String?
    private var activeRequest: WebActivityRequest
    private var didAttemptAutoLogin = false
    private weak var activeNavigation: WKNavigation?

    init(request: WebActivityRequest) {
        self.currentURL = request.targetURL
        self.activeRequest = request
        super.init()
    }

    func sync(request: WebActivityRequest, with webView: WKWebView? = nil) {
        activeRequest = request
        let targetWebView = webView ?? self.webView
        if request.isPreparing {
            isLoading = true
            isAutoSigningIn = false
            errorMessage = nil
            currentURL = request.targetURL
            return
        }

        let signature = "\(request.id.uuidString)|\(request.targetURL.absoluteString)"
        guard loadedSignature != signature, let targetWebView else { return }
        loadedSignature = signature
        didAttemptAutoLogin = false
        isAutoSigningIn = false
        isLoading = true
        errorMessage = nil
        currentURL = request.targetURL

        prepareAndLoad(
            targetWebView,
            initialURL: request.targetURL,
            cookies: request.cookies,
            expectedSignature: signature
        )
    }

    private func prepareAndLoad(
        _ webView: WKWebView,
        initialURL: URL,
        cookies: [CodableHTTPCookie]?,
        expectedSignature: String
    ) {
        Task { @MainActor [weak self] in
            if let cookies, !cookies.isEmpty {
                let store = webView.configuration.websiteDataStore.httpCookieStore
                for cookie in cookies.compactMap({ $0.toHTTPCookie() }) {
                    await store.setCookie(cookie)
                }
            }
            guard let self, self.loadedSignature == expectedSignature else { return }
            self.activeNavigation = webView.load(URLRequest(url: initialURL))
        }
    }

    private func isMatchingMoodleHost(_ url: URL) -> Bool {
        guard let targetHost = url.host()?.lowercased(),
              let expectedHost = activeRequest.moodleHost?.lowercased(),
              !expectedHost.isEmpty else {
            return false
        }
        return targetHost == expectedHost || targetHost.hasSuffix("." + expectedHost)
    }

    private func handleFinishedLoad(in webView: WKWebView, url: URL) async {
        guard isMatchingMoodleHost(url) else {
            isAutoSigningIn = false
            isLoading = false
            return
        }

        if let savedLogin = activeRequest.savedLogin,
           !didAttemptAutoLogin,
           await attemptAutoLoginIfNeeded(in: webView, url: url, login: savedLogin) {
            didAttemptAutoLogin = true
            isAutoSigningIn = true
            isLoading = true
            return
        }

        isAutoSigningIn = false
        isLoading = false

        let isLoginPage = url.path.lowercased().contains("/login/")
        if !isLoginPage, let onCookiesUpdated = activeRequest.onCookiesUpdated {
            await persistMoodleCookies(from: webView, moodleHost: activeRequest.moodleHost, callback: onCookiesUpdated)
        }
    }

    private func attemptAutoLoginIfNeeded(
        in webView: WKWebView,
        url: URL,
        login: WebActivitySavedLogin
    ) async -> Bool {
        let isLoginPath = url.path.lowercased().contains("/login/")
        guard let userJSON = encodeJSString(login.username),
              let passJSON = encodeJSString(login.password) else {
            return false
        }

        let js = """
        (() => {
            const passInput = document.querySelector('input[type="password"]');
            if (!passInput) return false;

            const form = passInput.form;
            const formAction = ((form && form.getAttribute('action')) || '').toLowerCase();
            const isLoginPage = \(isLoginPath ? "true" : "false") || formAction.includes('/login');
            if (!isLoginPage) return false;

            const root = form || document;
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
            if (!preferred) return false;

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

            setNativeValue(preferred, \(userJSON));
            setNativeValue(passInput, \(passJSON));

            const submitButton = root.querySelector('#loginbtn, button[type="submit"], input[type="submit"]');
            if (submitButton) {
                submitButton.click();
                return true;
            }
            if (form) {
                if (typeof form.requestSubmit === 'function') {
                    form.requestSubmit();
                } else {
                    form.submit();
                }
                return true;
            }
            return false;
        })();
        """

        return (try? await webView.evaluateJavaScript(js) as? Bool) ?? false
    }

    private func persistMoodleCookies(
        from webView: WKWebView,
        moodleHost: String?,
        callback: @escaping @MainActor @Sendable ([CodableHTTPCookie]) -> Void
    ) async {
        guard let expectedHost = moodleHost?.lowercased(), !expectedHost.isEmpty else { return }
        let allCookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let matching = allCookies.filter { cookie in
            let cookieDomain = cookie.domain
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            return !cookieDomain.isEmpty &&
                (expectedHost == cookieDomain || expectedHost.hasSuffix("." + cookieDomain))
        }.compactMap(CodableHTTPCookie.init(cookie:))

        if !matching.isEmpty {
            callback(matching)
        }
    }

    private func encodeJSString(_ value: String) -> String? {
        guard let data = try? JSONEncoder().encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }
        return string
    }

    func goBack() {
        webView?.goBack()
    }

    func goForward() {
        webView?.goForward()
    }

    func reload() {
        if isLoading {
            webView?.stopLoading()
        } else {
            webView?.reload()
        }
    }
}

extension WebActivityModel: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           !["http", "https", "about", "blob", "data"].contains(scheme) {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }

        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            activeNavigation = webView.load(URLRequest(url: url))
            decisionHandler(.cancel)
            return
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
            activeNavigation = webView.load(URLRequest(url: url))
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        activeNavigation = navigation
        isLoading = true
        errorMessage = nil
        if let url = webView.url {
            currentURL = url
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let activeNavigation, navigation !== activeNavigation { return }
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        guard let url = webView.url else {
            isAutoSigningIn = false
            isLoading = false
            return
        }
        currentURL = url
        Task { @MainActor [weak self, weak webView] in
            guard let self, let webView else { return }
            await self.handleFinishedLoad(in: webView, url: url)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if let activeNavigation, navigation !== activeNavigation { return }
        isAutoSigningIn = false
        isLoading = false
        let nsError = error as NSError
        if nsError.code != NSURLErrorCancelled {
            errorMessage = error.localizedDescription
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if let activeNavigation, navigation !== activeNavigation { return }
        isAutoSigningIn = false
        isLoading = false
        let nsError = error as NSError
        if nsError.code != NSURLErrorCancelled && nsError.code != 102 {
            errorMessage = error.localizedDescription
        }
    }
}

struct WebActivitySheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: WebActivityRequest

    var body: some View {
        WebActivityContentView(request: request, showsDoneButton: true) {
            dismiss()
        }
        .frame(minWidth: 920, minHeight: 680)
    }
}

struct WebActivityContentView: View {
    let request: WebActivityRequest
    var showsDoneButton: Bool = true
    var onDismiss: (() -> Void)? = nil
    @State private var model: WebActivityModel

    init(
        request: WebActivityRequest,
        showsDoneButton: Bool = true,
        onDismiss: (() -> Void)? = nil
    ) {
        self.request = request
        self.showsDoneButton = showsDoneButton
        self.onDismiss = onDismiss
        _model = State(initialValue: WebActivityModel(request: request))
    }

    private var showsLoadingOverlay: Bool {
        request.isPreparing || (model.isLoading && model.errorMessage == nil)
    }

    private var loadingStatusText: String {
        if request.isPreparing {
            return request.statusMessage ?? "Preparing \(request.title)…"
        }
        if model.isAutoSigningIn {
            return "Signing in to \(request.title)…"
        }
        return "Loading \(request.title)…"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Button {
                        model.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(request.isPreparing || !model.canGoBack)

                    Button {
                        model.goForward()
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(request.isPreparing || !model.canGoForward)

                    Button {
                        model.reload()
                    } label: {
                        Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
                    }
                    .disabled(request.isPreparing)
                }
                .buttonStyle(.glass)

                VStack(alignment: .leading, spacing: 1) {
                    Text(request.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(model.currentURL.absoluteString)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if request.isPreparing || model.isLoading {
                    ProgressView()
                        .controlSize(.small)
                }

                if showsDoneButton {
                    Button {
                        NSWorkspace.shared.open(model.currentURL)
                    } label: {
                        Label("Open in Browser", systemImage: "safari")
                    }
                    .buttonStyle(.glass)

                    Button {
                        onDismiss?()
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .buttonStyle(.glassProminent)
                } else {
                    Button {
                        NSWorkspace.shared.open(model.currentURL)
                    } label: {
                        Label("Open in Browser", systemImage: "safari")
                    }
                    .buttonStyle(.glassProminent)

                    if let onDismiss {
                        Button {
                            onDismiss()
                        } label: {
                            Label("Close", systemImage: "xmark")
                        }
                        .buttonStyle(.glass)
                        .help("Close")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)

            Divider()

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

            ZStack {
                WebActivityRepresentable(model: model, request: request)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showsLoadingOverlay {
                    ZStack {
                        Color(nsColor: .windowBackgroundColor)
                            .opacity(0.94)

                        VStack(spacing: 12) {
                            ProgressView()
                                .controlSize(.large)
                            Text(loadingStatusText)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: showsLoadingOverlay)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: request) { _, newRequest in
            model.sync(request: newRequest)
        }
    }
}

private struct WebActivityRepresentable: NSViewRepresentable {
    let model: WebActivityModel
    let request: WebActivityRequest

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = model
        webView.uiDelegate = model
        model.webView = webView
        model.sync(request: request, with: webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) {
        nsView.stopLoading()
    }
}
