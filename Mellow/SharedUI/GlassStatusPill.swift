import SwiftUI

struct GlassStatusPill: View {
    let status: SyncStatus
    var showsGlassChrome: Bool = true
    @State private var isShowingErrorPopover = false

    var body: some View {
        Group {
            if showsGlassChrome {
                GlassEffectContainer(spacing: 8) {
                    pillContent
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassEffect(statusGlass, in: .capsule)
                }
            } else {
                pillContent
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
            }
        }
        .help(helpText)
        .popover(isPresented: $isShowingErrorPopover, arrowEdge: .bottom) {
            if case .failed(let message) = status {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Sync Issue", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: 320, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var pillContent: some View {
        if case .failed = status {
            Button {
                isShowingErrorPopover.toggle()
            } label: {
                statusRow
            }
            .buttonStyle(.plain)
        } else {
            statusRow
        }
    }

    private var statusRow: some View {
        HStack(spacing: 6) {
            statusIcon
            Text(statusLabel)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch status {
        case .idle:
            Image(systemName: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .syncing:
            ProgressView()
                .controlSize(.mini)
        case .synced:
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private var statusLabel: String {
        switch status {
        case .idle:
            return "Ready"
        case .syncing(let detail):
            return detail
        case .synced(let date):
            return "Synced \(date.formatted(date: .omitted, time: .shortened))"
        case .failed:
            return "Sync issue"
        }
    }

    private var helpText: String {
        switch status {
        case .idle:
            return "Sync status"
        case .syncing(let detail):
            return detail
        case .synced(let date):
            return "Last synced at \(date.formatted(date: .abbreviated, time: .shortened))"
        case .failed(let message):
            return message
        }
    }

    private var statusGlass: Glass {
        switch status {
        case .failed:
            return .regular.tint(.orange.opacity(0.25))
        case .syncing:
            return .regular.tint(.accentColor.opacity(0.15))
        case .idle, .synced:
            return .regular
        }
    }
}

#if DEBUG
#Preview {
    VStack(spacing: 12) {
        GlassStatusPill(status: .idle)
        GlassStatusPill(status: .syncing(detail: "Syncing moodle.example.edu…"))
        GlassStatusPill(status: .synced(.now))
        GlassStatusPill(status: .failed("Network unavailable"))
    }
    .padding()
}
#endif
