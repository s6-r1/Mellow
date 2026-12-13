import Foundation

nonisolated protocol MoodleAPIClientProtocol: Sendable {
    func exchangeQRLoginTokens(
        siteURL: URL,
        qrLoginKey: String,
        userID: Int
    ) async throws -> MoodleQRLoginTokensDTO

    func directLogin(
        siteURL: URL,
        username: String,
        password: String
    ) async throws -> MoodleQRLoginTokensDTO

    func fetchSiteInfo(
        siteURL: URL,
        token: String
    ) async throws -> MoodleSiteInfoDTO

    func fetchUserCourses(
        siteURL: URL,
        token: String,
        userID: Int
    ) async throws -> [MoodleCourseDTO]

    func fetchCourseContents(
        siteURL: URL,
        token: String,
        courseID: Int
    ) async throws -> [MoodleCourseSectionDTO]

    func fetchAssignments(
        siteURL: URL,
        token: String,
        courseIDs: [Int]
    ) async throws -> MoodleAssignmentsResponseDTO

    func fetchGradeItems(
        siteURL: URL,
        token: String,
        courseID: Int,
        userID: Int
    ) async throws -> MoodleGradeReportDTO

    func fetchCalendarEvents(
        siteURL: URL,
        token: String,
        timeStart: TimeInterval,
        timeEnd: TimeInterval
    ) async throws -> MoodleCalendarEventsResponseDTO
}

/// Phase 1 placeholder client that keeps live networking explicitly unconfigured
/// until Phase 2 without introducing any runtime demo or mock data.
actor UnconfiguredMoodleAPIClient: MoodleAPIClientProtocol {
    init() {}

    func exchangeQRLoginTokens(siteURL: URL, qrLoginKey: String, userID: Int) async throws -> MoodleQRLoginTokensDTO {
        throw MoodleAPIError.notImplementedInPhase1
    }

    func directLogin(siteURL: URL, username: String, password: String) async throws -> MoodleQRLoginTokensDTO {
        throw MoodleAPIError.notImplementedInPhase1
    }

    func fetchSiteInfo(siteURL: URL, token: String) async throws -> MoodleSiteInfoDTO {
        throw MoodleAPIError.notImplementedInPhase1
    }

    func fetchUserCourses(siteURL: URL, token: String, userID: Int) async throws -> [MoodleCourseDTO] {
        throw MoodleAPIError.notImplementedInPhase1
    }

    func fetchCourseContents(siteURL: URL, token: String, courseID: Int) async throws -> [MoodleCourseSectionDTO] {
        throw MoodleAPIError.notImplementedInPhase1
    }

    func fetchAssignments(siteURL: URL, token: String, courseIDs: [Int]) async throws -> MoodleAssignmentsResponseDTO {
        throw MoodleAPIError.notImplementedInPhase1
    }

    func fetchGradeItems(siteURL: URL, token: String, courseID: Int, userID: Int) async throws -> MoodleGradeReportDTO {
        throw MoodleAPIError.notImplementedInPhase1
    }

    func fetchCalendarEvents(siteURL: URL, token: String, timeStart: TimeInterval, timeEnd: TimeInterval) async throws -> MoodleCalendarEventsResponseDTO {
        throw MoodleAPIError.notImplementedInPhase1
    }
}
