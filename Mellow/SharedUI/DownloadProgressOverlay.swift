import SwiftUI

struct DownloadProgressOverlay: View {
    let downloads: [DownloadTaskItem]

    var body: some View {
        if !downloads.isEmpty {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    ProgressView(value: averageProgress)
                        .progressViewStyle(.circular)
                        .controlSize(.small)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(primaryTitle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Text("\(Int((averageProgress * 100).rounded()))%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .glassEffect(.regular.tint(.accentColor.opacity(0.18)), in: .capsule)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var averageProgress: Double {
        guard !downloads.isEmpty else { return 0 }
        let total = downloads.reduce(0.0) { $0 + $1.progress }
        return min(max(total / Double(downloads.count), 0), 1)
    }

    private var primaryTitle: String {
        if downloads.count == 1, let first = downloads.first {
            return first.title
        }
        return "Downloading \(downloads.count) files"
    }

    private var subtitle: String {
        if downloads.count == 1 {
            return "Saving for offline viewing…"
        }
        return "Caching course resources…"
    }
}

#if DEBUG
#Preview {
    DownloadProgressOverlay(downloads: [
        DownloadTaskItem(id: "1", title: "Week 04 — Concurrency Lecture.pdf", progress: 0.64, totalBytes: 2_400_000)
    ])
    .padding()
}
#endif
