import Foundation
import Testing
@testable import Mellow

struct MoodleResponseDecoderTests {
    private let decoder = MoodleResponseDecoder()

    @Test("Decodes MoodleSiteInfoDTO cleanly")
    func decodesSiteInfo() throws {
        let json = """
        {
            "sitename": "University Moodle",
            "username": "s.ahmad",
            "firstname": "Shreef",
            "lastname": "Ahmad",
            "fullname": "Shreef Ahmad",
            "userid": 1042,
            "siteurl": "https://moodle.example.edu",
            "userpictureurl": "https://moodle.example.edu/theme/image.php/boost/core/1/u/f1"
        }
        """

        let dto = try decoder.decodeREST(MoodleSiteInfoDTO.self, from: Data(json.utf8))
        #expect(dto.sitename == "University Moodle")
        #expect(dto.userid == 1042)
        #expect(dto.username == "s.ahmad")
    }

    @Test("Decodes courses, sections, assignments, grades, and calendar events")
    func decodesCoreEndpoints() throws {
        let coursesJSON = """
        [
            {
                "id": 101,
                "shortname": "CS304",
                "fullname": "Operating Systems",
                "displayname": "CS304 — Operating Systems",
                "summary": "<p>Kernel concepts</p>",
                "progress": 62.5,
                "completed": false,
                "coursecategory": "Computer Science"
            }
        ]
        """
        let courses = try decoder.decodeREST([MoodleCourseDTO].self, from: Data(coursesJSON.utf8))
        #expect(courses.count == 1)
        #expect(courses[0].id == 101)
        #expect(courses[0].progress == 62.5)

        let sectionsJSON = """
        [
            {
                "id": 10,
                "name": "Week 1",
                "section": 1,
                "visible": 1,
                "modules": [
                    {
                        "id": 500,
                        "name": "Lecture 1 Slides",
                        "modname": "resource",
                        "contents": [
                            {
                                "type": "file",
                                "filename": "slides.pdf",
                                "filesize": 102400,
                                "fileurl": "https://moodle.example.edu/webservice/pluginfile.php/10/mod_resource/content/1/slides.pdf",
                                "mimetype": "application/pdf"
                            }
                        ]
                    }
                ]
            }
        ]
        """
        let sections = try decoder.decodeREST([MoodleCourseSectionDTO].self, from: Data(sectionsJSON.utf8))
        #expect(sections.first?.modules.first?.contents?.first?.filename == "slides.pdf")

        let gradesJSON = """
        {
            "usergrades": [
                {
                    "courseid": 101,
                    "userid": 1042,
                    "gradeitems": [
                        {
                            "id": 88,
                            "itemname": "Midterm",
                            "itemtype": "mod",
                            "graderaw": 28.0,
                            "grademin": 0.0,
                            "grademax": 30.0,
                            "gradeformatted": "28.00",
                            "percentageformatted": "93.33 %",
                            "weightformatted": "30.00 %",
                            "feedback": "Well done"
                        }
                    ]
                }
            ]
        }
        """
        let gradeReport = try decoder.decodeREST(MoodleGradeReportDTO.self, from: Data(gradesJSON.utf8))
        #expect(gradeReport.usergrades.first?.gradeitems.first?.gradeformatted == "28.00")
    }

    @Test("Intercepts HTTP 200 Moodle exception JSON before model decoding")
    func interceptsMoodleExceptionBody() {
        let invalidTokenJSON = """
        {
            "exception": "moodle_exception",
            "errorcode": "invalidtoken",
            "message": "Invalid token - token was not found"
        }
        """
        #expect(throws: MoodleAPIError.unauthorized) {
            try decoder.decodeREST([MoodleCourseDTO].self, from: Data(invalidTokenJSON.utf8))
        }

        let genericErrorJSON = """
        {
            "exception": "invalid_parameter_exception",
            "errorcode": "invalidparameter",
            "message": "Invalid parameter value detected"
        }
        """
        #expect(
            throws: MoodleAPIError.moodleException(
                errorCode: "invalidparameter",
                exception: "invalid_parameter_exception",
                message: "Invalid parameter value detected"
            )
        ) {
            try decoder.decodeREST(MoodleSiteInfoDTO.self, from: Data(genericErrorJSON.utf8))
        }
    }

    @Test("Decodes direct login token and intercepts invalidlogin JSON error")
    func decodesDirectLoginAndErrors() throws {
        let validJSON = """
        {
            "token": "ws_token_abc",
            "privatetoken": "priv_xyz"
        }
        """
        let tokens = try decoder.decodeDirectToken(from: Data(validJSON.utf8))
        #expect(tokens.token == "ws_token_abc")
        #expect(tokens.privatetoken == "priv_xyz")

        let errorJSON = """
        {
            "error": "Invalid login, please try again",
            "errorcode": "invalidlogin"
        }
        """
        #expect(
            throws: MoodleAPIError.moodleException(
                errorCode: "invalidlogin",
                exception: "moodle_error",
                message: "Invalid login, please try again"
            )
        ) {
            try decoder.decodeDirectToken(from: Data(errorJSON.utf8))
        }
    }

    @Test("Decodes AJAX QR token envelope and maps expired QR key")
    func decodesAJAXQRTokenEnvelope() throws {
        let validEnvelope = """
        [
            {
                "error": false,
                "data": {
                    "token": "qr_ws_token",
                    "privatetoken": "qr_priv_token"
                }
            }
        ]
        """
        let tokens = try decoder.decodeAJAXEnvelope(MoodleQRLoginTokensDTO.self, from: Data(validEnvelope.utf8))
        #expect(tokens.token == "qr_ws_token")
        #expect(tokens.privatetoken == "qr_priv_token")

        let expiredEnvelope = """
        [
            {
                "error": true,
                "exception": {
                    "errorcode": "qrloginkeyexpired",
                    "message": "QR login key has expired."
                }
            }
        ]
        """
        #expect(throws: MoodleAPIError.qrLoginExpired) {
            try decoder.decodeAJAXEnvelope(MoodleQRLoginTokensDTO.self, from: Data(expiredEnvelope.utf8))
        }
    }

    @Test("CodableHTTPCookie round-trips HTTPCookie properties for web session Keychain storage")
    func roundTripsCodableHTTPCookie() throws {
        let cookie = CodableHTTPCookie(
            name: "MoodleSession",
            value: "abc123session",
            domain: "moodle.example.edu",
            path: "/",
            expiresDate: nil,
            isSecure: true,
            isHTTPOnly: true
        )
        let credentials = KeychainCredentials(
            authKind: .webSession,
            siteURL: URL(string: "https://moodle.example.edu")!,
            token: "",
            privateToken: nil,
            userID: 42,
            cookies: [cookie],
            sesskey: "sess999"
        )

        let encoded = try JSONEncoder().encode(credentials)
        let decoded = try JSONDecoder().decode(KeychainCredentials.self, from: encoded)

        #expect(decoded.authKind == .webSession)
        #expect(decoded.sesskey == "sess999")
        #expect(decoded.cookies?.first?.name == "MoodleSession")
        #expect(decoded.cookies?.first?.toHTTPCookie()?.value == "abc123session")
    }

    @Test("Parses Moodle 4.x nested HTML course links, sections, modules, and grades")
    func parsesWebSessionHTML() throws {
        let coursesHTML = """
        <div class="card dashboard-card">
            <a href="https://moodle.example.edu/course/view.php?id=1" class="aalink">Site Home</a>
            <a href="https://moodle.example.edu/course/view.php?id=245" class="aalink coursename">
                <span class="sr-only">Course name</span>
                <span class="multiline">CS401 — Distributed Systems</span>
            </a>
            <a href="https://moodle.example.edu/grade/report/user/index.php?id=312">SE302 — Software Architecture</a>
        </div>
        """
        let courses = MoodleWebSessionHTMLParser.parseCoursesFromHTML(coursesHTML)
        #expect(courses.count == 2)
        #expect(courses.map(\.id) == [245, 312])
        #expect(courses[0].fullname == "CS401 — Distributed Systems")
        #expect(courses[1].fullname == "SE302 — Software Architecture")

        let sectionHTML = """
        <ul class="topics">
            <li id="section-1" class="section main clearfix">
                <h3 class="sectionname"><span>Week 1 &amp; 2</span></h3>
                <ul class="section img-text">
                    <li class="activity resource modtype_resource" id="module-901">
                        <a class="aalink" href="/mod/resource/view.php?id=901">
                            <span class="instancename">Lecture 01 Slides<span class="accesshide"> File</span></span>
                        </a>
                    </li>
                </ul>
            </li>
        </ul>
        """
        let siteURL = try #require(URL(string: "https://moodle.example.edu"))
        let sections = MoodleWebSessionHTMLParser.parseSectionsFromCourseHTML(sectionHTML, siteURL: siteURL)
        #expect(sections.count == 1)
        #expect(sections[0].name == "Week 1 & 2")
        #expect(sections[0].modules.count == 1)
        #expect(sections[0].modules[0].id == 901)
        #expect(sections[0].modules[0].name == "Lecture 01 Slides")
        #expect(sections[0].modules[0].modname == "resource")
        #expect(sections[0].modules[0].url == "https://moodle.example.edu/mod/resource/view.php?id=901")

        let loginHTML = #"<form action="https://moodle.example.edu/login/index.php" method="post"><input type="password" name="password"></form>"#
        #expect(MoodleWebSessionHTMLParser.isLoginHTML(loginHTML) == true)
        #expect(MoodleWebSessionHTMLParser.isLoginHTML(coursesHTML) == false)
    }

    @Test("Preserves section summaries, nested label hyperlinks, and Phase 3 resource PDF URLs")
    func preservesCourseHyperlinksAndResourceFiles() throws {
        let siteURL = try #require(URL(string: "https://moodle.example.edu"))
        let courseHTML = """
        <ul class="topics">
            <li id="section-1" class="section main clearfix">
                <h3 class="sectionname">Week 1</h3>
                <div class="summarytext">Join <a href="https://t.me/coursegroup">Telegram Group</a></div>
                <ul class="section img-text">
                    <li class="activity label modtype_label" id="module-701">
                        <div class="activity-altcontent">
                            <ul>
                                <li><a href="https://drive.google.com/drive/folders/abc">Lecture Drive</a></li>
                                <li><a href="/mod/url/view.php?id=888">Recorded Video</a></li>
                            </ul>
                        </div>
                    </li>
                    <li class="activity resource modtype_resource" id="module-702">
                        <img src="https://moodle.example.edu/theme/image.php/boost/core/1/f/pdf" />
                        <a class="aalink" href="/mod/resource/view.php?id=702">
                            <span class="instancename">Chapter 1 Slides<span class="accesshide"> File</span></span>
                        </a>
                    </li>
                </ul>
            </li>
        </ul>
        """

        let sections = MoodleWebSessionHTMLParser.parseSectionsFromCourseHTML(courseHTML, siteURL: siteURL)
        #expect(sections.count == 1)
        #expect(sections[0].summary?.contains("[Telegram Group](https://t.me/coursegroup)") == true)
        #expect(sections[0].modules.count == 2)

        let labelMod = sections[0].modules[0]
        #expect(labelMod.modname == "label")
        let labelLinks = RichTextLinkFormatter.extractLinks(from: labelMod.description ?? "")
        #expect(labelLinks.map(\.url.absoluteString) == [
            "https://drive.google.com/drive/folders/abc",
            "https://moodle.example.edu/mod/url/view.php?id=888"
        ])

        let pdfMod = sections[0].modules[1]
        #expect(pdfMod.name == "Chapter 1 Slides")
        #expect(pdfMod.contents?.first?.mimetype == "application/pdf")

        let resourcePageHTML = """
        <div class="resourceworkaround">
            Click <a href="https://moodle.example.edu/pluginfile.php/99/mod_resource/content/1/chapter1.pdf">chapter1.pdf</a> link to view the file.
        </div>
        """
        let extractedFileURL = MoodleFileDownloadHelper.extractDirectPluginFileURL(
            fromResourceHTML: resourcePageHTML,
            baseURL: siteURL
        )
        #expect(extractedFileURL?.absoluteString == "https://moodle.example.edu/pluginfile.php/99/mod_resource/content/1/chapter1.pdf")

        let cacheURL = MoodleFileDownloadHelper.cacheDestinationURL(
            accountID: "moodle.example.edu::1042",
            moduleID: 702,
            fileName: "Chapter 1 Slides",
            mimeType: "application/pdf"
        )
        #expect(cacheURL.lastPathComponent == "702_Chapter 1 Slides.pdf")
    }

    @Test("Parses YouTube URLs and extracts nested Moodle PDF + YouTube iframe embeds")
    func extractsNestedYouTubeEmbedsBelowPDF() throws {
        let watchInfo = YouTubeURLParser.parse(try #require(URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s")))
        let shortInfo = YouTubeURLParser.parse(try #require(URL(string: "https://youtu.be/dQw4w9WgXcQ?si=test")))
        let embedInfo = YouTubeURLParser.parse(try #require(URL(string: "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ?rel=0")))
        let shortsInfo = YouTubeURLParser.parse(try #require(URL(string: "https://www.youtube.com/shorts/dQw4w9WgXcQ")))
        let nonYouTube = YouTubeURLParser.parse(try #require(URL(string: "https://moodle.example.edu/course/view.php?id=10")))

        #expect(watchInfo?.videoID == "dQw4w9WgXcQ")
        #expect(shortInfo?.videoID == "dQw4w9WgXcQ")
        #expect(embedInfo?.embedURL.absoluteString == "https://www.youtube.com/embed/dQw4w9WgXcQ?playsinline=1&rel=0&fs=1")
        #expect(shortsInfo?.watchURL.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        #expect(nonYouTube == nil)

        let siteURL = try #require(URL(string: "https://moodle.example.edu"))
        let courseHTML = """
        <ul class="topics">
            <li id="section-2" class="section main clearfix">
                <h3 class="sectionname">Week 2</h3>
                <div class="summarytext">
                    <div class="no-overflow">
                        <p>Overview</p>
                        <div class="mediaplugin mediaplugin_youtube">
                            <div><iframe src="https://www.youtube.com/embed/AbCdEf12345" title="Section Intro"></iframe></div>
                        </div>
                    </div>
                </div>
                <ul class="section img-text">
                    <li class="activity resource modtype_resource" id="module-810">
                        <img src="https://moodle.example.edu/theme/image.php/boost/core/1/f/pdf" />
                        <a class="aalink" href="/mod/resource/view.php?id=810">
                            <span class="instancename">Wire and Bar Drawing<span class="accesshide"> File</span></span>
                        </a>
                        <div class="contentafterlink">
                            <div class="no-overflow">
                                <p>YouTube Link:</p>
                                <div class="mediaplugin mediaplugin_youtube">
                                    <div>
                                        <iframe src="//www.youtube.com/embed/dQw4w9WgXcQ" title="YouTube video player"></iframe>
                                    </div>
                                </div>
                            </div>
                        </div>
                    </li>
                </ul>
            </li>
        </ul>
        """

        let sections = MoodleWebSessionHTMLParser.parseSectionsFromCourseHTML(courseHTML, siteURL: siteURL)
        #expect(sections.count == 1)

        let summaryLinks = RichTextLinkFormatter.extractLinks(from: sections[0].summary ?? "")
        #expect(summaryLinks.first?.url.absoluteString == "https://www.youtube.com/watch?v=AbCdEf12345")

        let pdfModule = try #require(sections[0].modules.first)
        #expect(pdfModule.name == "Wire and Bar Drawing")
        #expect(pdfModule.contents?.first?.mimetype == "application/pdf")

        let modLinks = RichTextLinkFormatter.extractLinks(from: pdfModule.description ?? "")
        #expect(modLinks.first?.url.absoluteString == "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        #expect(modLinks.first?.title == "YouTube Video")

        let urlWorkaroundHTML = """
        <div role="main">
            <div class="urlworkaround">
                Click <a href="https://youtu.be/dQw4w9WgXcQ">https://youtu.be/dQw4w9WgXcQ</a> link to open resource.
            </div>
        </div>
        """
        let resolvedURL = MoodleWebSessionHTMLParser.extractURLTarget(
            fromURLModuleHTML: urlWorkaroundHTML,
            baseURL: siteURL
        )
        #expect(resolvedURL?.absoluteString == "https://youtu.be/dQw4w9WgXcQ")

        let metaRefreshHTML = """
        <meta http-equiv="refresh" content="0; url=https://moodle.example.edu/pluginfile.php/12/mod_resource/content/2/notes.pdf">
        """
        let extractedMetaURL = MoodleFileDownloadHelper.extractDirectPluginFileURL(
            fromResourceHTML: metaRefreshHTML,
            baseURL: siteURL
        )
        #expect(extractedMetaURL?.absoluteString == "https://moodle.example.edu/pluginfile.php/12/mod_resource/content/2/notes.pdf")

        let embedHTML = """
        <embed src="/pluginfile.php/55/mod_resource/content/1/slides.pdf#view=FitH" type="application/pdf" />
        """
        let extractedEmbedURL = MoodleFileDownloadHelper.extractDirectPluginFileURL(
            fromResourceHTML: embedHTML,
            baseURL: siteURL
        )
        #expect(extractedEmbedURL?.absoluteString == "https://moodle.example.edu/pluginfile.php/55/mod_resource/content/1/slides.pdf#view=FitH")
    }

    @Test("Uses session temporary cache with unescaped filesystem paths and clears on quit")
    func usesEphemeralSessionCacheAndClearsCleanly() throws {
        let sandboxRoot = FileManager.default.temporaryDirectory
            .appending(path: "MellowTestSession_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sandboxRoot) }

        let destinationURL = MoodleFileDownloadHelper.cacheDestinationURL(
            accountID: "moodle.example.edu::35324",
            moduleID: 702,
            fileName: "L11_PME_Benchwork Operations and Measuring Equipment.pdf",
            mimeType: "application/pdf",
            baseDirectory: sandboxRoot
        )

        #expect(destinationURL.path(percentEncoded: false).contains("MellowSessionCache"))
        #expect(!destinationURL.path(percentEncoded: false).contains("%20"))
        #expect(destinationURL.lastPathComponent == "702_L11_PME_Benchwork Operations and Measuring Equipment.pdf")

        let dirURL = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(atPath: dirURL.path(percentEncoded: false), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: destinationURL.path(percentEncoded: false), contents: Data("%PDF-1.4".utf8))
        #expect(FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)))

        MoodleFileDownloadHelper.clearSessionCache(baseDirectory: sandboxRoot)
        #expect(!FileManager.default.fileExists(atPath: destinationURL.path(percentEncoded: false)))
    }

    @Test("Decodes Moodle course categories REST response and builds nested tree")
    func decodesCourseCategoriesAndBuildsTree() throws {
        let json = """
        [
            {"id": 10, "name": "كلية الهندسة", "parent": 0, "coursecount": 0, "depth": 1},
            {"id": 11, "name": "قسم الحاسبات", "parent": 10, "coursecount": 4, "depth": 2},
            {"id": 20, "name": "مقرر قضايا مجتمعية", "parent": 0, "coursecount": 1, "depth": 1}
        ]
        """

        let flat = try decoder.decodeREST([MoodleCourseCategoryDTO].self, from: Data(json.utf8))
        let tree = MoodleCourseCategoryDTO.buildTree(from: flat)

        #expect(tree.count == 2)
        #expect(tree[0].name == "كلية الهندسة")
        #expect(tree[0].subcategories.count == 1)
        #expect(tree[0].subcategories[0].name == "قسم الحاسبات")
        #expect(tree[0].subcategories[0].coursecount == 4)
        #expect(tree[1].name == "مقرر قضايا مجتمعية")
        #expect(tree[1].coursecount == 1)
    }

    @Test("Parses structured and fallback course categories from Moodle HTML")
    func parsesCourseCategoriesFromHTML() {
        let siteURL = URL(string: "https://lms1.mans.edu.eg/moodle2027")!
        let structuredHTML = """
        <div class="course_category_tree clearfix frontpage-category-combo">
            <div class="content">
                <div class="subcategories">
                    <div class="category with_children collapsed" data-categoryid="1" data-depth="1">
                        <div class="info">
                            <h3 class="categoryname">
                                <a href="https://lms1.mans.edu.eg/moodle2027/course/index.php?categoryid=1">كلية الهندسة</a>
                            </h3>
                        </div>
                    </div>
                    <div class="category not_loaded" data-categoryid="2" data-depth="2">
                        <div class="info">
                            <h4 class="categoryname">
                                <a href="https://lms1.mans.edu.eg/moodle2027/course/index.php?categoryid=2">هندسة الحاسبات</a>
                                <span class="numberofcourse"> (3)</span>
                            </h4>
                        </div>
                    </div>
                    <div class="category loaded" data-categoryid="7" data-depth="1">
                        <div class="info">
                            <h3 class="categoryname">
                                <a href="https://lms1.mans.edu.eg/moodle2027/course/index.php?categoryid=7">مقرر قضايا مجتمعية (1)</a>
                            </h3>
                        </div>
                    </div>
                </div>
            </div>
        </div>
        """

        let categories = MoodleWebSessionHTMLParser.parseCategoriesFromHTML(structuredHTML, siteURL: siteURL)
        #expect(categories.count == 2)
        #expect(categories[0].id == 1)
        #expect(categories[0].name == "كلية الهندسة")
        #expect(categories[0].subcategories.count == 1)
        #expect(categories[0].subcategories[0].id == 2)
        #expect(categories[0].subcategories[0].coursecount == 3)
        #expect(categories[1].id == 7)
        #expect(categories[1].name == "مقرر قضايا مجتمعية")
        #expect(categories[1].coursecount == 1)

        let detailHTML = """
        <div class="courses category-browse">
            <div class="coursebox">
                <a href="https://lms1.mans.edu.eg/moodle2027/course/view.php?id=555">قضايا مجتمعية 2027</a>
            </div>
        </div>
        """
        let detail = MoodleWebSessionHTMLParser.parseCategoryDetailFromHTML(detailHTML, categoryID: 7, siteURL: siteURL)
        #expect(detail.courses.count == 1)
        #expect(detail.courses[0].id == 555)
        #expect(detail.courses[0].fullName == "قضايا مجتمعية 2027")
    }
}
