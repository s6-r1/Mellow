import Foundation

nonisolated enum MoodleEndpoint: Sendable {
    case directLogin
    case qrLoginTokens
    case ssoLaunch(passport: String, urlScheme: String)
    case siteInfo
    case userCourses(userID: Int)
    case courseContents(courseID: Int)
    case assignments(courseIDs: [Int])
    case gradeItems(courseID: Int, userID: Int)
    case calendarEvents(timeStart: TimeInterval, timeEnd: TimeInterval)
    case courseCategories
    case coursesByCategory(categoryID: Int)
    case autologinKey

    var wsFunctionName: String? {
        switch self {
        case .directLogin, .ssoLaunch:
            return nil
        case .qrLoginTokens:
            return "tool_mobile_get_tokens_for_qr_login"
        case .siteInfo:
            return "core_webservice_get_site_info"
        case .userCourses:
            return "core_enrol_get_users_courses"
        case .courseContents:
            return "core_course_get_contents"
        case .assignments:
            return "mod_assign_get_assignments"
        case .gradeItems:
            return "gradereport_user_get_grade_items"
        case .calendarEvents:
            return "core_calendar_get_calendar_events"
        case .courseCategories:
            return "core_course_get_categories"
        case .coursesByCategory:
            return "core_course_get_courses_by_field"
        case .autologinKey:
            return "tool_mobile_get_autologin_key"
        }
    }

    func url(baseURL: URL) throws -> URL {
        let trimmedBase = Self.normalizeBaseURL(baseURL)
        switch self {
        case .directLogin:
            return trimmedBase.appending(path: "login/token.php")
        case .qrLoginTokens:
            return trimmedBase.appending(path: "lib/ajax/service-nologin.php")
        case .ssoLaunch(let passport, let urlScheme):
            var components = URLComponents(
                url: trimmedBase.appending(path: "admin/tool/mobile/launch.php"),
                resolvingAgainstBaseURL: false
            )
            components?.queryItems = [
                URLQueryItem(name: "service", value: "moodle_mobile_app"),
                URLQueryItem(name: "passport", value: passport),
                URLQueryItem(name: "urlscheme", value: urlScheme)
            ]
            guard let url = components?.url else {
                throw MoodleAPIError.invalidEndpointURL
            }
            return url
        case .siteInfo, .userCourses, .courseContents, .assignments, .gradeItems, .calendarEvents, .courseCategories, .coursesByCategory, .autologinKey:
            return trimmedBase.appending(path: "webservice/rest/server.php")
        }
    }

    static func normalizeBaseURL(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.query = nil
        components.fragment = nil
        while components.path.hasSuffix("/") && components.path.count > 1 {
            components.path.removeLast()
        }
        if components.path == "/" {
            components.path = ""
        }
        return components.url ?? url
    }

    /// Rewrites standard Moodle `pluginfile.php` URLs to `/webservice/pluginfile.php`
    /// and appends `?token=<ws_token>` for authenticated downloads and inline `PDFKit` viewing.
    static func authenticatedFileURL(from rawURL: URL, token: String) -> URL? {
        guard var components = URLComponents(url: rawURL, resolvingAgainstBaseURL: false) else {
            return nil
        }

        if components.path.contains("/pluginfile.php") && !components.path.contains("/webservice/pluginfile.php") {
            components.path = components.path.replacingOccurrences(
                of: "/pluginfile.php",
                with: "/webservice/pluginfile.php"
            )
        }

        var queryItems = components.queryItems ?? []
        queryItems.removeAll { $0.name == "token" }
        queryItems.append(URLQueryItem(name: "token", value: token))
        components.queryItems = queryItems

        return components.url
    }
}
