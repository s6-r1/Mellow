import Foundation

actor MoodleAPIClient: MoodleAPIClientProtocol {
    private let session: URLSession
    private let decoder: MoodleResponseDecoder

    init(session: URLSession = .shared, decoder: MoodleResponseDecoder = MoodleResponseDecoder()) {
        self.session = session
        self.decoder = decoder
    }

    func exchangeQRLoginTokens(
        siteURL: URL,
        qrLoginKey: String,
        userID: Int
    ) async throws -> MoodleQRLoginTokensDTO {
        let endpointURL = try MoodleEndpoint.qrLoginTokens.url(baseURL: siteURL)
        var components = URLComponents(url: endpointURL, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "info", value: "tool_mobile_get_tokens_for_qr_login")
        ]
        guard let finalURL = components?.url else {
            throw MoodleAPIError.invalidEndpointURL
        }

        let ajaxRequestPayload: [[String: Any]] = [
            [
                "index": 0,
                "methodname": "tool_mobile_get_tokens_for_qr_login",
                "args": [
                    "qrloginkey": qrLoginKey,
                    "userid": userID
                ]
            ]
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: ajaxRequestPayload)

        var request = URLRequest(url: finalURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = bodyData

        let data = try await perform(request)
        return try decoder.decodeAJAXEnvelope(MoodleQRLoginTokensDTO.self, from: data)
    }

    func directLogin(
        siteURL: URL,
        username: String,
        password: String
    ) async throws -> MoodleQRLoginTokensDTO {
        let endpointURL = try MoodleEndpoint.directLogin.url(baseURL: siteURL)
        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = formEncodedData([
            URLQueryItem(name: "username", value: username),
            URLQueryItem(name: "password", value: password),
            URLQueryItem(name: "service", value: "moodle_mobile_app")
        ])

        let data = try await perform(request)
        return try decoder.decodeDirectToken(from: data)
    }

    func fetchSiteInfo(siteURL: URL, token: String) async throws -> MoodleSiteInfoDTO {
        let data = try await callRESTFunction(
            siteURL: siteURL,
            token: token,
            endpoint: .siteInfo,
            parameters: []
        )
        return try decoder.decodeREST(MoodleSiteInfoDTO.self, from: data)
    }

    func fetchUserCourses(siteURL: URL, token: String, userID: Int) async throws -> [MoodleCourseDTO] {
        let data = try await callRESTFunction(
            siteURL: siteURL,
            token: token,
            endpoint: .userCourses(userID: userID),
            parameters: [
                URLQueryItem(name: "userid", value: String(userID))
            ]
        )
        return try decoder.decodeREST([MoodleCourseDTO].self, from: data)
    }

    func fetchCourseContents(siteURL: URL, token: String, courseID: Int) async throws -> [MoodleCourseSectionDTO] {
        let data = try await callRESTFunction(
            siteURL: siteURL,
            token: token,
            endpoint: .courseContents(courseID: courseID),
            parameters: [
                URLQueryItem(name: "courseid", value: String(courseID))
            ]
        )
        return try decoder.decodeREST([MoodleCourseSectionDTO].self, from: data)
    }

    func fetchAssignments(siteURL: URL, token: String, courseIDs: [Int]) async throws -> MoodleAssignmentsResponseDTO {
        let courseItems = courseIDs.enumerated().map { index, id in
            URLQueryItem(name: "courseids[\(index)]", value: String(id))
        }
        let data = try await callRESTFunction(
            siteURL: siteURL,
            token: token,
            endpoint: .assignments(courseIDs: courseIDs),
            parameters: courseItems
        )
        return try decoder.decodeREST(MoodleAssignmentsResponseDTO.self, from: data)
    }

    func fetchGradeItems(siteURL: URL, token: String, courseID: Int, userID: Int) async throws -> MoodleGradeReportDTO {
        let data = try await callRESTFunction(
            siteURL: siteURL,
            token: token,
            endpoint: .gradeItems(courseID: courseID, userID: userID),
            parameters: [
                URLQueryItem(name: "courseid", value: String(courseID)),
                URLQueryItem(name: "userid", value: String(userID))
            ]
        )
        return try decoder.decodeREST(MoodleGradeReportDTO.self, from: data)
    }

    func fetchCalendarEvents(
        siteURL: URL,
        token: String,
        timeStart: TimeInterval,
        timeEnd: TimeInterval
    ) async throws -> MoodleCalendarEventsResponseDTO {
        let data = try await callRESTFunction(
            siteURL: siteURL,
            token: token,
            endpoint: .calendarEvents(timeStart: timeStart, timeEnd: timeEnd),
            parameters: [
                URLQueryItem(name: "options[timestart]", value: String(Int(timeStart))),
                URLQueryItem(name: "options[timeend]", value: String(Int(timeEnd))),
                URLQueryItem(name: "options[userevents]", value: "1"),
                URLQueryItem(name: "options[siteevents]", value: "1")
            ]
        )
        return try decoder.decodeREST(MoodleCalendarEventsResponseDTO.self, from: data)
    }

    func fetchCourseCategories(
        siteURL: URL,
        token: String
    ) async throws -> [MoodleCourseCategoryDTO] {
        let data = try await callRESTFunction(
            siteURL: siteURL,
            token: token,
            endpoint: .courseCategories,
            parameters: [
                URLQueryItem(name: "addsubcategories", value: "1")
            ]
        )
        let flat = try decoder.decodeREST([MoodleCourseCategoryDTO].self, from: data)
        return MoodleCourseCategoryDTO.buildTree(from: flat)
    }

    func fetchCoursesByCategory(
        siteURL: URL,
        token: String,
        categoryID: Int
    ) async throws -> [MoodleCategoryCourseDTO] {
        let data = try await callRESTFunction(
            siteURL: siteURL,
            token: token,
            endpoint: .coursesByCategory(categoryID: categoryID),
            parameters: [
                URLQueryItem(name: "field", value: "category"),
                URLQueryItem(name: "value", value: String(categoryID))
            ]
        )
        let response = try decoder.decodeREST(MoodleCoursesByFieldResponseDTO.self, from: data)
        return response.courses.map { course in
            MoodleCategoryCourseDTO(
                id: course.id,
                fullName: course.displayname ?? course.fullname,
                shortName: course.shortname,
                summary: course.summary,
                urlString: siteURL.appending(path: "course/view.php")
                    .appending(queryItems: [URLQueryItem(name: "id", value: String(course.id))])
                    .absoluteString
            )
        }
    }

    func fetchAutologinRedirectURL(
        siteURL: URL,
        token: String,
        privateToken: String,
        userID: Int,
        targetURL: URL
    ) async throws -> URL? {
        let data = try await callRESTFunction(
            siteURL: siteURL,
            token: token,
            endpoint: .autologinKey,
            parameters: [
                URLQueryItem(name: "privatetoken", value: privateToken)
            ]
        )
        let dto = try decoder.decodeREST(MoodleAutologinKeyDTO.self, from: data)
        guard !dto.key.isEmpty,
              let baseAutologin = URL(string: dto.autologinurl) else {
            return nil
        }
        var components = URLComponents(url: baseAutologin, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "userid", value: String(userID)),
            URLQueryItem(name: "key", value: dto.key),
            URLQueryItem(name: "urltogo", value: targetURL.absoluteString)
        ]
        return components?.url
    }

    private func callRESTFunction(
        siteURL: URL,
        token: String,
        endpoint: MoodleEndpoint,
        parameters: [URLQueryItem]
    ) async throws -> Data {
        guard let wsFunction = endpoint.wsFunctionName else {
            throw MoodleAPIError.invalidEndpointURL
        }
        let url = try endpoint.url(baseURL: siteURL)

        var allParams = [
            URLQueryItem(name: "wstoken", value: token),
            URLQueryItem(name: "wsfunction", value: wsFunction),
            URLQueryItem(name: "moodlewsrestformat", value: "json")
        ]
        allParams.append(contentsOf: parameters)

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formEncodedData(allParams)

        return try await perform(request)
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw MoodleAPIError.networkUnavailable(error.localizedDescription)
        }

        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw MoodleAPIError.httpError(statusCode: httpResponse.statusCode)
        }

        return data
    }

    private func formEncodedData(_ items: [URLQueryItem]) -> Data? {
        var components = URLComponents()
        components.queryItems = items
        // URLComponents percent-encodes query items cleanly; replace '+' if needed in values.
        let encoded = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") ?? ""
        return Data(encoded.utf8)
    }
}

nonisolated private struct MoodleAutologinKeyDTO: Decodable, Sendable {
    let key: String
    let autologinurl: String
}
