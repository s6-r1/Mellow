import AppKit
import SwiftUI

struct UpdateSheetView: View {
    @Environment(\.dismiss) private var dismiss

    var updater: AppUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header

            Divider()

            statusContent

            Divider()

            footerActions
        }
        .padding(24)
        .frame(width: 500)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 52, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text("Mellow Updates")
                    .font(.title3.weight(.semibold))
                Text("Current version: \(updater.currentVersionString) (\(updater.currentBuildString))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Close") {
                dismiss()
            }
            .buttonStyle(.glass)
        }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch updater.state {
        case .idle, .checking:
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Checking GitHub Releases…")
                        .font(.headline)
                    Text("Looking for newer releases of \(AppUpdater.owner)/\(AppUpdater.repo).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)

        case .upToDate(let checkedAt, let currentVersion):
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(.green)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Mellow \(currentVersion) is up to date")
                        .font(.headline)
                    Text("Last checked \(checkedAt.formatted(date: .abbreviated, time: .shortened)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)

        case .available(let release):
            releaseDetails(release) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text("Mellow \(release.displayVersion) is available")
                        .font(.headline)
                }
            }

        case .downloading(let release, let progress, let written, let total):
            VStack(alignment: .leading, spacing: 12) {
                Text("Downloading Mellow \(release.displayVersion)…")
                    .font(.headline)

                ProgressView(value: progress)
                    .progressViewStyle(.linear)

                HStack {
                    Text(ByteCountFormatter.string(fromByteCount: written, countStyle: .file))
                    if total > 0 {
                        Text("of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                    }
                    Spacer()
                    if total > 0 {
                        Text("\(Int((progress * 100).rounded()))%")
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)

        case .readyToInstall(let release, _):
            releaseDetails(release) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.accentColor)
                    Text("Mellow \(release.displayVersion) is ready to install")
                        .font(.headline)
                }
            }

        case .installing(let release):
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Installing Mellow \(release.displayVersion)…")
                        .font(.headline)
                    Text("Verifying signature, replacing the app bundle, and relaunching.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Label("Update Check Failed", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 6)
        }
    }

    private func releaseDetails<Title: View>(
        _ release: UpdateReleaseInfo,
        @ViewBuilder titleContent: () -> Title
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                titleContent()
                Spacer()
                if let size = release.assetSizeBytes, size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let publishedAt = release.publishedAt {
                Text("Released \(publishedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !release.releaseNotes.isEmpty {
                ScrollView {
                    Text(markdownAttributed(release.releaseNotes))
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(12)
                }
                .frame(maxHeight: 160)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var footerActions: some View {
        HStack {
            Button("Release Page") {
                let target = updater.availableRelease?.htmlURL ?? AppUpdater.releasesPageURL
                NSWorkspace.shared.open(target)
            }
            .buttonStyle(.glass)

            Spacer()

            switch updater.state {
            case .checking, .installing:
                EmptyView()

            case .idle, .upToDate, .failed:
                Button("Check Again") {
                    Task {
                        await updater.checkForUpdates(userInitiated: true)
                    }
                }
                .buttonStyle(.glassProminent)

            case .available(let release):
                Button("Download Update") {
                    Task {
                        await updater.downloadUpdate(release)
                    }
                }
                .buttonStyle(.glassProminent)

            case .downloading:
                Button("Cancel") {
                    updater.cancelDownload()
                }
                .buttonStyle(.glass)

            case .readyToInstall(let release, _):
                Button(AppUpdater.restartTitle(forVersion: release.displayVersion)) {
                    Task {
                        await updater.installReadyUpdate()
                    }
                }
                .buttonStyle(.glassProminent)
            }
        }
    }

    private func markdownAttributed(_ raw: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: raw, options: options)) ?? AttributedString(raw)
    }
}

#if DEBUG
#Preview {
    UpdateSheetView(updater: AppUpdater())
}
#endif
