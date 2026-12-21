import SwiftUI

struct CourseCategoriesView: View {
    let account: MoodleAccount?
    let enrolledCourseIDs: Set<Int>
    let searchText: String
    var syncEngine: SyncEngine
    var onReconnect: (() -> Void)? = nil
    var onSelectCourse: (Int) -> Void

    @State private var categories: [MoodleCourseCategoryDTO] = []
    @State private var expandedIDs: Set<Int> = []
    @State private var loadingCategoryIDs: Set<Int> = []
    @State private var loadedDetailByCategoryID: [Int: MoodleCategoryDetailDTO] = [:]
    @State private var categoryErrors: [Int: String] = [:]
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var needsReconnect = false
    @State private var hasLoadedForAccountID: String?
    @State private var webActivityRequest: WebActivityRequest?

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredCategories: [MoodleCourseCategoryDTO] {
        guard !trimmedSearch.isEmpty else { return categories }
        return categories.compactMap { filterCategory($0, query: trimmedSearch) }
    }

    private var allVisibleCategoryIDs: Set<Int> {
        var ids: Set<Int> = []
        func collect(_ list: [MoodleCourseCategoryDTO]) {
            for item in list {
                ids.insert(item.id)
                let children = resolvedSubcategories(for: item)
                if !children.isEmpty {
                    collect(children)
                }
            }
        }
        collect(filteredCategories)
        return ids
    }

    private var isAllExpanded: Bool {
        let visible = allVisibleCategoryIDs
        return !visible.isEmpty && visible.isSubset(of: expandedIDs)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                headerSection

                if account == nil {
                    ContentUnavailableView(
                        "No Account Connected",
                        systemImage: "folder",
                        description: Text("Connect a Moodle account to browse course categories.")
                    )
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else if isLoading && categories.isEmpty {
                    loadingState
                } else if let errorMessage, categories.isEmpty {
                    errorState(message: errorMessage)
                } else if filteredCategories.isEmpty {
                    emptyState
                } else {
                    expandAllBar
                    categoryGrid
                }
            }
            .padding(28)
        }
        .background(.background)
        .navigationTitle("Course Categories")
        .sheet(item: $webActivityRequest) { request in
            WebActivitySheet(request: request)
        }
        .task(id: account?.id) {
            guard account?.id != hasLoadedForAccountID else { return }
            await loadCategories()
        }
    }

    private var headerSection: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Course categories")
                    .font(.largeTitle.weight(.bold))
                if let account {
                    Text("\(account.siteName) • \(account.siteHost)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Browse faculties, departments, and available Moodle courses.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if let account {
                HStack(spacing: 8) {
                    Button {
                        Task { await loadCategories(force: true) }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                    .help("Reload course categories")

                    Button {
                        let homeURL = account.siteURL.appending(path: "index.php")
                            .appending(queryItems: [URLQueryItem(name: "redirect", value: "0")])
                        openInWebSheet(title: "\(account.siteName) — Home", url: homeURL)
                    } label: {
                        Label("Open in Browser", systemImage: "safari")
                    }
                    .help("Open Moodle site home page in-app")
                }
            }
        }
    }

    private var expandAllBar: some View {
        HStack {
            if let errorMessage, !categories.isEmpty {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                toggleExpandAll()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isAllExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                    Text(isAllExpanded ? "Collapse all" : "Expand all")
                        .font(.callout.weight(.medium))
                }
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var categoryGrid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 320, maximum: .infinity), spacing: 14, alignment: .top)],
            spacing: 14
        ) {
            ForEach(filteredCategories) { category in
                categoryCard(category, depth: 0)
            }
        }
    }

    private func categoryCard(_ category: MoodleCourseCategoryDTO, depth: Int) -> some View {
        let isExpanded = expandedIDs.contains(category.id) || !trimmedSearch.isEmpty
        let subcategories = resolvedSubcategories(for: category)
        let courses = resolvedCourses(for: category)
        let isLoadingDetail = loadingCategoryIDs.contains(category.id)
        let detailError = categoryErrors[category.id]
        let hasLoadedDetail = loadedDetailByCategoryID[category.id] != nil

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                toggleCategory(category)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 14)

                    Text(category.name)
                        .font(depth == 0 ? .body.weight(.semibold) : .callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if category.coursecount > 0 {
                        Text("(\(category.coursecount))")
                            .font(.callout.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    if isLoadingDetail {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, depth == 0 ? 12 : 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    if let detailError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Text(detailError)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Retry") {
                                Task { await loadCategoryDetail(categoryID: category.id, force: true) }
                            }
                            .font(.caption)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }

                    if !subcategories.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(subcategories) { child in
                                AnyView(categoryCard(child, depth: depth + 1))
                            }
                        }
                    }

                    if !courses.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(courses) { course in
                                courseRow(course)
                            }
                        }
                    }

                    if subcategories.isEmpty && courses.isEmpty && !isLoadingDetail && detailError == nil && hasLoadedDetail {
                        HStack(spacing: 8) {
                            Text("No public courses or subcategories listed here.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let urlString = category.urlString, let url = URL(string: urlString) {
                                Button("View in Moodle") {
                                    openInWebSheet(title: category.name, url: url)
                                }
                                .font(.caption)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                    }
                }
                .padding(.leading, depth == 0 ? 18 : 14)
                .padding(.trailing, 10)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            depth == 0
                ? Color.secondary.opacity(isExpanded ? 0.11 : 0.08)
                : Color.secondary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: depth == 0 ? 12 : 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: depth == 0 ? 12 : 9, style: .continuous)
                .strokeBorder(
                    isExpanded ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.06),
                    lineWidth: 1
                )
        }
    }

    private func courseRow(_ course: MoodleCategoryCourseDTO) -> some View {
        let isEnrolled = enrolledCourseIDs.contains(course.id)

        return Button {
            if isEnrolled {
                onSelectCourse(course.id)
            } else if let urlString = course.urlString, let url = URL(string: urlString) {
                openInWebSheet(title: course.fullName, url: url)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isEnrolled ? "book.fill" : "book.closed")
                    .font(.caption)
                    .foregroundStyle(isEnrolled ? Color.accentColor : Color.secondary)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 2) {
                    Text(course.fullName)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if !course.shortName.isEmpty && course.shortName != course.fullName {
                        Text(course.shortName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if isEnrolled {
                    Text("Enrolled")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                } else {
                    Image(systemName: "arrow.up.right.square")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var loadingState: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.regular)
            Text("Loading course categories…")
                .font(.headline)
            Text("Fetching faculties and categories from \(account?.siteHost ?? "Moodle").")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 280)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func errorState(message: String) -> some View {
        ContentUnavailableView {
            Label("Could Not Load Categories", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            HStack(spacing: 10) {
                Button("Retry") {
                    Task { await loadCategories(force: true) }
                }
                .buttonStyle(.glassProminent)

                if needsReconnect, let onReconnect {
                    Button("Reconnect Account", action: onReconnect)
                        .buttonStyle(.glass)
                }

                if let account {
                    Button("Open in Browser") {
                        let homeURL = account.siteURL.appending(path: "index.php")
                            .appending(queryItems: [URLQueryItem(name: "redirect", value: "0")])
                        openInWebSheet(title: "\(account.siteName) — Home", url: homeURL)
                    }
                    .buttonStyle(.glass)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 280)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(
                trimmedSearch.isEmpty ? "No Course Categories Found" : "No Matching Categories",
                systemImage: "folder"
            )
        } description: {
            Text(
                trimmedSearch.isEmpty
                    ? "Your Moodle site did not list any categories on its home page."
                    : "No categories or courses match \"\(trimmedSearch)\"."
            )
        } actions: {
            if trimmedSearch.isEmpty, let account {
                Button("Open Site Home") {
                    let homeURL = account.siteURL.appending(path: "index.php")
                        .appending(queryItems: [URLQueryItem(name: "redirect", value: "0")])
                    openInWebSheet(title: "\(account.siteName) — Home", url: homeURL)
                }
                .buttonStyle(.glass)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 260)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func resolvedSubcategories(for category: MoodleCourseCategoryDTO) -> [MoodleCourseCategoryDTO] {
        if let detail = loadedDetailByCategoryID[category.id], !detail.subcategories.isEmpty {
            return detail.subcategories
        }
        return category.subcategories
    }

    private func resolvedCourses(for category: MoodleCourseCategoryDTO) -> [MoodleCategoryCourseDTO] {
        if let detail = loadedDetailByCategoryID[category.id], !detail.courses.isEmpty {
            return detail.courses
        }
        return category.courses
    }

    private func filterCategory(_ category: MoodleCourseCategoryDTO, query: String) -> MoodleCourseCategoryDTO? {
        let nameMatches = category.name.localizedStandardContains(query)
        let children = resolvedSubcategories(for: category).compactMap { filterCategory($0, query: query) }
        let courses = resolvedCourses(for: category).filter {
            $0.fullName.localizedStandardContains(query) || $0.shortName.localizedStandardContains(query)
        }

        if nameMatches || !children.isEmpty || !courses.isEmpty {
            var copy = category
            copy.subcategories = nameMatches ? resolvedSubcategories(for: category) : children
            copy.courses = nameMatches ? resolvedCourses(for: category) : courses
            return copy
        }
        return nil
    }

    private func toggleCategory(_ category: MoodleCourseCategoryDTO) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if expandedIDs.contains(category.id) {
                expandedIDs.remove(category.id)
                return
            }
            expandedIDs.insert(category.id)
        }

        let hasLocalChildren = !category.subcategories.isEmpty || !category.courses.isEmpty
        if loadedDetailByCategoryID[category.id] == nil && (!hasLocalChildren || category.coursecount > 0) {
            Task { await loadCategoryDetail(categoryID: category.id) }
        }
    }

    private func toggleExpandAll() {
        let visible = allVisibleCategoryIDs
        withAnimation(.easeInOut(duration: 0.2)) {
            if isAllExpanded {
                expandedIDs.removeAll()
                return
            }
            expandedIDs.formUnion(visible)
        }

        for category in filteredCategories {
            if loadedDetailByCategoryID[category.id] == nil &&
                (category.subcategories.isEmpty || category.coursecount > 0) {
                Task { await loadCategoryDetail(categoryID: category.id) }
            }
        }
    }

    private func loadCategories(force: Bool = false) async {
        guard let account else {
            categories = []
            hasLoadedForAccountID = nil
            return
        }

        if !force, hasLoadedForAccountID == account.id, !categories.isEmpty {
            return
        }

        isLoading = true
        errorMessage = nil
        needsReconnect = false
        if force || hasLoadedForAccountID != account.id {
            loadedDetailByCategoryID = [:]
            categoryErrors = [:]
            expandedIDs = []
        }

        do {
            let fetched = try await syncEngine.fetchCourseCategories(for: account)
            categories = fetched
            hasLoadedForAccountID = account.id
        } catch let error as MoodleAPIError where error == .unauthorized {
            needsReconnect = true
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadCategoryDetail(categoryID: Int, force: Bool = false) async {
        guard let account else { return }
        if !force && (loadedDetailByCategoryID[categoryID] != nil || loadingCategoryIDs.contains(categoryID)) {
            return
        }

        loadingCategoryIDs.insert(categoryID)
        categoryErrors.removeValue(forKey: categoryID)
        defer { loadingCategoryIDs.remove(categoryID) }

        do {
            let detail = try await syncEngine.fetchCategoryDetail(categoryID: categoryID, for: account)
            loadedDetailByCategoryID[categoryID] = detail
        } catch {
            categoryErrors[categoryID] = error.localizedDescription
        }
    }

    private func openInWebSheet(title: String, url: URL) {
        guard let account else { return }
        let requestID = UUID()
        webActivityRequest = WebActivityRequest(
            id: requestID,
            title: title,
            targetURL: url,
            isPreparing: true,
            statusMessage: "Opening \(title)…"
        )

        Task {
            do {
                let prepared = try await syncEngine.prepareWebActivitySession(for: url, account: account)
                guard webActivityRequest?.id == requestID else { return }
                webActivityRequest = WebActivityRequest(
                    id: requestID,
                    title: title,
                    targetURL: prepared.url,
                    cookies: prepared.cookies,
                    savedLogin: prepared.savedLogin,
                    moodleHost: prepared.moodleHost,
                    isPreparing: false,
                    onCookiesUpdated: { refreshed in
                        Task {
                            await syncEngine.updateStoredWebCookies(refreshed, for: account)
                        }
                    }
                )
            } catch {
                guard webActivityRequest?.id == requestID else { return }
                webActivityRequest = WebActivityRequest(
                    id: requestID,
                    title: title,
                    targetURL: url,
                    isPreparing: false
                )
            }
        }
    }
}

#if DEBUG
#Preview {
    CourseCategoriesView(
        account: PreviewFixtures.primaryAccount,
        enrolledCourseIDs: [101],
        searchText: "",
        syncEngine: SyncEngine(),
        onSelectCourse: { _ in }
    )
    .frame(width: 820, height: 600)
}
#endif
