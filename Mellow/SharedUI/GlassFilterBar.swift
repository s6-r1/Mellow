import SwiftUI

struct GlassFilterOption<ID: Hashable & Sendable>: Identifiable, Sendable {
    let id: ID
    let title: String
    let systemImage: String
    let count: Int?

    init(id: ID, title: String, systemImage: String, count: Int? = nil) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.count = count
    }
}

struct GlassFilterBar<ID: Hashable & Sendable>: View {
    let options: [GlassFilterOption<ID>]
    @Binding var selection: ID
    @Namespace private var glassNamespace

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(options) { option in
                    let isSelected = option.id == selection
                    Button {
                        withAnimation(.snappy(duration: 0.25)) {
                            selection = option.id
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: option.systemImage)
                                .font(.caption.weight(.semibold))
                            Text(option.title)
                                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                            if let count = option.count {
                                Text("\(count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .glassEffect(
                        isSelected
                            ? .regular.tint(.accentColor.opacity(0.28)).interactive()
                            : .regular.interactive(),
                        in: .capsule
                    )
                    .glassEffectID(option.id, in: glassNamespace)
                }
            }
        }
    }
}

struct GlassFilterDropdown<ID: Hashable & Sendable>: View {
    let options: [GlassFilterOption<ID>]
    @Binding var selection: ID

    private var selectedOption: GlassFilterOption<ID>? {
        options.first(where: { $0.id == selection }) ?? options.first
    }

    var body: some View {
        Menu {
            Picker("Filter", selection: $selection) {
                ForEach(options) { option in
                    Label {
                        if let count = option.count {
                            Text("\(option.title) (\(count))")
                        } else {
                            Text(option.title)
                        }
                    } icon: {
                        Image(systemName: option.systemImage)
                    }
                    .tag(option.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            if let current = selectedOption {
                HStack(spacing: 6) {
                    Image(systemName: current.systemImage)
                        .font(.caption.weight(.semibold))
                    Text(current.title)
                        .font(.subheadline.weight(.medium))
                    if let count = current.count {
                        Text("\(count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
            }
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .menuIndicator(.hidden)
    }
}

#if DEBUG
private enum PreviewFilter: String, CaseIterable, Sendable {
    case all, resources, assignments, quizzes
}

#Preview {
    @Previewable @State var selection: PreviewFilter = .all
    GlassFilterBar(
        options: [
            GlassFilterOption(id: .all, title: "All", systemImage: "square.grid.2x2", count: 14),
            GlassFilterOption(id: .resources, title: "Resources", systemImage: "doc.richtext", count: 8),
            GlassFilterOption(id: .assignments, title: "Assignments", systemImage: "tray.and.arrow.up", count: 4),
            GlassFilterOption(id: .quizzes, title: "Quizzes", systemImage: "checklist", count: 2)
        ],
        selection: $selection
    )
    .padding()
}
#endif
