import AppKit
import Observation
import SwiftUI
import WebKit

private nonisolated struct YouTubeOEmbedResponse: Decodable, Sendable {
    let title: String?
}

@MainActor
@Observable
final class YouTubePlayerModel: NSObject {
    var isLoading = true
    var errorMessage: String?
    var resolvedTitle: String?

    fileprivate weak var webView: WKWebView?
    fileprivate var loadedKey: String = ""
    fileprivate var fetchedTitleVideoID: String?
    private weak var activeNavigation: WKNavigation?

    private static let safariUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    private static var appRefererOrigin: String {
        let bundleID = (Bundle.main.bundleIdentifier ?? "sa.mellow")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let safeID = bundleID.isEmpty ? "sa.mellow" : bundleID
        return "https://\(safeID)/"
    }

    func load(video: YouTubeVideoInfo, into webView: WKWebView, force: Bool = false) {
        let key = video.videoID
        guard force || loadedKey != key else { return }
        loadedKey = key
        isLoading = true
        errorMessage = nil

        if webView.customUserAgent != Self.safariUserAgent {
            webView.customUserAgent = Self.safariUserAgent
        }

        if fetchedTitleVideoID != video.videoID {
            fetchedTitleVideoID = video.videoID
            resolvedTitle = nil
            fetchVideoTitleIfNeeded(for: video)
        }

        var request = URLRequest(url: video.embedURL)
        // YouTube rejects a youtube.com Referer with Error 152-4; identify the native app bundle origin instead.
        request.setValue(Self.appRefererOrigin, forHTTPHeaderField: "Referer")
        activeNavigation = webView.load(request)
    }

    func loadIfNeeded(video: YouTubeVideoInfo) {
        guard let webView else { return }
        load(video: video, into: webView)
    }

    func reload(video: YouTubeVideoInfo) {
        guard let webView else { return }
        load(video: video, into: webView, force: true)
    }

    func pausePlayback() {
        webView?.evaluateJavaScript("document.querySelector('video')?.pause();")
    }

    private func fetchVideoTitleIfNeeded(for video: YouTubeVideoInfo) {
        let trimmed = video.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let needsTitle = trimmed.isEmpty ||
            trimmed == "YouTube Video" ||
            trimmed == video.videoID ||
            trimmed.contains("youtube.com") ||
            trimmed.contains("youtu.be")
        guard needsTitle else { return }

        var components = URLComponents(string: "https://www.youtube.com/oembed")
        components?.queryItems = [
            URLQueryItem(name: "url", value: video.watchURL.absoluteString),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let oembedURL = components?.url else { return }

        let targetVideoID = video.videoID
        Task { @MainActor [weak self] in
            guard let (data, response) = try? await URLSession.shared.data(from: oembedURL),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(YouTubeOEmbedResponse.self, from: data),
                  let fetchedTitle = decoded.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !fetchedTitle.isEmpty,
                  self?.fetchedTitleVideoID == targetVideoID else {
                return
            }
            self?.resolvedTitle = fetchedTitle
        }
    }
}

extension YouTubePlayerModel: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            if let yt = YouTubeURLParser.parse(url) {
                load(video: yt, into: webView, force: true)
                decisionHandler(.cancel)
                return
            }
            NSWorkspace.shared.open(url)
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
            if let yt = YouTubeURLParser.parse(url) {
                load(video: yt, into: webView, force: true)
            } else {
                NSWorkspace.shared.open(url)
            }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        activeNavigation = navigation
        isLoading = true
        errorMessage = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let activeNavigation, navigation !== activeNavigation { return }
        isLoading = false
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

@MainActor
private final class YouTubeFullscreenController: NSObject, NSWindowDelegate {
    static let shared = YouTubeFullscreenController()

    private var window: NSWindow?

    func present(video: YouTubeVideoInfo) {
        if let existing = window {
            existing.delegate = nil
            existing.close()
            window = nil
        }

        let initialFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 720)
        let newWindow = NSWindow(
            contentRect: initialFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.collectionBehavior = [.fullScreenPrimary]
        newWindow.title = video.title ?? "YouTube Video"
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self
        newWindow.backgroundColor = .black

        let rootView = YouTubePlayerView(
            video: video,
            showsLoadingOverlay: true,
            isFullscreenPresentation: true,
            onClose: { [weak newWindow] in
                guard let newWindow else { return }
                if newWindow.styleMask.contains(.fullScreen) {
                    newWindow.toggleFullScreen(nil)
                } else {
                    newWindow.close()
                }
            }
        )
        newWindow.contentView = NSHostingView(rootView: rootView)
        window = newWindow

        newWindow.makeKeyAndOrderFront(nil)
        Task { @MainActor [weak newWindow] in
            guard let newWindow, !newWindow.styleMask.contains(.fullScreen) else { return }
            newWindow.toggleFullScreen(nil)
        }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let closedWindow = notification.object as? NSWindow, closedWindow === window else {
            return
        }
        closedWindow.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closedWindow = notification.object as? NSWindow, closedWindow === window else {
            return
        }
        closedWindow.delegate = nil
        window = nil
    }
}

struct YouTubePlayerView: View {
    let video: YouTubeVideoInfo
    var showsLoadingOverlay: Bool = true
    var isFullscreenPresentation: Bool = false
    var onLoadingChanged: ((Bool) -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @State private var model = YouTubePlayerModel()

    var body: some View {
        VStack(spacing: 0) {
            playerHeader

            Divider()

            if let errorMessage = model.errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button("Open in Browser") {
                        NSWorkspace.shared.open(video.watchURL)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.orange.opacity(0.12))
            }

            ZStack {
                YouTubeWebRepresentable(
                    video: video,
                    model: model
                )

                if showsLoadingOverlay && model.isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Loading video…")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .colorScheme(.dark)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 18)
                    .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .modifier(YouTubeFrameModifier(isFullscreenPresentation: isFullscreenPresentation))
            .background(Color.black)
            .animation(.easeInOut(duration: 0.2), value: model.isLoading)
        }
        .clipShape(RoundedRectangle(cornerRadius: isFullscreenPresentation ? 0 : 14, style: .continuous))
        .overlay {
            if !isFullscreenPresentation {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            }
        }
        .onAppear {
            onLoadingChanged?(model.isLoading)
        }
        .onChange(of: video.videoID) { _, _ in
            model.loadIfNeeded(video: video)
        }
        .onChange(of: model.isLoading) { _, newValue in
            onLoadingChanged?(newValue)
        }
    }

    private var playerHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.rectangle.fill")
                .font(.body)
                .foregroundStyle(.red)

            VStack(alignment: .leading, spacing: 1) {
                Text(displayTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text("youtube.com/watch?v=\(video.videoID)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if model.isLoading {
                ProgressView()
                    .controlSize(.small)
            }

            HStack(spacing: 4) {
                if !isFullscreenPresentation {
                    Button {
                        model.pausePlayback()
                        YouTubeFullscreenController.shared.present(video: video)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .help("Open in Full Screen")
                }

                Button {
                    model.reload(video: video)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Reload Video")

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(video.watchURL.absoluteString, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .help("Copy YouTube URL")

                Button {
                    NSWorkspace.shared.open(video.watchURL)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                }
                .help("Open in External Browser")

                if let onClose {
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .help(isFullscreenPresentation ? "Exit Full Screen" : "Close Video Player")
                }
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.background.secondary)
    }

    private var displayTitle: String {
        if let resolved = model.resolvedTitle, !resolved.isEmpty {
            return resolved
        }
        if let title = video.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        return "YouTube Video"
    }
}

private struct YouTubeFrameModifier: ViewModifier {
    let isFullscreenPresentation: Bool

    func body(content: Content) -> some View {
        if isFullscreenPresentation {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: .infinity, minHeight: 340)
        }
    }
}

private final class YouTubeFullscreenContainerView: NSView {
    weak var webView: WKWebView?

    override func layout() {
        super.layout()
        if let webView, webView.superview === self {
            webView.frame = bounds
        }
    }
}

private struct YouTubeWebRepresentable: NSViewRepresentable {
    let video: YouTubeVideoInfo
    let model: YouTubePlayerModel

    func makeNSView(context: Context) -> NSView {
        let container = YouTubeFullscreenContainerView(frame: .zero)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop

        let webView = WKWebView(frame: container.bounds, configuration: configuration)
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = model
        webView.uiDelegate = model
        webView.allowsBackForwardNavigationGestures = false
        container.webView = webView
        container.addSubview(webView)

        model.webView = webView
        model.load(video: video, into: webView)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        if let container = nsView as? YouTubeFullscreenContainerView {
            container.webView?.stopLoading()
        }
    }
}

#if DEBUG
#Preview {
    if let sample = YouTubeURLParser.parse(
        URL(string: "https://www.youtube.com/watch?v=b5OTdsrHAcs")!,
        title: "L03_PME_Marking Out and Measuring Equipment"
    ) {
        YouTubePlayerView(video: sample)
            .padding()
            .frame(width: 640, height: 440)
    }
}
#endif
