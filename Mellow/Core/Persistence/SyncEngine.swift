import Foundation
import Observation
import SwiftData

enum SyncStatus: Sendable, Equatable {
    case idle
    case syncing(detail: String)
    case synced(Date)
    case failed(String)
}

@MainActor
@Observable
final class SyncEngine {
    private(set) var status: SyncStatus = .idle
    private(set) var activeDownloads: [DownloadTaskItem] = []
    private(set) var needsReauthentication: Bool = false

    private let apiClient: any MoodleAPIClientProtocol
    private let webSessionClient: MoodleWebSessionClient
    private let fileDownloader = MoodleFileDownloader()
    private let keychain: any KeychainStoring

    init(
        apiClient: any MoodleAPIClientProtocol = MoodleAPIClient(),
        webSessionClient: MoodleWebSessionClient = MoodleWebSessionClient(),
        keychain: any KeychainStoring = KeychainStore()
    ) {
        self.apiClient = apiClient
        self.webSessionClient = webSessionClient
        self.keychain = keychain
    }

    func refreshAll(
        for account: MoodleAccount?,
        modelContext: ModelContext,
        onCompleted: ((Date) -> Void)? = nil
    ) async {
        guard let account else {
            status = .idle
            needsReauthentication = false
            return
        }

        needsReauthentication = false
        status = .syncing(detail: "Syncing \(account.siteHost)…")

        do {
            let credentials = try await keychain.loadCredentials(for: account.id)
            let siteURL = credentials.siteURL

            switch credentials.authKind {
            case .webSession:
                let payload = try await webSessionClient.fetchAll(
                    siteURL: siteURL,
                    cookies: credentials.cookies ?? [],
                    sesskey: credentials.sesskey,
                    userID: account.userID
                )
                let updatedCredentials = credentials.withUpdatedWebSession(
                    cookies: payload.refreshedCookies,
                    sesskey: payload.resolvedSesskey
                )
                try? await keychain.saveCredentials(updatedCredentials, for: account.id)
                reconcileCourses(
                    payload.courses,
                    contentsByCourseID: payload.sectionsByCourseID,
                    siteURL: siteURL,
                    for: account.id,
                    in: modelContext
                )
                reconcileAssignments(
                    payload.assignments,
                    for: account.id,
                    in: modelContext
                )
                reconcileGrades(
                    payload.gradesByCourseID,
                    courses: payload.courses,
                    for: account.id,
                    in: modelContext
                )
                reconcileCalendarEvents(
                    payload.calendarEvents,
                    for: account.id,
                    in: modelContext
                )

            case .mobileToken:
                let token = credentials.token

                let courses = try await apiClient.fetchUserCourses(
                    siteURL: siteURL,
                    token: token,
                    userID: account.userID
                )
                let courseIDs = courses.map(\.id)

                let now = Date.now.timeIntervalSince1970
                let windowStart = now - 86_400
                let windowEnd = now + (86_400 * 60)

                async let assignmentsTask: MoodleAssignmentsResponseDTO? = {
                    guard !courseIDs.isEmpty else { return nil }
                    return try? await self.apiClient.fetchAssignments(
                        siteURL: siteURL,
                        token: token,
                        courseIDs: courseIDs
                    )
                }()

                async let calendarTask: MoodleCalendarEventsResponseDTO? = {
                    try? await self.apiClient.fetchCalendarEvents(
                        siteURL: siteURL,
                        token: token,
                        timeStart: windowStart,
                        timeEnd: windowEnd
                    )
                }()

                let contentsByCourseID = await fetchCourseContentsMap(
                    courses: courses,
                    siteURL: siteURL,
                    token: token
                )

                let gradesByCourseID = await fetchGradesMap(
                    courses: courses,
                    siteURL: siteURL,
                    token: token,
                    userID: account.userID
                )

                let assignmentsResponse = await assignmentsTask
                let calendarResponse = await calendarTask

                reconcileCourses(
                    courses,
                    contentsByCourseID: contentsByCourseID,
                    siteURL: siteURL,
                    for: account.id,
                    in: modelContext
                )
                reconcileAssignments(
                    assignmentsResponse,
                    for: account.id,
                    in: modelContext
                )
                reconcileGrades(
                    gradesByCourseID,
                    courses: courses,
                    for: account.id,
                    in: modelContext
                )
                reconcileCalendarEvents(
                    calendarResponse,
                    for: account.id,
                    in: modelContext
                )
            }

            try modelContext.save()

            let completedAt = Date.now
            status = .synced(completedAt)
            onCompleted?(completedAt)
        } catch let error as MoodleAPIError where error == .notImplementedInPhase1 {
            status = .idle
        } catch let error as MoodleAPIError where error == .unauthorized {
            needsReauthentication = true
            status = .failed(error.localizedDescription)
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    private func fetchCourseContentsMap(
        courses: [MoodleCourseDTO],
        siteURL: URL,
        token: String
    ) async -> [Int: [MoodleCourseSectionDTO]] {
        await withTaskGroup(of: (Int, [MoodleCourseSectionDTO]?).self) { group in
            for course in courses {
                group.addTask {
                    let sections = try? await self.apiClient.fetchCourseContents(
                        siteURL: siteURL,
                        token: token,
                        courseID: course.id
                    )
                    return (course.id, sections)
                }
            }

            var result: [Int: [MoodleCourseSectionDTO]] = [:]
            for await (courseID, sections) in group {
                if let sections {
                    result[courseID] = sections
                }
            }
            return result
        }
    }

    private func fetchGradesMap(
        courses: [MoodleCourseDTO],
        siteURL: URL,
        token: String,
        userID: Int
    ) async -> [Int: MoodleGradeReportDTO] {
        await withTaskGroup(of: (Int, MoodleGradeReportDTO?).self) { group in
            for course in courses {
                group.addTask {
                    let report = try? await self.apiClient.fetchGradeItems(
                        siteURL: siteURL,
                        token: token,
                        courseID: course.id,
                        userID: userID
                    )
                    return (course.id, report)
                }
            }

            var result: [Int: MoodleGradeReportDTO] = [:]
            for await (courseID, report) in group {
                if let report {
                    result[courseID] = report
                }
            }
            return result
        }
    }

    func downloadModuleFile(
        _ module: CachedModule,
        for account: MoodleAccount,
        modelContext: ModelContext
    ) async throws -> URL {
        if let existingPath = module.localCachedPath,
           FileManager.default.fileExists(atPath: existingPath) {
            return URL(fileURLWithPath: existingPath)
        }

        let downloadID = module.compositeID
        let displayTitle = module.fileName ?? module.name
        upsertDownloadProgress(id: downloadID, title: displayTitle, progress: 0.05, totalBytes: nil)
        defer { removeDownloadProgress(id: downloadID) }

        let credentials = try await keychain.loadCredentials(for: account.id)
        let downloaded = try await fileDownloader.downloadModuleFile(
            accountID: account.id,
            moduleID: module.moduleID,
            moduleName: module.name,
            preferredFileName: module.fileName,
            preferredMimeType: module.mimeType,
            fileURLString: module.fileURLString,
            webURLString: module.webURLString,
            credentials: credentials
        ) { [weak self] progress, totalBytes in
            Task { @MainActor [weak self] in
                self?.upsertDownloadProgress(
                    id: downloadID,
                    title: displayTitle,
                    progress: progress,
                    totalBytes: totalBytes
                )
            }
        }

        module.localCachedPath = downloaded.localURL.path(percentEncoded: false)
        if module.fileName == nil || module.fileName?.isEmpty == true {
            module.fileName = downloaded.fileName
        }
        if let detectedMime = downloaded.mimeType, !detectedMime.isEmpty {
            module.mimeType = detectedMime
        }
        try? modelContext.save()
        return downloaded.localURL
    }

    func prepareWebActivitySession(
        for targetURL: URL,
        account: MoodleAccount
    ) async throws -> PreparedWebActivitySession {
        let credentials = try await keychain.loadCredentials(for: account.id)
        let moodleHost = credentials.siteURL.host()?.lowercased() ?? account.siteHost.lowercased()
        let savedLogin = await resolveSavedLogin(
            for: credentials,
            account: account,
            targetURL: targetURL
        )
        let storedCookies = credentials.cookies?.isEmpty == false ? credentials.cookies : nil

        switch credentials.authKind {
        case .webSession:
            return PreparedWebActivitySession(
                url: targetURL,
                cookies: storedCookies,
                savedLogin: savedLogin,
                moodleHost: moodleHost
            )
        case .mobileToken:
            if let privateToken = credentials.privateToken,
               !privateToken.isEmpty,
               let liveClient = apiClient as? MoodleAPIClient,
               let autologinURL = try? await liveClient.fetchAutologinRedirectURL(
                siteURL: credentials.siteURL,
                token: credentials.token,
                privateToken: privateToken,
                userID: credentials.userID,
                targetURL: targetURL
               ) {
                return PreparedWebActivitySession(
                    url: autologinURL,
                    cookies: storedCookies,
                    savedLogin: savedLogin,
                    moodleHost: moodleHost
                )
            }
            return PreparedWebActivitySession(
                url: targetURL,
                cookies: storedCookies,
                savedLogin: savedLogin,
                moodleHost: moodleHost
            )
        }
    }

    func updateStoredWebCookies(
        _ cookies: [CodableHTTPCookie],
        for account: MoodleAccount
    ) async {
        guard !cookies.isEmpty,
              let credentials = try? await keychain.loadCredentials(for: account.id) else {
            return
        }
        let updated = credentials.withUpdatedWebSession(cookies: cookies, sesskey: nil)
        try? await keychain.saveCredentials(updated, for: account.id)
    }

    private func resolveSavedLogin(
        for credentials: KeychainCredentials,
        account: MoodleAccount,
        targetURL: URL
    ) async -> WebActivitySavedLogin? {
        if let username = credentials.loginUsername?.trimmingCharacters(in: .whitespacesAndNewlines),
           let password = credentials.loginPassword,
           !username.isEmpty,
           !password.isEmpty {
            return WebActivitySavedLogin(username: username, password: password)
        }

        let candidateHosts = [
            credentials.siteURL.host(),
            account.portalURL?.host(),
            targetURL.host()
        ]
        var seen: Set<String> = []
        for rawHost in candidateHosts {
            guard let host = rawHost?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !host.isEmpty,
                  seen.insert(host).inserted else {
                continue
            }
            if let savedPortal = try? await keychain.loadPortalLogin(for: host) {
                let username = savedPortal.username.trimmingCharacters(in: .whitespacesAndNewlines)
                if !username.isEmpty && !savedPortal.password.isEmpty {
                    return WebActivitySavedLogin(username: username, password: savedPortal.password)
                }
            }
        }
        return nil
    }

    func resolveExternalOrRedirectURL(
        for targetURL: URL,
        account: MoodleAccount
    ) async -> URL? {
        if YouTubeURLParser.parse(targetURL) != nil {
            return targetURL
        }
        guard targetURL.path.lowercased().contains("/mod/url/view.php") else {
            return nil
        }
        guard let credentials = try? await keychain.loadCredentials(for: account.id) else {
            return nil
        }
        if credentials.authKind == .webSession {
            return await webSessionClient.resolveURLModuleTarget(
                url: targetURL,
                cookies: credentials.cookies ?? []
            )
        }
        return nil
    }

    func fetchCourseCategories(
        for account: MoodleAccount
    ) async throws -> [MoodleCourseCategoryDTO] {
        let credentials = try await keychain.loadCredentials(for: account.id)
        let siteURL = credentials.siteURL

        switch credentials.authKind {
        case .webSession:
            return try await webSessionClient.fetchCourseCategories(
                siteURL: siteURL,
                cookies: credentials.cookies ?? []
            )

        case .mobileToken:
            if let liveClient = apiClient as? MoodleAPIClient,
               let categories = try? await liveClient.fetchCourseCategories(
                siteURL: siteURL,
                token: credentials.token
               ),
               !categories.isEmpty {
                return categories
            }
            // Fallback to site home HTML for Moodle instances that disable `core_course_get_categories`.
            return try await webSessionClient.fetchCourseCategories(
                siteURL: siteURL,
                cookies: credentials.cookies ?? []
            )
        }
    }

    func fetchCategoryDetail(
        categoryID: Int,
        for account: MoodleAccount
    ) async throws -> MoodleCategoryDetailDTO {
        let credentials = try await keychain.loadCredentials(for: account.id)
        let siteURL = credentials.siteURL

        switch credentials.authKind {
        case .webSession:
            return try await webSessionClient.fetchCategoryDetail(
                siteURL: siteURL,
                cookies: credentials.cookies ?? [],
                categoryID: categoryID
            )

        case .mobileToken:
            if let liveClient = apiClient as? MoodleAPIClient,
               let courses = try? await liveClient.fetchCoursesByCategory(
                siteURL: siteURL,
                token: credentials.token,
                categoryID: categoryID
               ) {
                return MoodleCategoryDetailDTO(
                    categoryID: categoryID,
                    subcategories: [],
                    courses: courses
                )
            }
            return try await webSessionClient.fetchCategoryDetail(
                siteURL: siteURL,
                cookies: credentials.cookies ?? [],
                categoryID: categoryID
            )
        }
    }

    private func upsertDownloadProgress(id: String, title: String, progress: Double, totalBytes: Int64?) {
        let item = DownloadTaskItem(id: id, title: title, progress: progress, totalBytes: totalBytes)
        if let index = activeDownloads.firstIndex(where: { $0.id == id }) {
            activeDownloads[index] = item
        } else {
            activeDownloads.append(item)
        }
    }

    private func removeDownloadProgress(id: String) {
        activeDownloads.removeAll { $0.id == id }
    }

    private func reconcileCourses(
        _ dtos: [MoodleCourseDTO],
        contentsByCourseID: [Int: [MoodleCourseSectionDTO]],
        siteURL: URL,
        for accountID: String,
        in modelContext: ModelContext
    ) {
        // Preserve valid offline file cache paths across refreshes.
        let moduleDescriptor = FetchDescriptor<CachedModule>(
            predicate: #Predicate { $0.accountID == accountID }
        )
        let existingModules = (try? modelContext.fetch(moduleDescriptor)) ?? []
        var preservedCacheByModuleID: [Int: (path: String, fileName: String?, mimeType: String?)] = [:]
        for existingModule in existingModules {
            if let path = existingModule.localCachedPath,
               FileManager.default.fileExists(atPath: path) {
                preservedCacheByModuleID[existingModule.moduleID] = (
                    path: path,
                    fileName: existingModule.fileName,
                    mimeType: existingModule.mimeType
                )
            }
        }

        let descriptor = FetchDescriptor<CachedCourse>(
            predicate: #Predicate { $0.accountID == accountID }
        )
        let existing = (try? modelContext.fetch(descriptor)) ?? []
        for item in existing {
            modelContext.delete(item)
        }

        for dto in dtos {
            let course = CachedCourse(
                accountID: accountID,
                courseID: dto.id,
                shortName: dto.shortname,
                fullName: dto.fullname,
                displayName: dto.displayname ?? dto.fullname,
                summary: RichTextLinkFormatter.htmlToPreservedMarkdown(dto.summary ?? "", baseURL: siteURL),
                categoryName: dto.coursecategory ?? "",
                progress: dto.progress,
                isCompleted: dto.completed ?? false,
                lastSyncedAt: .now
            )
            modelContext.insert(course)

            let sectionDTOs = contentsByCourseID[dto.id] ?? []
            for (index, sectionDTO) in sectionDTOs.enumerated() {
                let section = CachedSection(
                    accountID: accountID,
                    courseID: dto.id,
                    sectionID: sectionDTO.id,
                    name: sectionDTO.name,
                    summary: RichTextLinkFormatter.htmlToPreservedMarkdown(sectionDTO.summary ?? "", baseURL: siteURL),
                    sectionIndex: sectionDTO.section ?? index,
                    isVisible: (sectionDTO.visible ?? 1) == 1
                )
                section.course = course
                modelContext.insert(section)

                for (modIndex, modDTO) in sectionDTO.modules.enumerated() {
                    let primaryFile = modDTO.contents?.first
                    let preservedCache = preservedCacheByModuleID[modDTO.id]

                    var descriptionText = RichTextLinkFormatter.htmlToPreservedMarkdown(
                        modDTO.description ?? "",
                        baseURL: siteURL
                    )
                    if let contents = modDTO.contents, contents.count > 1 {
                        let extraLinks = contents.compactMap { item -> String? in
                            guard let rawURL = item.fileurl,
                                  let url = URL(string: rawURL, relativeTo: siteURL)?.absoluteURL else {
                                return nil
                            }
                            return "[\(item.filename)](\(url.absoluteString))"
                        }
                        if !extraLinks.isEmpty {
                            let joined = extraLinks.joined(separator: "\n")
                            descriptionText = descriptionText.isEmpty ? joined : "\(descriptionText)\n\(joined)"
                        }
                    }

                    let module = CachedModule(
                        accountID: accountID,
                        courseID: dto.id,
                        sectionID: sectionDTO.id,
                        moduleID: modDTO.id,
                        name: modDTO.name,
                        moduleType: modDTO.modname,
                        moduleDescription: descriptionText,
                        webURLString: modDTO.url,
                        fileURLString: primaryFile?.fileurl,
                        fileName: preservedCache?.fileName ?? primaryFile?.filename,
                        mimeType: preservedCache?.mimeType ?? primaryFile?.mimetype,
                        fileSize: primaryFile?.filesize,
                        localCachedPath: preservedCache?.path,
                        isCompleted: (modDTO.completiondata?.state ?? 0) > 0,
                        sortOrder: modIndex
                    )
                    module.section = section
                    modelContext.insert(module)
                }
            }
        }
    }

    private func reconcileAssignments(
        _ response: MoodleAssignmentsResponseDTO?,
        for accountID: String,
        in modelContext: ModelContext
    ) {
        guard let response else { return }

        let descriptor = FetchDescriptor<CachedAssignment>(
            predicate: #Predicate { $0.accountID == accountID }
        )
        let existing = (try? modelContext.fetch(descriptor)) ?? []
        for item in existing {
            modelContext.delete(item)
        }

        for course in response.courses {
            for dto in course.assignments {
                let dueDate = dto.duedate.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                let cutoffDate = dto.cutoffdate.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }

                let cached = CachedAssignment(
                    accountID: accountID,
                    assignmentID: dto.id,
                    courseID: course.id,
                    courseName: course.fullname,
                    name: dto.name,
                    introHTML: dto.intro ?? "",
                    dueDate: dueDate,
                    cutoffDate: cutoffDate
                )
                modelContext.insert(cached)
            }
        }
    }

    private func reconcileGrades(
        _ gradesByCourseID: [Int: MoodleGradeReportDTO],
        courses: [MoodleCourseDTO],
        for accountID: String,
        in modelContext: ModelContext
    ) {
        let descriptor = FetchDescriptor<CachedGradeItem>(
            predicate: #Predicate { $0.accountID == accountID }
        )
        let existing = (try? modelContext.fetch(descriptor)) ?? []
        for item in existing {
            modelContext.delete(item)
        }

        let courseNameByID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0.displayname ?? $0.fullname) })

        for (courseID, report) in gradesByCourseID {
            let courseName = courseNameByID[courseID] ?? "Course \(courseID)"
            for userGrade in report.usergrades {
                for item in userGrade.gradeitems {
                    guard let itemName = item.itemname, !itemName.isEmpty else { continue }
                    let cached = CachedGradeItem(
                        accountID: accountID,
                        gradeItemID: item.id,
                        courseID: courseID,
                        courseName: courseName,
                        itemName: itemName,
                        itemType: item.itemtype ?? "mod",
                        gradeFormatted: stripHTMLTags(item.gradeformatted ?? "—"),
                        gradeRaw: item.graderaw,
                        gradeMin: item.grademin,
                        gradeMax: item.grademax,
                        percentageFormatted: stripHTMLTags(item.percentageformatted ?? "—"),
                        feedback: stripHTMLTags(item.feedback ?? ""),
                        weightFormatted: stripHTMLTags(item.weightformatted ?? "—")
                    )
                    modelContext.insert(cached)
                }
            }
        }
    }

    private func reconcileCalendarEvents(
        _ response: MoodleCalendarEventsResponseDTO?,
        for accountID: String,
        in modelContext: ModelContext
    ) {
        guard let response else { return }

        let descriptor = FetchDescriptor<CachedCalendarEvent>(
            predicate: #Predicate { $0.accountID == accountID }
        )
        let existing = (try? modelContext.fetch(descriptor)) ?? []
        for item in existing {
            modelContext.delete(item)
        }

        for dto in response.events {
            let cached = CachedCalendarEvent(
                accountID: accountID,
                eventID: dto.id,
                courseID: dto.courseid,
                name: dto.name,
                eventDescription: stripHTMLTags(dto.description ?? ""),
                moduleName: dto.modulename,
                eventType: dto.eventtype,
                startDate: Date(timeIntervalSince1970: dto.timestart),
                durationSeconds: dto.timeduration ?? 0,
                webURLString: dto.url
            )
            modelContext.insert(cached)
        }
    }

    private func stripHTMLTags(_ raw: String) -> String {
        guard raw.contains("<") else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        return raw
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct DownloadTaskItem: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let progress: Double
    let totalBytes: Int64?
}
