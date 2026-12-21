import Foundation

nonisolated struct MoodleWebSessionPayload: Sendable {
    let courses: [MoodleCourseDTO]
    let sectionsByCourseID: [Int: [MoodleCourseSectionDTO]]
    let assignments: MoodleAssignmentsResponseDTO
    let gradesByCourseID: [Int: MoodleGradeReportDTO]
    let calendarEvents: MoodleCalendarEventsResponseDTO
    let resolvedSesskey: String?
    let refreshedCookies: [CodableHTTPCookie]
}

/// Cookie-authenticated Moodle client for universities that disable `moodle_mobile_app` Web Services
/// and sign students in through an external Student Services Portal.
actor MoodleWebSessionClient {
    private let decoder = MoodleResponseDecoder()

    func fetchAll(
        siteURL: URL,
        cookies: [CodableHTTPCookie],
        sesskey initialSesskey: String?,
        userID: Int
    ) async throws -> MoodleWebSessionPayload {
        let (session, storage) = makeSession(cookies: cookies, siteURL: siteURL)
        defer { session.finishTasksAndInvalidate() }

        let sesskey: String
        if let initialSesskey, !initialSesskey.isEmpty {
            sesskey = initialSesskey
        } else {
            sesskey = try await discoverSesskey(
                siteURL: siteURL,
                session: session,
                cookies: cookies,
                storage: storage
            )
        }

        let courses = try await fetchEnrolledCourses(
            siteURL: siteURL,
            sesskey: sesskey,
            session: session,
            cookies: cookies,
            storage: storage
        )

        let sectionsByCourseID = await fetchSectionsMap(
            courses: courses,
            siteURL: siteURL,
            sesskey: sesskey,
            session: session,
            cookies: cookies,
            storage: storage
        )

        let gradesByCourseID = await fetchGradesMap(
            courses: courses,
            siteURL: siteURL,
            userID: userID,
            session: session,
            cookies: cookies,
            storage: storage
        )

        let (calendarEvents, assignments) = await fetchUpcomingActionEvents(
            siteURL: siteURL,
            sesskey: sesskey,
            courses: courses,
            session: session,
            cookies: cookies,
            storage: storage
        )

        let refreshedCookies = (storage.cookies ?? []).compactMap(CodableHTTPCookie.init(cookie:))

        return MoodleWebSessionPayload(
            courses: courses,
            sectionsByCourseID: sectionsByCourseID,
            assignments: assignments,
            gradesByCourseID: gradesByCourseID,
            calendarEvents: calendarEvents,
            resolvedSesskey: sesskey,
            refreshedCookies: refreshedCookies
        )
    }

    private func makeSession(
        cookies: [CodableHTTPCookie],
        siteURL: URL
    ) -> (URLSession, HTTPCookieStorage) {
        let configuration = URLSessionConfiguration.ephemeral
        let storage = HTTPCookieStorage()
        let httpCookies = cookies.compactMap { $0.toHTTPCookie() }
        storage.setCookies(httpCookies, for: siteURL, mainDocumentURL: siteURL)
        for cookie in httpCookies {
            storage.setCookie(cookie)
        }
        configuration.httpCookieStorage = storage
        configuration.httpShouldSetCookies = true
        return (URLSession(configuration: configuration), storage)
    }

    private func authorizedRequest(
        for url: URL,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) -> URLRequest {
        var request = URLRequest(url: url)
        let host = url.host()?.lowercased() ?? ""
        let path = url.path.isEmpty ? "/" : url.path
        let storedNames = Set((storage.cookies(for: url) ?? []).map(\.name))

        let fallbackCookies = cookies.filter { cookie in
            guard !storedNames.contains(cookie.name) else { return false }
            let cookieDomain = cookie.domain
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()
            let domainMatches = !cookieDomain.isEmpty &&
                (host == cookieDomain || host.hasSuffix("." + cookieDomain))
            let pathMatches = path.hasPrefix(cookie.path) || cookie.path == "/"
            return domainMatches && pathMatches
        }

        if !fallbackCookies.isEmpty {
            let storedPairs = (storage.cookies(for: url) ?? []).map { "\($0.name)=\($0.value)" }
            let extraPairs = fallbackCookies.map { "\($0.name)=\($0.value)" }
            request.setValue((storedPairs + extraPairs).joined(separator: "; "), forHTTPHeaderField: "Cookie")
        }
        return request
    }

    private func discoverSesskey(
        siteURL: URL,
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) async throws -> String {
        let candidatePaths = ["my/courses.php", "my/", ""]
        for relativePath in candidatePaths {
            let candidateURL = relativePath.isEmpty ? siteURL : siteURL.appending(path: relativePath)
            guard let (html, finalURL) = try? await fetchHTML(
                url: candidateURL,
                session: session,
                cookies: cookies,
                storage: storage
            ) else {
                continue
            }
            if finalURL.path.contains("/login/") || MoodleWebSessionHTMLParser.isLoginHTML(html) {
                continue
            }
            if let sesskey = MoodleWebSessionHTMLParser.extractSesskey(from: html) {
                return sesskey
            }
        }
        throw MoodleAPIError.unauthorized
    }

    private func fetchEnrolledCourses(
        siteURL: URL,
        sesskey: String,
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) async throws -> [MoodleCourseDTO] {
        var lastError: Error?

        // Primary: Moodle internal web AJAX API used by the Dashboard / My Courses overview block.
        let classifications = ["all", "inprogress", "allincludinghidden"]
        for classification in classifications {
            let args: [String: Any] = [
                "offset": 0,
                "limit": 0,
                "classification": classification,
                "sort": "fullname",
                "customfieldname": "",
                "customfieldvalue": ""
            ]

            do {
                let data = try await callInternalAJAX(
                    siteURL: siteURL,
                    sesskey: sesskey,
                    methodName: "core_course_get_enrolled_courses_by_timeline_classification",
                    args: args,
                    session: session,
                    cookies: cookies,
                    storage: storage
                )
                let decoded = try decoder.decodeAJAXEnvelope(WebEnrolledCoursesResponse.self, from: data)
                if !decoded.courses.isEmpty {
                    return decoded.courses.map { item in
                        MoodleCourseDTO(
                            id: item.id,
                            shortname: item.shortname ?? "COURSE",
                            fullname: item.fullname ?? item.fullnamedisplay ?? "Course \(item.id)",
                            displayname: item.fullnamedisplay ?? item.fullname,
                            summary: item.summary,
                            startdate: item.startdate,
                            enddate: item.enddate,
                            visible: item.isHidden ? 0 : 1,
                            progress: item.progress,
                            completed: item.completed,
                            category: nil,
                            coursecategory: item.coursecategory
                        )
                    }
                }
            } catch let error as MoodleAPIError where error == .unauthorized {
                throw error
            } catch {
                lastError = error
            }
        }

        // Fallback: server-rendered HTML pages across Moodle 3.x / 4.x / 5.x
        let fallbackPaths = [
            "my/courses.php",
            "grade/report/overview/index.php",
            "user/profile.php",
            "my/",
            "index.php?redirect=0"
        ]

        var mergedByID: [Int: MoodleCourseDTO] = [:]
        var orderedIDs: [Int] = []
        var sawLoginPage = false
        var succeededAtLeastOnePage = false

        for relativePath in fallbackPaths {
            guard let targetURL = URL(string: relativePath, relativeTo: siteURL)?.absoluteURL else {
                continue
            }
            do {
                let (html, finalURL) = try await fetchHTML(
                    url: targetURL,
                    session: session,
                    cookies: cookies,
                    storage: storage
                )
                if finalURL.path.contains("/login/") || MoodleWebSessionHTMLParser.isLoginHTML(html) {
                    sawLoginPage = true
                    continue
                }
                succeededAtLeastOnePage = true

                let parsed = MoodleWebSessionHTMLParser.parseCoursesFromHTML(html)
                for course in parsed {
                    if mergedByID[course.id] == nil {
                        mergedByID[course.id] = course
                        orderedIDs.append(course.id)
                    }
                }
                if !mergedByID.isEmpty && (relativePath == "my/courses.php" || relativePath == "grade/report/overview/index.php") {
                    break
                }
            } catch let error as MoodleAPIError where error == .unauthorized {
                sawLoginPage = true
            } catch {
                lastError = error
            }
        }

        let mergedCourses = orderedIDs.compactMap { mergedByID[$0] }
        if !mergedCourses.isEmpty {
            return mergedCourses
        }

        if sawLoginPage && !succeededAtLeastOnePage {
            throw MoodleAPIError.unauthorized
        }

        if !succeededAtLeastOnePage, let lastError {
            throw lastError
        }

        return []
    }

    private func fetchSectionsMap(
        courses: [MoodleCourseDTO],
        siteURL: URL,
        sesskey: String,
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) async -> [Int: [MoodleCourseSectionDTO]] {
        await withTaskGroup(of: (Int, [MoodleCourseSectionDTO]).self) { group in
            for course in courses {
                group.addTask {
                    let sections = (try? await self.fetchCourseSections(
                        courseID: course.id,
                        siteURL: siteURL,
                        sesskey: sesskey,
                        session: session,
                        cookies: cookies,
                        storage: storage
                    )) ?? []
                    return (course.id, sections)
                }
            }

            var result: [Int: [MoodleCourseSectionDTO]] = [:]
            for await (courseID, sections) in group {
                result[courseID] = sections
            }
            return result
        }
    }

    private func fetchCourseSections(
        courseID: Int,
        siteURL: URL,
        sesskey: String,
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) async throws -> [MoodleCourseSectionDTO] {
        // Fetch course HTML to capture rich descriptions, label blocks, section summaries, and embedded hyperlinks.
        var htmlSections: [MoodleCourseSectionDTO] = []
        var components = URLComponents(
            url: siteURL.appending(path: "course/view.php"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "id", value: String(courseID))]
        if let courseURL = components?.url,
           let (html, _) = try? await fetchHTML(
            url: courseURL,
            session: session,
            cookies: cookies,
            storage: storage
           ) {
            htmlSections = MoodleWebSessionHTMLParser.parseSectionsFromCourseHTML(html, siteURL: siteURL)
        }

        // Primary structured state (Moodle 4.x): core_courseformat_get_state, enriched with HTML summaries/links.
        if let data = try? await callInternalAJAX(
            siteURL: siteURL,
            sesskey: sesskey,
            methodName: "core_courseformat_get_state",
            args: ["courseid": courseID],
            session: session,
            cookies: cookies,
            storage: storage
        ),
           let stateString = try? decoder.decodeAJAXEnvelope(String.self, from: data),
           let stateData = stateString.data(using: .utf8),
           let state = try? JSONDecoder().decode(CourseFormatStateDTO.self, from: stateData),
           !state.section.isEmpty {
            let htmlSectionsByNumber = Dictionary(uniqueKeysWithValues: htmlSections.map { ($0.section ?? 0, $0) })
            let htmlModulesByID = Dictionary(
                uniqueKeysWithValues: htmlSections.flatMap(\.modules).map { ($0.id, $0) }
            )
            let modulesByID = Dictionary(uniqueKeysWithValues: state.cm.map { ($0.id, $0) })

            return state.section.enumerated().map { index, section in
                let sectionNumber = section.number ?? index
                let htmlSection = htmlSectionsByNumber[sectionNumber]
                var seenModuleIDs: Set<Int> = []

                var modules: [MoodleModuleDTO] = (section.cmlist ?? []).compactMap { cmID in
                    guard let cm = modulesByID[cmID] else { return nil }
                    seenModuleIDs.insert(cm.id)
                    let htmlModule = htmlModulesByID[cm.id]

                    let resolvedURL = cm.url ?? htmlModule?.url
                    let resolvedName: String
                    if let cmName = cm.name, !cmName.isEmpty {
                        resolvedName = cmName
                    } else if let htmlName = htmlModule?.name, !htmlName.isEmpty {
                        resolvedName = htmlName
                    } else {
                        resolvedName = "Module \(cm.id)"
                    }

                    return MoodleModuleDTO(
                        id: cm.id,
                        url: resolvedURL,
                        name: resolvedName,
                        instance: cm.instance,
                        description: htmlModule?.description,
                        visible: cm.visible == true ? 1 : 0,
                        uservisible: cm.uservisible,
                        modicon: nil,
                        modname: cm.module ?? htmlModule?.modname ?? "resource",
                        modplural: nil,
                        completion: nil,
                        completiondata: nil,
                        contents: htmlModule?.contents
                    )
                }

                if let extraHTMLModules = htmlSection?.modules {
                    for extra in extraHTMLModules where !seenModuleIDs.contains(extra.id) {
                        modules.append(extra)
                    }
                }

                return MoodleCourseSectionDTO(
                    id: section.id,
                    name: section.title ?? htmlSection?.name ?? "Section \(index + 1)",
                    visible: section.visible == true ? 1 : 0,
                    summary: htmlSection?.summary,
                    section: sectionNumber,
                    uservisible: true,
                    modules: modules
                )
            }
        }

        return htmlSections
    }

    private func fetchGradesMap(
        courses: [MoodleCourseDTO],
        siteURL: URL,
        userID: Int,
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) async -> [Int: MoodleGradeReportDTO] {
        await withTaskGroup(of: (Int, MoodleGradeReportDTO?).self) { group in
            for course in courses {
                group.addTask {
                    let report = try? await self.fetchCourseGrades(
                        courseID: course.id,
                        siteURL: siteURL,
                        userID: userID,
                        session: session,
                        cookies: cookies,
                        storage: storage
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

    private func fetchCourseGrades(
        courseID: Int,
        siteURL: URL,
        userID: Int,
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) async throws -> MoodleGradeReportDTO {
        var components = URLComponents(
            url: siteURL.appending(path: "grade/report/user/index.php"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "id", value: String(courseID))]
        guard let url = components?.url else {
            return MoodleGradeReportDTO(usergrades: [])
        }

        let (html, _) = try await fetchHTML(
            url: url,
            session: session,
            cookies: cookies,
            storage: storage
        )
        let items = MoodleWebSessionHTMLParser.parseGradesFromHTML(html, courseID: courseID)
        return MoodleGradeReportDTO(
            usergrades: [
                MoodleUserGradeDTO(
                    courseid: courseID,
                    userid: userID,
                    userfullname: nil,
                    gradeitems: items
                )
            ]
        )
    }

    private func fetchUpcomingActionEvents(
        siteURL: URL,
        sesskey: String,
        courses: [MoodleCourseDTO],
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) async -> (MoodleCalendarEventsResponseDTO, MoodleAssignmentsResponseDTO) {
        let now = Date.now.timeIntervalSince1970
        let args: [String: Any] = [
            "timesortfrom": Int(now - 86_400),
            "timesortto": Int(now + 86_400 * 60),
            "limitnum": 50
        ]

        guard let data = try? await callInternalAJAX(
            siteURL: siteURL,
            sesskey: sesskey,
            methodName: "core_calendar_get_action_events_by_timesort",
            args: args,
            session: session,
            cookies: cookies,
            storage: storage
        ),
              let decoded = try? decoder.decodeAJAXEnvelope(WebActionEventsResponse.self, from: data) else {
            return (
                MoodleCalendarEventsResponseDTO(events: []),
                MoodleAssignmentsResponseDTO(courses: [])
            )
        }

        let calendarEvents: [MoodleCalendarEventDTO] = decoded.events.map { event in
            MoodleCalendarEventDTO(
                id: event.id,
                name: event.name,
                description: event.description,
                courseid: event.course?.id,
                modulename: event.modulename,
                instance: event.instance,
                eventtype: event.eventtype,
                timestart: event.timesort ?? event.timestart ?? now,
                timeduration: nil,
                url: event.url
            )
        }

        let courseNameByID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0.displayname ?? $0.fullname) })
        let courseShortByID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0.shortname) })

        var groupedAssignments: [Int: [MoodleAssignmentDTO]] = [:]
        for event in decoded.events where event.modulename == "assign" {
            guard let courseID = event.course?.id else { continue }
            let assignment = MoodleAssignmentDTO(
                id: event.instance ?? event.id,
                cmid: nil,
                course: courseID,
                name: event.name,
                intro: event.description,
                duedate: event.timesort ?? event.timestart,
                allowsubmissionsfromdate: nil,
                cutoffdate: nil,
                grade: nil,
                introattachments: nil
            )
            groupedAssignments[courseID, default: []].append(assignment)
        }

        let assignmentCourses = groupedAssignments.map { courseID, items in
            MoodleAssignmentCourseDTO(
                id: courseID,
                fullname: courseNameByID[courseID] ?? "Course \(courseID)",
                shortname: courseShortByID[courseID] ?? "COURSE",
                assignments: items
            )
        }

        return (
            MoodleCalendarEventsResponseDTO(events: calendarEvents),
            MoodleAssignmentsResponseDTO(courses: assignmentCourses)
        )
    }

    private func callInternalAJAX(
        siteURL: URL,
        sesskey: String,
        methodName: String,
        args: [String: Any],
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) async throws -> Data {
        var components = URLComponents(
            url: siteURL.appending(path: "lib/ajax/service.php"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "sesskey", value: sesskey),
            URLQueryItem(name: "info", value: methodName)
        ]
        guard let url = components?.url else {
            throw MoodleAPIError.invalidEndpointURL
        }

        let payload: [[String: Any]] = [
            [
                "index": 0,
                "methodname": methodName,
                "args": args
            ]
        ]

        var request = authorizedRequest(for: url, cookies: cookies, storage: storage)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw MoodleAPIError.httpError(statusCode: http.statusCode)
        }

        if let text = String(data: data, encoding: .utf8),
           text.contains("servicerequireslogin") ||
           text.contains("requireloginerror") ||
           text.contains("invalidsesskey") {
            throw MoodleAPIError.unauthorized
        }

        return data
    }

    private func fetchHTML(
        url: URL,
        session: URLSession,
        cookies: [CodableHTTPCookie],
        storage: HTTPCookieStorage
    ) async throws -> (String, URL) {
        let request = authorizedRequest(for: url, cookies: cookies, storage: storage)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw MoodleAPIError.httpError(statusCode: http.statusCode)
        }
        let finalURL = response.url ?? url
        if finalURL.path.contains("/login/") {
            throw MoodleAPIError.unauthorized
        }
        let html = String(data: data, encoding: .utf8) ?? ""
        return (html, finalURL)
    }

    func resolveURLModuleTarget(
        url: URL,
        cookies: [CodableHTTPCookie]
    ) async -> URL? {
        if YouTubeURLParser.parse(url) != nil {
            return url
        }
        let (session, storage) = makeSession(cookies: cookies, siteURL: url)
        defer { session.finishTasksAndInvalidate() }

        let request = authorizedRequest(for: url, cookies: cookies, storage: storage)
        guard let (data, response) = try? await session.data(for: request) else {
            return nil
        }

        if let finalURL = response.url {
            if YouTubeURLParser.parse(finalURL) != nil {
                return finalURL
            }
            if finalURL.host()?.lowercased() != url.host()?.lowercased() ||
                !finalURL.path.lowercased().contains("/mod/url/view.php") {
                return finalURL
            }
        }

        guard let html = String(data: data, encoding: .utf8) else {
            return nil
        }
        return MoodleWebSessionHTMLParser.extractURLTarget(fromURLModuleHTML: html, baseURL: response.url ?? url)
    }

    func fetchCourseCategories(
        siteURL: URL,
        cookies: [CodableHTTPCookie]
    ) async throws -> [MoodleCourseCategoryDTO] {
        let (session, storage) = makeSession(cookies: cookies, siteURL: siteURL)
        defer { session.finishTasksAndInvalidate() }

        let candidatePaths = ["index.php?redirect=0", "course/index.php"]
        var sawUnauthorized = false
        var lastError: Error?

        for relativePath in candidatePaths {
            guard let targetURL = URL(string: relativePath, relativeTo: siteURL)?.absoluteURL else {
                continue
            }
            do {
                let (html, finalURL) = try await fetchHTML(
                    url: targetURL,
                    session: session,
                    cookies: cookies,
                    storage: storage
                )
                if finalURL.path.contains("/login/") || MoodleWebSessionHTMLParser.isLoginHTML(html) {
                    sawUnauthorized = true
                    continue
                }
                let categories = MoodleWebSessionHTMLParser.parseCategoriesFromHTML(html, siteURL: siteURL)
                if !categories.isEmpty {
                    return categories
                }
            } catch let error as MoodleAPIError where error == .unauthorized {
                sawUnauthorized = true
            } catch {
                lastError = error
            }
        }

        if sawUnauthorized {
            throw MoodleAPIError.unauthorized
        }
        if let lastError {
            throw lastError
        }
        return []
    }

    func fetchCategoryDetail(
        siteURL: URL,
        cookies: [CodableHTTPCookie],
        categoryID: Int
    ) async throws -> MoodleCategoryDetailDTO {
        let (session, storage) = makeSession(cookies: cookies, siteURL: siteURL)
        defer { session.finishTasksAndInvalidate() }

        var components = URLComponents(
            url: siteURL.appending(path: "course/index.php"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "categoryid", value: String(categoryID))]
        guard let targetURL = components?.url else {
            throw MoodleAPIError.invalidEndpointURL
        }

        let (html, finalURL) = try await fetchHTML(
            url: targetURL,
            session: session,
            cookies: cookies,
            storage: storage
        )
        if finalURL.path.contains("/login/") || MoodleWebSessionHTMLParser.isLoginHTML(html) {
            throw MoodleAPIError.unauthorized
        }

        return MoodleWebSessionHTMLParser.parseCategoryDetailFromHTML(
            html,
            categoryID: categoryID,
            siteURL: siteURL
        )
    }
}

nonisolated enum MoodleWebSessionHTMLParser: Sendable {
    static func extractSesskey(from html: String) -> String? {
        if let match = firstRegexCapture(in: html, pattern: #""sesskey"\s*:\s*"([^"]+)""#) {
            return match
        }
        if let match = firstRegexCapture(in: html, pattern: #"sesskey=([A-Za-z0-9]+)"#) {
            return match
        }
        return nil
    }

    static func isLoginHTML(_ html: String) -> Bool {
        let lower = html.lowercased()
        let hasLoginFormAction = lower.contains("/login/index.php") &&
            (lower.contains("name=\"password\"") || lower.contains("name='password'"))
        let hasGuestUserMarker = lower.contains("class=\"logininfo\"") && lower.contains("not logged in")
        return hasLoginFormAction || hasGuestUserMarker
    }

    static func parseCoursesFromHTML(_ html: String) -> [MoodleCourseDTO] {
        let patterns = [
            #"<a\b[^>]*href="[^"]*course/view\.php\?id=(\d+)[^"]*"[^>]*>([\s\S]*?)</a>"#,
            #"<a\b[^>]*href="[^"]*grade/report/user/index\.php\?id=(\d+)[^"]*"[^>]*>([\s\S]*?)</a>"#,
            #"<a\b[^>]*href="[^"]*user/view\.php\?[^"]*course=(\d+)[^"]*"[^>]*>([\s\S]*?)</a>"#
        ]

        let nsHTML = html as NSString
        var seen: Set<Int> = []
        var courses: [MoodleCourseDTO] = []

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
            for match in matches where match.numberOfRanges >= 3 {
                let idStr = nsHTML.substring(with: match.range(at: 1))
                let rawInner = nsHTML.substring(with: match.range(at: 2))
                let stripped = stripAccessibilityLabels(rawInner)
                let cleanName = cleanHTML(stripped)

                guard let courseID = Int(idStr),
                      courseID > 0,
                      !cleanName.isEmpty,
                      !isNavigationNoise(cleanName),
                      !seen.contains(courseID) else {
                    continue
                }
                seen.insert(courseID)
                courses.append(
                    MoodleCourseDTO(
                        id: courseID,
                        shortname: cleanName.components(separatedBy: " ").first ?? "COURSE",
                        fullname: cleanName,
                        displayname: cleanName,
                        summary: nil,
                        startdate: nil,
                        enddate: nil,
                        visible: 1,
                        progress: nil,
                        completed: nil,
                        category: nil,
                        coursecategory: nil
                    )
                )
            }
        }

        if courses.contains(where: { $0.id > 1 }) {
            return courses.filter { $0.id > 1 }
        }
        return courses
    }

    static func parseSectionsFromCourseHTML(_ html: String, siteURL: URL) -> [MoodleCourseSectionDTO] {
        let sanitizedHTML = stripAccessibilityLabels(html)
        let headerRegex = try? NSRegularExpression(
            pattern: #"<li[^>]*\bid="section-(\d+)"[^>]*>"#,
            options: [.caseInsensitive]
        )
        let nsHTML = sanitizedHTML as NSString
        let headerMatches = headerRegex?.matches(in: sanitizedHTML, range: NSRange(location: 0, length: nsHTML.length)) ?? []

        if headerMatches.isEmpty {
            let modules = parseModulesFromHTML(sanitizedHTML, siteURL: siteURL)
            guard !modules.isEmpty else { return [] }
            return [
                MoodleCourseSectionDTO(
                    id: 0,
                    name: "Course Materials",
                    visible: 1,
                    summary: nil,
                    section: 0,
                    uservisible: true,
                    modules: modules
                )
            ]
        }

        return headerMatches.enumerated().map { index, match in
            let sectionNumber = Int(nsHTML.substring(with: match.range(at: 1))) ?? index
            let bodyStart = match.range.location + match.range.length
            let bodyEnd = index + 1 < headerMatches.count ? headerMatches[index + 1].range.location : nsHTML.length
            let sectionBody = nsHTML.substring(with: NSRange(location: bodyStart, length: max(0, bodyEnd - bodyStart)))

            let rawTitle = firstRegexCapture(
                in: sectionBody,
                pattern: #"<h[34][^>]*class="[^"]*sectionname[^"]*"[^>]*>([\s\S]*?)</h[34]>"#
            ) ?? "Topic \(sectionNumber)"
            let title = cleanHTML(rawTitle)

            // Extract section summary HTML before the section's module list.
            let introBoundaryRange = sectionBody.range(of: #"<ul[^>]*class="[^"]*section[^"]*"#, options: [.regularExpression, .caseInsensitive])
            let headerOnlyHTML = introBoundaryRange.map { String(sectionBody[..<$0.lowerBound]) } ?? sectionBody
            let rawSummaryHTML = RichTextLinkFormatter.extractBalancedDivContent(
                in: headerOnlyHTML,
                classPattern: "summarytext"
            ) ?? RichTextLinkFormatter.extractBalancedDivContent(
                in: headerOnlyHTML,
                classPattern: #"\bsummary\b"#
            )
            let formattedSummary = rawSummaryHTML
                .map { RichTextLinkFormatter.htmlToPreservedMarkdown($0, baseURL: siteURL) }
                .flatMap { $0.isEmpty ? nil : $0 }

            let modules = parseModulesFromHTML(sectionBody, siteURL: siteURL)

            return MoodleCourseSectionDTO(
                id: sectionNumber + 1,
                name: title.isEmpty ? "Section \(sectionNumber)" : title,
                visible: 1,
                summary: formattedSummary,
                section: sectionNumber,
                uservisible: true,
                modules: modules
            )
        }
    }

    static func parseModulesFromHTML(_ html: String, siteURL: URL) -> [MoodleModuleDTO] {
        let sanitizedHTML = stripAccessibilityLabels(html)
        let headerPattern = #"<li([^>]*\bid="module-(\d+)"[^>]*)>"#
        guard let headerRegex = try? NSRegularExpression(pattern: headerPattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsHTML = sanitizedHTML as NSString
        let matches = headerRegex.matches(in: sanitizedHTML, range: NSRange(location: 0, length: nsHTML.length))

        return matches.enumerated().compactMap { index, match in
            guard match.numberOfRanges >= 3 else { return nil }
            let attributes = nsHTML.substring(with: match.range(at: 1))
            let modID = Int(nsHTML.substring(with: match.range(at: 2))) ?? 0
            let bodyStart = match.range.location + match.range.length
            let nextModLocation = index + 1 < matches.count ? matches[index + 1].range.location : nsHTML.length
            let slice = nsHTML.substring(with: NSRange(location: bodyStart, length: max(0, nextModLocation - bodyStart)))

            // Stop at section boundary if present inside slice.
            let inner: String
            if let sectionEnd = slice.range(of: #"<li[^>]*\bid="section-\d+""#, options: [.regularExpression, .caseInsensitive]) {
                inner = String(slice[..<sectionEnd.lowerBound])
            } else {
                inner = slice
            }

            let classes = firstRegexCapture(in: attributes, pattern: #"class="([^"]*)""#) ?? ""
            let modType = firstRegexCapture(in: classes, pattern: #"modtype_([a-z0-9_]+)"#) ?? "resource"

            let primaryAnchorHref = firstRegexCapture(
                in: inner,
                pattern: #"<a\b[^>]*class="[^"]*aalink[^"]*"[^>]*href="([^"]+)""#
            ) ?? firstRegexCapture(
                in: inner,
                pattern: #"<a\b[^>]*href="([^"]+)"[^>]*class="[^"]*aalink[^"]*""#
            )

            let fallbackContentHref = firstMeaningfulHref(in: inner, baseURL: siteURL)
            let rawHref = primaryAnchorHref ?? fallbackContentHref
            let decodedHref = rawHref.map { RichTextLinkFormatter.decodeHTMLEntities($0) }
            let resolvedURL = decodedHref.flatMap { RichTextLinkFormatter.resolveMeaningfulURL($0, baseURL: siteURL)?.absoluteString }

            // Preserve all rich text & hyperlinks inside label / description containers.
            let descriptionHTML = extractModuleDescriptionHTML(from: inner, modType: modType)
            let formattedDescription = descriptionHTML
                .map { RichTextLinkFormatter.htmlToPreservedMarkdown($0, baseURL: siteURL) }
                .flatMap { $0.isEmpty ? nil : $0 }

            let rawInstanceName = firstRegexCapture(
                in: inner,
                pattern: #"<span[^>]*class="[^"]*instancename[^"]*"[^>]*>([\s\S]*?)</span>"#
            ) ?? firstRegexCapture(
                in: inner,
                pattern: #"<a[^>]*class="[^"]*aalink[^"]*"[^>]*>([\s\S]*?)</a>"#
            )
            var name = rawInstanceName.map { cleanHTML($0) } ?? ""
            if name.isEmpty, let formattedDescription {
                let links = RichTextLinkFormatter.extractLinks(from: formattedDescription)
                if let firstLink = links.first {
                    name = firstLink.title
                } else {
                    name = formattedDescription.components(separatedBy: .newlines).first ?? ""
                }
            }
            if name.isEmpty {
                name = modType == "label" ? "Course Note & Links" : "Activity \(modID)"
            }

            var synthesizedContents: [MoodleModuleContentDTO]? = nil
            if let resolvedURL {
                let lowerURL = resolvedURL.lowercased()
                let hasPDFIconHint = inner.lowercased().contains("f/pdf") || lowerURL.hasSuffix(".pdf")
                if lowerURL.contains("pluginfile.php") || hasPDFIconHint {
                    let remoteURL = URL(string: resolvedURL)
                    let lastComponent = remoteURL?.lastPathComponent ?? ""
                    let inferredFileName: String
                    if !lastComponent.isEmpty && lastComponent != "view.php" && lastComponent != "pluginfile.php" {
                        inferredFileName = lastComponent
                    } else if hasPDFIconHint {
                        inferredFileName = "\(name).pdf"
                    } else {
                        inferredFileName = name
                    }
                    synthesizedContents = [
                        MoodleModuleContentDTO(
                            type: "file",
                            filename: inferredFileName,
                            filepath: nil,
                            filesize: nil,
                            fileurl: lowerURL.contains("pluginfile.php") ? resolvedURL : nil,
                            timecreated: nil,
                            timemodified: nil,
                            mimetype: hasPDFIconHint ? "application/pdf" : nil
                        )
                    ]
                }
            }

            return MoodleModuleDTO(
                id: modID,
                url: resolvedURL,
                name: name,
                instance: nil,
                description: formattedDescription,
                visible: 1,
                uservisible: true,
                modicon: nil,
                modname: modType,
                modplural: nil,
                completion: nil,
                completiondata: nil,
                contents: synthesizedContents
            )
        }
    }

    private static func firstMeaningfulHref(in html: String, baseURL: URL) -> String? {
        let pattern = #"<a\b[^>]*href=["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        for match in matches where match.numberOfRanges >= 2 {
            let candidate = RichTextLinkFormatter.decodeHTMLEntities(nsHTML.substring(with: match.range(at: 1)))
            if let resolved = RichTextLinkFormatter.resolveMeaningfulURL(candidate, baseURL: baseURL) {
                return resolved.absoluteString
            }
        }
        return nil
    }

    private static func extractModuleDescriptionHTML(from inner: String, modType: String) -> String? {
        let classPatterns = [
            "contentafterlink",
            "activity-altcontent",
            "contentwithoutlink",
            "activity-description",
            "no-overflow"
        ]

        var primaryBlock: String?
        for classPattern in classPatterns {
            if let captured = RichTextLinkFormatter.extractBalancedDivContent(in: inner, classPattern: classPattern),
               !captured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                primaryBlock = captured
                break
            }
        }

        var extraIframes: [String] = []
        let iframePattern = #"<iframe\b[^>]*>[\s\S]*?</iframe>"#
        if let iframeRegex = try? NSRegularExpression(pattern: iframePattern, options: [.caseInsensitive]) {
            let nsInner = inner as NSString
            let matches = iframeRegex.matches(in: inner, range: NSRange(location: 0, length: nsInner.length))
            for match in matches {
                let tag = nsInner.substring(with: match.range)
                if let existing = primaryBlock, existing.contains(tag) {
                    continue
                }
                extraIframes.append(tag)
            }
        }

        if let primaryBlock {
            if extraIframes.isEmpty {
                return primaryBlock
            }
            return primaryBlock + "\n" + extraIframes.joined(separator: "\n")
        }

        if !extraIframes.isEmpty {
            return modType == "label" ? inner : extraIframes.joined(separator: "\n")
        }

        if modType == "label" {
            return inner
        }
        return nil
    }

    static func extractURLTarget(fromURLModuleHTML html: String, baseURL: URL) -> URL? {
        let sanitized = stripAccessibilityLabels(html)
        if let workaround = RichTextLinkFormatter.extractBalancedDivContent(
            in: sanitized,
            classPattern: "urlworkaround"
        ),
           let href = firstMeaningfulHref(in: workaround, baseURL: baseURL),
           let url = URL(string: href) {
            return url
        }

        if let iframeSrc = firstRegexCapture(
            in: sanitized,
            pattern: #"<iframe\b[^>]*src=["']([^"']+)["']"#
        ),
           let resolved = RichTextLinkFormatter.resolveMeaningfulURL(
            RichTextLinkFormatter.decodeHTMLEntities(iframeSrc),
            baseURL: baseURL
           ) {
            return resolved
        }

        if let mainSection = RichTextLinkFormatter.extractBalancedDivContent(in: sanitized, classPattern: #"\burl\b"#) ??
            firstRegexCapture(in: sanitized, pattern: #"<div[^>]*role=["']main["'][^>]*>([\s\S]*?)</div>"#) {
            let pattern = #"<a\b[^>]*href=["']([^"']+)["']"#
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let nsText = mainSection as NSString
                let matches = regex.matches(in: mainSection, range: NSRange(location: 0, length: nsText.length))
                for match in matches where match.numberOfRanges >= 2 {
                    let rawHref = RichTextLinkFormatter.decodeHTMLEntities(nsText.substring(with: match.range(at: 1)))
                    if let resolved = RichTextLinkFormatter.resolveMeaningfulURL(rawHref, baseURL: baseURL),
                       resolved.host()?.lowercased() != baseURL.host()?.lowercased() || YouTubeURLParser.parse(resolved) != nil {
                        return resolved
                    }
                }
            }
        }

        return nil
    }

    static func parseGradesFromHTML(_ html: String, courseID: Int) -> [MoodleGradeItemDTO] {
        let rowPattern = #"<tr[^>]*>([\s\S]*?)</tr>"#
        guard let rowRegex = try? NSRegularExpression(pattern: rowPattern, options: [.caseInsensitive]) else {
            return []
        }
        let nsHTML = html as NSString
        let rows = rowRegex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        var items: [MoodleGradeItemDTO] = []

        for (index, row) in rows.enumerated() {
            let rowHTML = nsHTML.substring(with: row.range(at: 1))
            guard rowHTML.contains("column-itemname") else { continue }
            let titleHTML = firstRegexCapture(
                in: rowHTML,
                pattern: #"column-itemname[^>]*>([\s\S]*?)</t[dh]>"#
            ) ?? ""
            let itemName = cleanHTML(titleHTML)
            guard !itemName.isEmpty else { continue }

            let gradeHTML = firstRegexCapture(
                in: rowHTML,
                pattern: #"column-grade[^>]*>([\s\S]*?)</td>"#
            ) ?? "—"
            let percentHTML = firstRegexCapture(
                in: rowHTML,
                pattern: #"column-percentage[^>]*>([\s\S]*?)</td>"#
            ) ?? "—"
            let weightHTML = firstRegexCapture(
                in: rowHTML,
                pattern: #"column-weight[^>]*>([\s\S]*?)</td>"#
            ) ?? "—"
            let feedbackHTML = firstRegexCapture(
                in: rowHTML,
                pattern: #"column-feedback[^>]*>([\s\S]*?)</td>"#
            ) ?? ""

            items.append(
                MoodleGradeItemDTO(
                    id: (courseID * 10_000) + index,
                    itemname: itemName,
                    itemtype: "mod",
                    itemmodule: nil,
                    graderaw: nil,
                    grademin: nil,
                    grademax: nil,
                    gradeformatted: cleanHTML(gradeHTML).ifEmpty("—"),
                    percentageformatted: cleanHTML(percentHTML).ifEmpty("—"),
                    weightformatted: cleanHTML(weightHTML).ifEmpty("—"),
                    feedback: cleanHTML(feedbackHTML)
                )
            )
        }
        return items
    }

    static func parseCategoriesFromHTML(_ html: String, siteURL: URL) -> [MoodleCourseCategoryDTO] {
        let sanitizedHTML = stripAccessibilityLabels(html)
        let structured = parseStructuredCategories(from: sanitizedHTML, siteURL: siteURL)
        if !structured.isEmpty {
            return structured
        }
        return parseFallbackCategoryLinks(from: sanitizedHTML, siteURL: siteURL, excludingCategoryID: nil)
    }

    static func parseCategoryDetailFromHTML(
        _ html: String,
        categoryID: Int,
        siteURL: URL
    ) -> MoodleCategoryDetailDTO {
        let sanitizedHTML = stripAccessibilityLabels(html)
        let allSubcategories = parseCategoriesFromHTML(sanitizedHTML, siteURL: siteURL)
            .filter { $0.id != categoryID }

        let subcategories: [MoodleCourseCategoryDTO]
        if let containerHTML = RichTextLinkFormatter.extractBalancedDivContent(
            in: sanitizedHTML,
            classPattern: "subcategories"
        ) {
            let scoped = parseCategoriesFromHTML(containerHTML, siteURL: siteURL)
                .filter { $0.id != categoryID }
            subcategories = scoped.isEmpty ? allSubcategories : scoped
        } else {
            subcategories = allSubcategories
        }

        let coursesContainerHTML = RichTextLinkFormatter.extractBalancedDivContent(
            in: sanitizedHTML,
            classPattern: #"\bcourses\b"#
        ) ?? sanitizedHTML

        let parsedCourses = parseCoursesFromHTML(coursesContainerHTML)
            .filter { $0.id > 1 }
            .map { course in
                let courseURL = siteURL.appending(path: "course/view.php")
                    .appending(queryItems: [URLQueryItem(name: "id", value: String(course.id))])
                    .absoluteString
                return MoodleCategoryCourseDTO(
                    id: course.id,
                    fullName: course.displayname ?? course.fullname,
                    shortName: course.shortname,
                    summary: course.summary,
                    urlString: courseURL
                )
            }

        return MoodleCategoryDetailDTO(
            categoryID: categoryID,
            subcategories: subcategories,
            courses: parsedCourses
        )
    }

    private static func parseStructuredCategories(from html: String, siteURL: URL) -> [MoodleCourseCategoryDTO] {
        // Focus on the course category listing region when present so sidebar/nav links don't pollute the tree.
        let scopedHTML: String
        if let region = RichTextLinkFormatter.extractBalancedDivContent(
            in: html,
            classPattern: "course_category_tree"
        ) {
            scopedHTML = region
        } else if let frontpage = RichTextLinkFormatter.extractBalancedDivContent(
            in: html,
            classPattern: "frontpage-category"
        ) {
            scopedHTML = frontpage
        } else {
            scopedHTML = html
        }

        let pattern = #"<div\b([^>]*\bdata-categoryid=["'](\d+)["'][^>]*)>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }

        let nsHTML = scopedHTML as NSString
        let matches = regex.matches(in: scopedHTML, range: NSRange(location: 0, length: nsHTML.length))
        guard !matches.isEmpty else { return [] }

        var nodes: [MoodleCourseCategoryDTO] = []
        var seenIDs: Set<Int> = []
        // Track the most recent category ID seen at each depth to reconstruct parent relationships.
        var latestIDByDepth: [Int: Int] = [:]

        for (index, match) in matches.enumerated() where match.numberOfRanges >= 3 {
            let attributes = nsHTML.substring(with: match.range(at: 1))
            guard let categoryID = Int(nsHTML.substring(with: match.range(at: 2))),
                  categoryID > 0,
                  seenIDs.insert(categoryID).inserted else {
                continue
            }

            let depthString = firstRegexCapture(in: attributes, pattern: #"data-depth=["'](\d+)["']"#)
            let depth = max(1, Int(depthString ?? "1") ?? 1)

            let bodyStart = match.range.location + match.range.length
            let nextStart = index + 1 < matches.count ? matches[index + 1].range.location : nsHTML.length
            let slice = nsHTML.substring(with: NSRange(location: bodyStart, length: max(0, nextStart - bodyStart)))

            let rawLinkName = firstRegexCapture(
                in: slice,
                pattern: #"<a\b[^>]*href=["'][^"']*categoryid=\#(categoryID)\b[^"']*["'][^>]*>([\s\S]*?)</a>"#
            ) ?? firstRegexCapture(
                in: slice,
                pattern: #"class=["'][^"']*categoryname[^"']*["'][^>]*>([\s\S]*?)</(?:h\d|div|span)>"#
            )

            guard let rawLinkName else { continue }
            let rawCleanName = cleanHTML(rawLinkName)
            let (name, trailingCount) = splitTrailingCount(from: rawCleanName)
            guard !name.isEmpty else { continue }

            let spanCountString = firstRegexCapture(
                in: slice,
                pattern: #"class=["'][^"']*numberofcourse[^"']*["'][^>]*>([\s\S]*?)</span>"#
            ).map { cleanHTML($0) }
            let extractedCount = parseFirstInteger(in: spanCountString) ?? trailingCount ?? 0

            let parentID = depth > 1 ? (latestIDByDepth[depth - 1] ?? 0) : 0
            latestIDByDepth[depth] = categoryID
            for existingDepth in latestIDByDepth.keys where existingDepth > depth {
                latestIDByDepth.removeValue(forKey: existingDepth)
            }

            let categoryURL = siteURL.appending(path: "course/index.php")
                .appending(queryItems: [URLQueryItem(name: "categoryid", value: String(categoryID))])
                .absoluteString

            nodes.append(
                MoodleCourseCategoryDTO(
                    id: categoryID,
                    name: name,
                    parent: parentID,
                    coursecount: extractedCount,
                    description: nil,
                    depth: depth,
                    urlString: categoryURL
                )
            )
        }

        return MoodleCourseCategoryDTO.buildTree(from: nodes)
    }

    private static func parseFallbackCategoryLinks(
        from html: String,
        siteURL: URL,
        excludingCategoryID: Int?
    ) -> [MoodleCourseCategoryDTO] {
        let pattern = #"<a\b[^>]*href=["'][^"']*course/index\.php\?[^"']*categoryid=(\d+)[^"']*["'][^>]*>([\s\S]*?)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }

        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        var seen: Set<Int> = []
        var categories: [MoodleCourseCategoryDTO] = []

        for match in matches where match.numberOfRanges >= 3 {
            guard let categoryID = Int(nsHTML.substring(with: match.range(at: 1))),
                  categoryID > 0,
                  categoryID != excludingCategoryID,
                  seen.insert(categoryID).inserted else {
                continue
            }

            let rawInner = nsHTML.substring(with: match.range(at: 2))
            let (name, trailingCount) = splitTrailingCount(from: cleanHTML(rawInner))
            guard !name.isEmpty, !isNavigationNoise(name) else { continue }

            // Peek briefly after </a> for a sibling `<span class="numberofcourse">(N)</span>`.
            let afterStart = match.range.location + match.range.length
            let afterLength = min(140, max(0, nsHTML.length - afterStart))
            let afterSlice = nsHTML.substring(with: NSRange(location: afterStart, length: afterLength))
            let spanCountString = firstRegexCapture(
                in: afterSlice,
                pattern: #"^\s*<span[^>]*class=["'][^"']*numberofcourse[^"']*["'][^>]*>([\s\S]*?)</span>"#
            ).map { cleanHTML($0) }
            let count = parseFirstInteger(in: spanCountString) ?? trailingCount ?? 0

            let categoryURL = siteURL.appending(path: "course/index.php")
                .appending(queryItems: [URLQueryItem(name: "categoryid", value: String(categoryID))])
                .absoluteString

            categories.append(
                MoodleCourseCategoryDTO(
                    id: categoryID,
                    name: name,
                    parent: 0,
                    coursecount: count,
                    description: nil,
                    depth: 1,
                    urlString: categoryURL
                )
            )
        }

        return categories
    }

    private static func splitTrailingCount(from text: String) -> (name: String, count: Int?) {
        let pattern = #"^(.*?)\s*\((\d+)\)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              match.numberOfRanges >= 3 else {
            return (text, nil)
        }
        let ns = text as NSString
        let name = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        let count = Int(ns.substring(with: match.range(at: 2)))
        return (name.isEmpty ? text : name, count)
    }

    private static func parseFirstInteger(in text: String?) -> Int? {
        guard let text,
              let match = firstRegexCapture(in: text, pattern: #"(\d+)"#) else {
            return nil
        }
        return Int(match)
    }

    private static func isNavigationNoise(_ title: String) -> Bool {
        let lower = title.lowercased()
        return lower == "home" || lower == "site home" || lower == "course"
    }

    private static func stripAccessibilityLabels(_ raw: String) -> String {
        raw.replacingOccurrences(
            of: #"<span[^>]*class="[^"]*(?:accesshide|sr-only)[^"]*"[^>]*>[\s\S]*?</span>"#,
            with: " ",
            options: [.regularExpression, .caseInsensitive]
        )
    }

    private static func firstRegexCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsText = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: nsText.length)),
              match.numberOfRanges >= 2 else {
            return nil
        }
        return nsText.substring(with: match.range(at: 1))
    }

    static func cleanHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension String {
    nonisolated func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}

nonisolated private struct WebEnrolledCoursesResponse: Decodable, Sendable {
    let courses: [WebEnrolledCourseDTO]
}

nonisolated private struct WebEnrolledCourseDTO: Decodable, Sendable {
    let id: Int
    let shortname: String?
    let fullname: String?
    let fullnamedisplay: String?
    let summary: String?
    let startdate: TimeInterval?
    let enddate: TimeInterval?
    let hidden: FlexibleBool?
    let progress: Double?
    let completed: Bool?
    let coursecategory: String?

    var isHidden: Bool {
        hidden?.value ?? false
    }
}

nonisolated private struct FlexibleBool: Decodable, Sendable {
    let value: Bool

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let boolValue = try? container.decode(Bool.self) {
            self.value = boolValue
        } else if let intValue = try? container.decode(Int.self) {
            self.value = intValue != 0
        } else {
            self.value = false
        }
    }
}

nonisolated private struct CourseFormatStateDTO: Decodable, Sendable {
    let section: [CourseFormatSectionDTO]
    let cm: [CourseFormatModuleDTO]
}

nonisolated private struct CourseFormatSectionDTO: Decodable, Sendable {
    let id: Int
    let title: String?
    let number: Int?
    let visible: Bool?
    let cmlist: [Int]?
}

nonisolated private struct CourseFormatModuleDTO: Decodable, Sendable {
    let id: Int
    let name: String?
    let module: String?
    let instance: Int?
    let url: String?
    let visible: Bool?
    let uservisible: Bool?
}

nonisolated private struct WebActionEventsResponse: Decodable, Sendable {
    let events: [WebActionEventDTO]
}

nonisolated private struct WebActionEventDTO: Decodable, Sendable {
    let id: Int
    let name: String
    let description: String?
    let modulename: String?
    let instance: Int?
    let eventtype: String?
    let timesort: TimeInterval?
    let timestart: TimeInterval?
    let url: String?
    let course: WebActionEventCourseDTO?
}

nonisolated private struct WebActionEventCourseDTO: Decodable, Sendable {
    let id: Int
    let fullname: String?
}
