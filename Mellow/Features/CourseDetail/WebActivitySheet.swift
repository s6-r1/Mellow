import AppKit
import Observation
import SwiftUI
import WebKit

struct WebActivityRequest: Identifiable, Sendable, Equatable {
    var id = UUID()
    var title: String
    var targetURL: URL
    var cookies: [CodableHTTPCookie]?
    var isPreparing: Bool = false
    var statusMessage: String? = nil
}

@MainActor
@Observable
final class WebActivityModel: NSObject {
    var currentURL: URL
    var isLoading = true
    var canGoBack = false
    var canGoForward = false
    var errorMessage: String?

    fileprivate weak var webView: WKWebView?
    private var loadedSignature: String?
    private weak var activeNavigation: WKNavigation?

    init(request: WebActivityRequest) {
        self.currentURL = request.targetURL
        super.init()
    }

    func sync(request: WebActivityRequest, with webView: WKWebView? = nil) {
        let targetWebView = webView ?? self.webView
        if request.isPreparing {
            isLoading = true
            errorMessage = nil
            currentURL = request.targetURL
            return
        }

        let signature = "\(request.id.uuidString)|\(request.targetURL.absoluteString)"
        guard loadedSignature != signature, let targetWebView else { return }
        loadedSignature = signature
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
        isLoading = false
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        if let url = webView.url {
            currentURL = url
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if let activeNavigation, navigation !== activeNavigation { return }
        isLoading = false
        let nsError = error as NSError
        if nsError.code != NSURLErrorCancelled {
            errorMessage = error.localizedDescription
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if let activeNavigation, navigation !== activeNavigation { return }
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
