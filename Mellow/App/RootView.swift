import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(\.modelContext) private var modelContext

    var appState: AppState
    var authManager: AuthManager
    var syncEngine: SyncEngine
    var appUpdater: AppUpdater = AppUpdater()

    @Query(sort: \CachedCourse.fullName) private var allCourses: [CachedCourse]
    @Query(sort: \CachedAssignment.dueDate) private var allAssignments: [CachedAssignment]
    @Query(sort: \CachedCalendarEvent.startDate) private var allCalendarEvents: [CachedCalendarEvent]

    private var accountCourses: [CachedCourse] {
        guard let accountID = authManager.activeAccountID else { return [] }
        let scoped = allCourses.filter { $0.accountID == accountID }
        let trimmed = appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return scoped }
        return scoped.filter {
            $0.displayName.localizedStandardContains(trimmed) ||
            $0.shortName.localizedStandardContains(trimmed)
        }
    }

    private var accountAssignments: [CachedAssignment] {
        guard let accountID = authManager.activeAccountID else { return [] }
        return allAssignments.filter { $0.accountID == accountID }
    }

    private var accountCalendarEvents: [CachedCalendarEvent] {
        guard let accountID = authManager.activeAccountID else { return [] }
        return allCalendarEvents.filter { $0.accountID == accountID }
    }

    var body: some View {
        @Bindable var bindableAppState = appState

        Group {
            if authManager.isSignedIn {
                mainSplitView
            } else {
                unauthenticatedLanding
            }
        }
        .sheet(isPresented: $bindableAppState.isOnboardingSheetPresented) {
            OnboardingView(
                authManager: authManager,
                canDismiss: true,
                initialAccount: appState.onboardingInitialAccount
            )
        }
        .sheet(item: $bindableAppState.reconnectPortalTarget) { target in
            PortalWebLoginSheet(
                initialURL: target.url,
                authManager: authManager,
                reconnectAccount: target.account
            )
        }
        .sheet(isPresented: $bindableAppState.isUpdateSheetPresented) {
            UpdateSheetView(updater: appUpdater)
        }
        .task {
            await appUpdater.checkOnLaunchIfNeeded()
        }
        .task(id: "\(authManager.activeAccountID ?? "")::\(authManager.sessionVersion)") {
            if let account = authManager.activeAccount {
                await syncEngine.refreshAll(for: account, modelContext: modelContext) { syncedAt in
                    authManager.markAccountSynced(accountID: account.id, date: syncedAt)
                }
            }
        }
        .onChange(of: authManager.activeAccountID) { _, _ in
            if case .course(let courseID) = appState.selectedDestination,
               !accountCourses.contains(where: { $0.courseID == courseID }) {
                appState.selectedDestination = .dashboard
            }
        }
    }

    private var unauthenticatedLanding: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            OnboardingView(authManager: authManager, canDismiss: false)
        }
        .frame(minWidth: 720, minHeight: 520)
    }

    private var mainSplitView: some View {
        @Bindable var bindableAppState = appState

        return NavigationSplitView {
            sidebar
        } detail: {
            detailContent
        }
        .searchable(
            text: $bindableAppState.searchText,
            isPresented: $bindableAppState.isSearchPresented,
            placement: .toolbar,
            prompt: "Search courses"
        )
        .toolbar {
            ToolbarItem(placement: .status) {
                GlassStatusPill(status: syncEngine.status, showsGlassChrome: false)
            }

            if syncEngine.needsReauthentication {
                ToolbarItem(placement: .status) {
                    Button("Reconnect") {
                        reconnectActiveAccount()
                    }
                    .tint(.accentColor)
                }
            }

            if let readyVersion = appUpdater.readyToInstallVersion {
                ToolbarItem(placement: .status) {
                    Button {
                        appState.presentUpdates()
                    } label: {
                        Label("Restart to Update (\(readyVersion))", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                    }
                    .tint(.accentColor)
                    .help(AppUpdater.restartTitle(forVersion: readyVersion))
                }
            } else if case .available(let release) = appUpdater.state {
                ToolbarItem(placement: .status) {
                    Button {
                        appState.presentUpdates()
                    } label: {
                        Label("Update \(release.displayVersion)", systemImage: "arrow.down.circle.fill")
                    }
                    .tint(.accentColor)
                    .help("Mellow \(release.displayVersion) is available")
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task {
                        if let account = authManager.activeAccount {
                            await syncEngine.refreshAll(for: account, modelContext: modelContext) { syncedAt in
                                authManager.markAccountSynced(accountID: account.id, date: syncedAt)
                            }
                        }
                    }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Refresh Courses & Deadlines (⌘R)")

                accountSwitcherMenu
            }
        }
        .frame(minWidth: 940, minHeight: 620)
    }

    private var sidebar: some View {
        @Bindable var bindableAppState = appState

        return List(selection: $bindableAppState.selectedDestination) {
            Section("Overview") {
                Label("Dashboard", systemImage: "rectangle.grid.2x2")
                    .tag(SidebarDestination.dashboard)

                Label("Course Categories", systemImage: "folder")
                    .tag(SidebarDestination.categories)

                Label("Calendar & Deadlines", systemImage: "calendar")
                    .tag(SidebarDestination.calendar)

                Label("Grades", systemImage: "chart.bar.doc.horizontal")
                    .tag(SidebarDestination.grades)
            }

            Section("Courses") {
                if accountCourses.isEmpty {
                    Text("No cached courses")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(accountCourses) { course in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(course.shortName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(course.displayName)
                                .lineLimit(1)
                        }
                        .tag(SidebarDestination.course(course.courseID))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch appState.selectedDestination {
        case .dashboard, .none:
            DashboardView(
                account: authManager.activeAccount,
                searchText: appState.searchText,
                syncStatus: syncEngine.status,
                onRefresh: {
                    Task {
                        if let account = authManager.activeAccount {
                            await syncEngine.refreshAll(for: account, modelContext: modelContext) { syncedAt in
                                authManager.markAccountSynced(accountID: account.id, date: syncedAt)
                            }
                        }
                    }
                },
                onReconnect: {
                    reconnectActiveAccount()
                }
            ) { courseID in
                appState.selectedDestination = .course(courseID)
            }

        case .categories:
            CourseCategoriesView(
                account: authManager.activeAccount,
                enrolledCourseIDs: Set(allCourses.filter { $0.accountID == authManager.activeAccountID }.map(\.courseID)),
                searchText: appState.searchText,
                syncEngine: syncEngine,
                onReconnect: {
                    reconnectActiveAccount()
                }
            ) { courseID in
                appState.selectedDestination = .course(courseID)
            }

        case .calendar:
            CalendarDeadlinesView(
                assignments: accountAssignments,
                calendarEvents: accountCalendarEvents,
                searchText: appState.searchText
            ) { courseID in
                appState.selectedDestination = .course(courseID)
            }

        case .grades:
            GradesView(
                account: authManager.activeAccount,
                searchText: appState.searchText
            )

        case .course(let courseID):
            if let course = accountCourses.first(where: { $0.courseID == courseID }) {
                CourseDetailView(
                    course: course,
                    account: authManager.activeAccount,
                    searchText: appState.searchText,
                    activeDownloads: syncEngine.activeDownloads,
                    syncEngine: syncEngine
                )
            } else {
                ContentUnavailableView(
                    "Course Unavailable",
                    systemImage: "book.closed",
                    description: Text("Select another course from the sidebar or refresh your Moodle account.")
                )
            }
        }
    }

    private var accountSwitcherMenu: some View {
        Menu {
            if !authManager.accounts.isEmpty {
                Section("Saved Accounts & Sites") {
                    ForEach(authManager.accounts) { account in
                        Button {
                            authManager.switchAccount(to: account.id)
                        } label: {
                            HStack {
                                Text("\(account.fullName) — \(account.siteHost)")
                                if account.id == authManager.activeAccountID {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            Divider()

            Button {
                appState.presentAddAccount()
            } label: {
                Label("Add Account or Site…", systemImage: "plus.circle")
            }

            if let active = authManager.activeAccount {
                Button(role: .destructive) {
                    authManager.signOut(accountID: active.id)
                } label: {
                    Label("Sign Out of \(active.siteHost)", systemImage: "rectangle.portrait.and.arrow.right")
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle")
                if let active = authManager.activeAccount {
                    Text(active.siteHost)
                        .lineLimit(1)
                } else {
                    Text("Account")
                }
            }
        }
        .help("Switch Moodle account or website")
    }

    private func reconnectActiveAccount() {
        if let active = authManager.activeAccount {
            appState.presentReconnect(
                for: active,
                fallbackPortalURLString: authManager.lastPortalURLString
            )
        } else {
            appState.presentAddAccount()
        }
    }
}

private struct CalendarDeadlinesView: View {
    let assignments: [CachedAssignment]
    let calendarEvents: [CachedCalendarEvent]
    let searchText: String
    var onSelectCourse: (Int) -> Void

    private var filteredAssignments: [CachedAssignment] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return assignments }
        return assignments.filter {
            $0.name.localizedStandardContains(trimmed) ||
            $0.courseName.localizedStandardContains(trimmed)
        }
    }

    private var filteredEvents: [CachedCalendarEvent] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return calendarEvents }
        return calendarEvents.filter {
            $0.name.localizedStandardContains(trimmed) ||
            $0.eventDescription.localizedStandardContains(trimmed)
        }
    }

    var body: some View {
        Group {
            if filteredAssignments.isEmpty && filteredEvents.isEmpty {
                ContentUnavailableView(
                    "No Upcoming Deadlines",
                    systemImage: "calendar.badge.checkmark",
                    description: Text("Calendar events and assignment due dates will appear here once synced.")
                )
            } else {
                List {
                    if !filteredEvents.isEmpty {
                        Section("Upcoming Calendar Events") {
                            ForEach(filteredEvents) { event in
                                Button {
                                    if let courseID = event.courseID, courseID > 0 {
                                        onSelectCourse(courseID)
                                    }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(event.name)
                                                .font(.headline)
                                            if !event.eventDescription.isEmpty {
                                                Text(event.eventDescription)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer()
                                        Text(event.startDate.formatted(date: .abbreviated, time: .shortened))
                                            .font(.callout.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !filteredAssignments.isEmpty {
                        Section("Assignment Deadlines") {
                            ForEach(filteredAssignments) { assignment in
                                Button {
                                    onSelectCourse(assignment.courseID)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(assignment.name)
                                                .font(.headline)
                                            Text(assignment.courseName)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if let dueDate = assignment.dueDate {
                                            Text(dueDate.formatted(date: .abbreviated, time: .shortened))
                                                .font(.callout.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .background(.background)
        .navigationTitle("Calendar & Deadlines")
    }
}

#if DEBUG
#Preview("Signed In") {
    RootView(
        appState: AppState(),
        authManager: AuthManager.previewAuthenticated(accounts: [
            PreviewFixtures.primaryAccount,
            PreviewFixtures.secondaryAccount
        ]),
        syncEngine: SyncEngine()
    )
    .modelContainer(PreviewFixtures.populatedContainer())
}

#Preview("Onboarding") {
    RootView(
        appState: AppState(),
        authManager: AuthManager.previewAuthenticated(accounts: []),
        syncEngine: SyncEngine()
    )
    .modelContainer(PreviewFixtures.populatedContainer())
}
#endif
