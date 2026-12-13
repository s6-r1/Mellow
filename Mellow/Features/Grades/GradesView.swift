import SwiftData
import SwiftUI

struct GradesView: View {
    let account: MoodleAccount?
    let searchText: String

    @Query(sort: \CachedGradeItem.courseName) private var gradeItems: [CachedGradeItem]
    @State private var selectedCourseFilter: Int?

    private var accountGrades: [CachedGradeItem] {
        guard let accountID = account?.id else { return [] }
        return gradeItems
            .filter { $0.accountID == accountID }
            .filter { item in
                if let selectedCourseFilter, item.courseID != selectedCourseFilter {
                    return false
                }
                let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return true }
                return item.itemName.localizedStandardContains(trimmed) ||
                    item.courseName.localizedStandardContains(trimmed)
            }
    }

    private var courseSummaries: [(courseID: Int, courseName: String, count: Int)] {
        guard let accountID = account?.id else { return [] }
        let scoped = gradeItems.filter { $0.accountID == accountID }
        var grouped: [Int: (String, Int)] = [:]
        for item in scoped {
            let existing = grouped[item.courseID]
            grouped[item.courseID] = (item.courseName, (existing?.1 ?? 0) + 1)
        }
        return grouped
            .map { (courseID: $0.key, courseName: $0.value.0, count: $0.value.1) }
            .sorted { $0.courseName < $1.courseName }
    }

    var body: some View {
        VStack(spacing: 0) {
            if accountGrades.isEmpty && courseSummaries.isEmpty {
                ContentUnavailableView(
                    "No Grades Cached",
                    systemImage: "chart.bar.doc.horizontal",
                    description: Text("Sync your Moodle account to view course grade breakdowns and instructor feedback.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        summaryCard(
                            title: "All Courses",
                            subtitle: "\(gradeItems.filter { $0.accountID == account?.id }.count) items",
                            isSelected: selectedCourseFilter == nil
                        ) {
                            selectedCourseFilter = nil
                        }

                        ForEach(courseSummaries, id: \.courseID) { summary in
                            summaryCard(
                                title: summary.courseName,
                                subtitle: "\(summary.count) graded items",
                                isSelected: selectedCourseFilter == summary.courseID
                            ) {
                                selectedCourseFilter = summary.courseID
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                }

                Divider()

                Table(accountGrades) {
                    TableColumn("Assessment") { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.itemName)
                                .font(.body.weight(.medium))
                            Text(item.courseName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 200, ideal: 260)

                    TableColumn("Grade") { item in
                        Text(item.gradeFormatted)
                            .font(.body.monospacedDigit().weight(.semibold))
                    }
                    .width(min: 80, ideal: 100)

                    TableColumn("Percentage") { item in
                        Text(item.percentageFormatted)
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 85, ideal: 100)

                    TableColumn("Weight") { item in
                        Text(item.weightFormatted)
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 75, ideal: 90)

                    TableColumn("Feedback") { item in
                        Text(item.feedback.isEmpty ? "—" : item.feedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
        }
        .background(.background)
        .navigationTitle("Grades")
    }

    private func summaryCard(
        title: String,
        subtitle: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minWidth: 160, alignment: .leading)
            .background(
                isSelected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            }
        }
        .buttonStyle(.plain)
    }
}

#if DEBUG
#Preview {
    GradesView(account: PreviewFixtures.primaryAccount, searchText: "")
        .modelContainer(PreviewFixtures.populatedContainer())
        .frame(width: 820, height: 560)
}
#endif
