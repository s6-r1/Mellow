import Foundation
import Testing
@testable import Mellow

struct AuthPersistenceTests {
    @Test("CodableHTTPCookie.merge updates matching cookies and preserves distinct hosts")
    func mergesCookiesWithoutDroppingOtherHosts() {
        let oldPortalCookie = CodableHTTPCookie(
            name: "ASP.NET_SessionId",
            value: "portal-1",
            domain: "myu.mans.edu.eg"
        )
        let oldMoodleCookie = CodableHTTPCookie(
            name: "MoodleSession",
            value: "old-session",
            domain: "lms1.mans.edu.eg"
        )
        let refreshedMoodleCookie = CodableHTTPCookie(
            name: "MoodleSession",
            value: "new-session",
            domain: "lms1.mans.edu.eg"
        )

        let merged = CodableHTTPCookie.merge(
            existing: [oldPortalCookie, oldMoodleCookie],
            incoming: [refreshedMoodleCookie]
        )

        #expect(merged.count == 2)
        #expect(merged.contains(oldPortalCookie))
        #expect(merged.contains(refreshedMoodleCookie))
        #expect(!merged.contains(oldMoodleCookie))
    }

    @Test("KeychainCredentials decodes legacy JSON and preserves portal metadata across session refreshes")
    func decodesLegacyCredentialsAndPreservesPortalInfo() throws {
        let legacyJSON = """
        {
          "authKind": "webSession",
          "siteURL": "https://lms1.mans.edu.eg/moodle2027",
          "token": "",
          "userID": 35324,
          "cookies": [
            {
              "name": "MoodleSession",
              "value": "v1",
              "domain": "lms1.mans.edu.eg",
              "path": "/",
              "isSecure": true,
              "isHTTPOnly": true
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(KeychainCredentials.self, from: Data(legacyJSON.utf8))
        #expect(decoded.authKind == .webSession)
        #expect(decoded.portalURL == nil)
        #expect(decoded.loginUsername == nil)
        #expect(decoded.cookies?.first?.value == "v1")

        let portalURL = URL(string: "https://myu.mans.edu.eg")!
        let withPortal = KeychainCredentials(
            authKind: .webSession,
            siteURL: decoded.siteURL,
            token: "",
            userID: decoded.userID,
            cookies: decoded.cookies,
            sesskey: nil,
            portalURL: portalURL,
            portalCookies: [
                CodableHTTPCookie(name: "PortalAuth", value: "abc", domain: "myu.mans.edu.eg")
            ],
            loginUsername: "student123",
            loginPassword: "secret"
        )

        let refreshed = withPortal.withUpdatedWebSession(
            cookies: [CodableHTTPCookie(name: "MoodleSession", value: "v2", domain: "lms1.mans.edu.eg")],
            sesskey: "freshSesskey"
        )

        #expect(refreshed.portalURL == portalURL)
        #expect(refreshed.loginUsername == "student123")
        #expect(refreshed.loginPassword == "secret")
        #expect(refreshed.sesskey == "freshSesskey")
        #expect(refreshed.cookies?.contains(where: { $0.name == "MoodleSession" && $0.value == "v2" }) == true)
        #expect(refreshed.portalCookies?.contains(where: { $0.name == "PortalAuth" && $0.value == "abc" }) == true)
    }

    @Test("MoodleAccount decodes legacy JSON without portalURL or loginMethod")
    func decodesLegacyAccount() throws {
        let legacyJSON = """
        {
          "id": "lms1.mans.edu.eg/moodle2027::35324",
          "siteURL": "https://lms1.mans.edu.eg/moodle2027",
          "siteName": "MyU",
          "userID": 35324,
          "username": "portal-user",
          "fullName": "Student Name",
          "authKind": "webSession"
        }
        """

        let account = try JSONDecoder().decode(MoodleAccount.self, from: Data(legacyJSON.utf8))
        #expect(account.id == "lms1.mans.edu.eg/moodle2027::35324")
        #expect(account.authKind == .webSession)
        #expect(account.portalURL == nil)
        #expect(account.loginMethod == nil)
    }

    @MainActor
    @Test("AuthManager saves portal URL, portal cookies, and login info across web-session sign-in")
    func authManagerPersistsWebSessionPortalInfo() async throws {
        let suiteName = "mellow.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = TestInMemoryKeychainStore()
        let manager = AuthManager(
            apiClient: TestStubAPIClient(),
            keychain: keychain,
            userDefaults: defaults
        )

        let portalURL = URL(string: "https://myu.mans.edu.eg/login")!
        let moodleURL = URL(string: "https://lms1.mans.edu.eg/moodle2027")!
        let moodleCookie = CodableHTTPCookie(name: "MoodleSession", value: "ms-123", domain: "lms1.mans.edu.eg")
        let portalCookie = CodableHTTPCookie(name: "PortalSession", value: "ps-456", domain: "myu.mans.edu.eg")

        try await manager.signInWithWebSession(
            siteURL: moodleURL,
            cookies: [moodleCookie],
            portalCookies: [portalCookie, moodleCookie],
            portalURL: portalURL,
            sesskey: "sk-789",
            userID: 35324,
            username: "",
            fullName: "Test Student",
            siteName: "MyU",
            avatarURL: nil,
            loginUsername: "30001011234567",
            loginPassword: "portal-password"
        )

        await manager.savePortalLoginInfo(
            portalURL: portalURL,
            username: "30001011234567",
            password: "portal-password",
            cookies: [portalCookie, moodleCookie]
        )

        #expect(manager.lastPortalURLString == portalURL.absoluteString)
        #expect(manager.activeAccount?.portalURL == portalURL)
        #expect(manager.activeAccount?.loginMethod == .portalWeb)
        #expect(manager.activeAccount?.username == "30001011234567")

        let storedCreds = try await manager.credentials(for: manager.activeAccount!.id)
        #expect(storedCreds.portalURL == portalURL)
        #expect(storedCreds.loginUsername == "30001011234567")
        #expect(storedCreds.loginPassword == "portal-password")
        #expect(storedCreds.portalCookies?.contains(portalCookie) == true)
        #expect(storedCreds.cookies?.contains(moodleCookie) == true)

        let reloadedManager = AuthManager(
            apiClient: TestStubAPIClient(),
            keychain: keychain,
            userDefaults: defaults
        )
        #expect(reloadedManager.lastPortalURLString == portalURL.absoluteString)
        #expect(reloadedManager.activeAccount?.portalURL == portalURL)

        let savedPortal = await reloadedManager.loadSavedPortalLogin(for: ["myu.mans.edu.eg"])
        #expect(savedPortal?.username == "30001011234567")
        #expect(savedPortal?.password == "portal-password")
        #expect(savedPortal?.cookies.contains(portalCookie) == true)
    }

    @MainActor
    @Test("Direct login saves credentials and SyncEngine prepares web quiz session with login and cookies")
    func directLoginPreparesQuizSessionWithSavedCredentialsAndCookies() async throws {
        let suiteName = "mellow.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let keychain = TestInMemoryKeychainStore()
        let apiClient = TestDirectLoginAPIClient()
        let manager = AuthManager(
            apiClient: apiClient,
            keychain: keychain,
            userDefaults: defaults
        )

        await manager.signInDirect(
            siteURLString: "https://moodle.example.edu",
            username: "student1",
            password: "mypassword",
            saveLoginInfo: true
        )

        let account = try #require(manager.activeAccount)
        #expect(account.authKind == .mobileToken)
        #expect(account.loginMethod == .directLogin)

        let savedPortal = await manager.loadSavedPortalLogin(for: ["moodle.example.edu"])
        #expect(savedPortal?.username == "student1")
        #expect(savedPortal?.password == "mypassword")

        let syncEngine = SyncEngine(apiClient: apiClient, keychain: keychain)
        let quizURL = URL(string: "https://moodle.example.edu/mod/quiz/view.php?id=42")!
        let initialSession = try await syncEngine.prepareWebActivitySession(for: quizURL, account: account)
        #expect(initialSession.url == quizURL)
        #expect(initialSession.moodleHost == "moodle.example.edu")
        #expect(initialSession.savedLogin == WebActivitySavedLogin(username: "student1", password: "mypassword"))
        #expect(initialSession.cookies == nil)

        let moodleCookie = CodableHTTPCookie(
            name: "MoodleSession",
            value: "quiz-session-cookie",
            domain: "moodle.example.edu"
        )
        await syncEngine.updateStoredWebCookies([moodleCookie], for: account)

        let refreshedSession = try await syncEngine.prepareWebActivitySession(for: quizURL, account: account)
        #expect(refreshedSession.cookies == [moodleCookie])
        #expect(refreshedSession.savedLogin == WebActivitySavedLogin(username: "student1", password: "mypassword"))
    }
}

private actor TestInMemoryKeychainStore: KeychainStoring {
    private var creds: [String: KeychainCredentials] = [:]
    private var portals: [String: SavedPortalLogin] = [:]

    func saveCredentials(_ credentials: KeychainCredentials, for accountID: String) async throws {
        creds[accountID] = credentials
    }

    func loadCredentials(for accountID: String) async throws -> KeychainCredentials {
        guard let item = creds[accountID] else { throw KeychainError.itemNotFound }
        return item
    }

    func deleteCredentials(for accountID: String) async throws {
        creds.removeValue(forKey: accountID)
    }

    func savePortalLogin(_ login: SavedPortalLogin, for host: String) async throws {
        portals[host.lowercased()] = login
    }

    func loadPortalLogin(for host: String) async throws -> SavedPortalLogin {
        guard let item = portals[host.lowercased()] else { throw KeychainError.itemNotFound }
        return item
    }

    func deletePortalLogin(for host: String) async throws {
        portals.removeValue(forKey: host.lowercased())
    }
}

private actor TestStubAPIClient: MoodleAPIClientProtocol {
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

private actor TestDirectLoginAPIClient: MoodleAPIClientProtocol {
    func exchangeQRLoginTokens(siteURL: URL, qrLoginKey: String, userID: Int) async throws -> MoodleQRLoginTokensDTO {
        throw MoodleAPIError.notImplementedInPhase1
    }

    func directLogin(siteURL: URL, username: String, password: String) async throws -> MoodleQRLoginTokensDTO {
        MoodleQRLoginTokensDTO(token: "test-token", privatetoken: nil)
    }

    func fetchSiteInfo(siteURL: URL, token: String) async throws -> MoodleSiteInfoDTO {
        MoodleSiteInfoDTO(
            sitename: "Example Moodle",
            username: "student1",
            firstname: "Test",
            lastname: "Student",
            fullname: "Test Student",
            userid: 101,
            siteurl: "https://moodle.example.edu",
            userpictureurl: nil,
            release: nil,
            version: nil,
            functions: nil
        )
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
