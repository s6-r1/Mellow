import SwiftData
import SwiftUI

struct DashboardView: View {
    let account: MoodleAccount?
    let searchText: String
    var syncStatus: SyncStatus = .idle
    var onRefresh: (() -> Void)? = nil
    var onReconnect: (() -> Void)? = nil
    var onSelectCourse: (Int) -> Void

    @Query(sort: \CachedCourse.fullName) private var courses: [CachedCourse]
    @Query(sort: \CachedAssignment.dueDate) private var assignments: [CachedAssignment]

    private var accountCourses: [CachedCourse] {
        guard let accountID = account?.id else { return [] }
        let scoped = courses.filter { $0.accountID == accountID }
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return scoped
        }
        return scoped.filter {
            $0.displayName.localizedStandardContains(searchText) ||
            $0.shortName.localizedStandardContains(searchText) ||
            $0.categoryName.localizedStandardContains(searchText)
        }
    }

    private var upcomingAssignments: [CachedAssignment] {
        guard let accountID = account?.id else { return [] }
        let scoped = assignments.filter { $0.accountID == accountID }
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return scoped
        }
        return scoped.filter {
            $0.name.localizedStandardContains(searchText) ||
            $0.courseName.localizedStandardContains(searchText)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                headerBanner

                if accountCourses.isEmpty && upcomingAssignments.isEmpty {
                    emptyStateCard
                } else {
                    upcomingDeadlinesSection
                    quickAccessCoursesSection
                }
            }
            .padding(28)
        }
        .background(.background)
        .navigationTitle("Dashboard")
    }

    private var headerBanner: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(account.map { "Welcome back, \($0.fullName)" } ?? "Welcome to Mellow")
                    .font(.largeTitle.weight(.bold))
                if let account {
                    Text("\(account.siteName) • \(account.siteHost)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Connect a Moodle account to load courses, deadlines, and grades.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var emptyStateCard: some View {
        switch syncStatus {
        case .syncing(let detail):
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.regular)
                Text(detail)
                    .font(.headline)
                Text("Fetching your enrolled courses, course modules, and upcoming deadlines…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 280)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .failed(let message):
            ContentUnavailableView {
                Label("Could Not Sync Courses", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                HStack(spacing: 10) {
                    if let onRefresh {
                        Button("Retry Sync", action: onRefresh)
                            .buttonStyle(.glassProminent)
                    }
                    if let onReconnect {
                        Button("Reconnect Account", action: onReconnect)
                            .buttonStyle(.glass)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 280)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

        case .idle, .synced:
            ContentUnavailableView {
                Label("No Synced Courses Yet", systemImage: "books.vertical")
            } description: {
                Text(account == nil
                     ? "Sign in with a Moodle QR screenshot, credentials, or SSO to get started."
                     : "Press ⌘R or click Refresh to sync courses and upcoming deadlines from \(account?.siteHost ?? "Moodle").")
            } actions: {
                if account != nil, let onRefresh {
                    Button("Refresh Courses", action: onRefresh)
                        .buttonStyle(.glassProminent)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 280)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var upcomingDeadlinesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Upcoming Deadlines", systemImage: "calendar.badge.clock")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(upcomingAssignments.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if upcomingAssignments.isEmpty {
                Text("No upcoming assignment deadlines cached for this account.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                VStack(spacing: 10) {
                    ForEach(upcomingAssignments) { assignment in
                        Button {
                            onSelectCourse(assignment.courseID)
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: assignment.submissionStatus == "submitted" ? "checkmark.circle.fill" : "doc.text.fill")
                                    .font(.title3)
                                    .foregroundStyle(assignment.submissionStatus == "submitted" ? Color.green : Color.accentColor)
                                    .frame(width: 34, height: 34)
                                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(assignment.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(assignment.courseName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                VStack(alignment: .trailing, spacing: 3) {
                                    if let dueDate = assignment.dueDate {
                                        Text(dueDate, style: .relative)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.orange)
                                        Text(dueDate.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("No due date")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding(14)
                            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var quickAccessCoursesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Enrolled Courses", systemImage: "square.grid.2x2")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("\(accountCourses.count) courses")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 14)], spacing: 14) {
                ForEach(accountCourses) { course in
                    Button {
                        onSelectCourse(course.courseID)
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(course.shortName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tint)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                                Spacer()
                                if let progress = course.progress {
                                    Text("\(Int(progress.rounded()))%")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Text(course.displayName)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)

                            if !course.summary.isEmpty {
                                Text(course.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }

                            if let progress = course.progress {
                                ProgressView(value: min(max(progress / 100.0, 0), 1))
                                    .tint(.accentColor)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, minHeight: 136, alignment: .topLeading)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

#if DEBUG
#Preview {
    DashboardView(
        account: PreviewFixtures.primaryAccount,
        searchText: "",
        onSelectCourse: { _ in }
    )
    .modelContainer(PreviewFixtures.populatedContainer())
    .frame(width: 820, height: 640)
}
#endif
