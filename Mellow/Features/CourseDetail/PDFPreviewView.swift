import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct PDFPreviewView: View {
    let fileURL: URL
    let title: String

    @State private var currentPage: Int = 1
    @State private var totalPages: Int = 0
    @State private var scaleFactor: CGFloat = 1.0
    @State private var shouldFitToWidth: Bool = true
    @State private var zoomCommandToken: Int = 0
    @State private var zoomDelta: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            pdfToolbar

            Divider()

            PDFKitRepresentable(
                url: fileURL,
                currentPage: $currentPage,
                totalPages: $totalPages,
                scaleFactor: $scaleFactor,
                shouldFitToWidth: $shouldFitToWidth,
                zoomCommandToken: zoomCommandToken,
                zoomDelta: zoomDelta
            )
            .frame(maxWidth: .infinity, minHeight: 460, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var pdfToolbar: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.richtext.fill")
                .foregroundStyle(.tint)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if totalPages > 0 {
                    Text("Page \(currentPage) of \(totalPages)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 4) {
                Button {
                    shouldFitToWidth = false
                    zoomDelta = -0.15
                    zoomCommandToken += 1
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .help("Zoom Out")

                Button {
                    shouldFitToWidth = true
                    zoomDelta = 0
                    zoomCommandToken += 1
                } label: {
                    Text("\(Int((scaleFactor * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .frame(minWidth: 42)
                }
                .help("Fit Page Width")

                Button {
                    shouldFitToWidth = false
                    zoomDelta = 0.15
                    zoomCommandToken += 1
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .help("Zoom In")
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Button {
                Self.openInPreviewApp(fileURL)
            } label: {
                Label("Open in Preview", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help("Open in macOS Preview")

            Button {
                saveCopy()
            } label: {
                Label("Save…", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.background.secondary)
    }

    static func openInPreviewApp(_ fileURL: URL) {
        let previewAppURL = URL(fileURLWithPath: "/System/Applications/Preview.app")
        if FileManager.default.fileExists(atPath: previewAppURL.path(percentEncoded: false)) {
            NSWorkspace.shared.open(
                [fileURL],
                withApplicationAt: previewAppURL,
                configuration: NSWorkspace.OpenConfiguration()
            )
        } else {
            NSWorkspace.shared.open(fileURL)
        }
    }

    private func saveCopy() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = fileURL.lastPathComponent
        if panel.runModal() == .OK, let destination = panel.url {
            if FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)) {
                try? FileManager.default.removeItem(at: destination)
            }
            try? FileManager.default.copyItem(at: fileURL, to: destination)
        }
    }
}

private struct PDFKitRepresentable: NSViewRepresentable {
    let url: URL
    @Binding var currentPage: Int
    @Binding var totalPages: Int
    @Binding var scaleFactor: CGFloat
    @Binding var shouldFitToWidth: Bool
    let zoomCommandToken: Int
    let zoomDelta: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.autoScales = true
        pdfView.displaysPageBreaks = true
        pdfView.backgroundColor = .textBackgroundColor

        context.coordinator.observe(pdfView)
        loadDocumentIfNeeded(into: pdfView, coordinator: context.coordinator)
        return pdfView
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        context.coordinator.parent = self
        loadDocumentIfNeeded(into: pdfView, coordinator: context.coordinator)

        if context.coordinator.lastZoomCommandToken != zoomCommandToken {
            context.coordinator.lastZoomCommandToken = zoomCommandToken
            if shouldFitToWidth {
                pdfView.autoScales = true
            } else {
                pdfView.autoScales = false
                let nextScale = min(max(pdfView.scaleFactor + zoomDelta, 0.35), 4.0)
                pdfView.scaleFactor = nextScale
            }
            scaleFactor = pdfView.scaleFactor
        }
    }

    private func loadDocumentIfNeeded(into pdfView: PDFView, coordinator: Coordinator) {
        guard coordinator.loadedURL != url else { return }
        coordinator.loadedURL = url
        if let document = PDFDocument(url: url) {
            pdfView.document = document
            pdfView.autoScales = true
            DispatchQueue.main.async {
                totalPages = document.pageCount
                currentPage = 1
                scaleFactor = pdfView.scaleFactor
            }
        }
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: PDFKitRepresentable
        var loadedURL: URL?
        var lastZoomCommandToken: Int = 0
        private var observers: [NSObjectProtocol] = []

        init(parent: PDFKitRepresentable) {
            self.parent = parent
        }

        func stopObserving() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }

        func observe(_ pdfView: PDFView) {
            let pageObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name.PDFViewPageChanged,
                object: pdfView,
                queue: .main
            ) { [weak self, weak pdfView] _ in
                Task { @MainActor [weak self, weak pdfView] in
                    guard let self, let pdfView,
                          let doc = pdfView.document,
                          let page = pdfView.currentPage else { return }
                    let pageIndex = doc.index(for: page)
                    self.parent.currentPage = pageIndex + 1
                    self.parent.totalPages = doc.pageCount
                }
            }

            let scaleObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name.PDFViewScaleChanged,
                object: pdfView,
                queue: .main
            ) { [weak self, weak pdfView] _ in
                Task { @MainActor [weak self, weak pdfView] in
                    guard let self, let pdfView else { return }
                    self.parent.scaleFactor = pdfView.scaleFactor
                }
            }

            observers = [pageObserver, scaleObserver]
        }
    }
}
