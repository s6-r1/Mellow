#if DEBUG
import Foundation
import SwiftData

@MainActor
enum PreviewFixtures {
    static let primaryAccount = MoodleAccount(
        siteURL: URL(string: "https://moodle.example.edu")!,
        siteName: "University Moodle",
        userID: 1042,
        username: "s.ahmad",
        fullName: "Shreef Ahmad",
        avatarURL: nil,
        lastSyncedAt: .now
    )

    static let secondaryAccount = MoodleAccount(
        siteURL: URL(string: "https://library.example.edu")!,
        siteName: "Digital Library Portal",
        userID: 883,
        username: "s.ahmad",
        fullName: "Shreef Ahmad",
        avatarURL: nil,
        lastSyncedAt: .now.addingTimeInterval(-3600)
    )

    static func populatedContainer() -> ModelContainer {
        let container = MellowModelContainer.makePreviewContainer()
        let context = container.mainContext
        let accountID = primaryAccount.id

        let csCourse = CachedCourse(
            accountID: accountID,
            courseID: 101,
            shortName: "CS304",
            fullName: "Operating Systems & Concurrency",
            displayName: "CS304 — Operating Systems",
            summary: "Processes, threads, scheduling, virtual memory, and distributed synchronization.",
            categoryName: "Computer Science",
            progress: 72,
            isCompleted: false
        )
        let dbCourse = CachedCourse(
            accountID: accountID,
            courseID: 205,
            shortName: "CS312",
            fullName: "Database Management Systems",
            displayName: "CS312 — Database Systems",
            summary: "Relational algebra, query optimization, transactions, and B+ tree indexing.",
            categoryName: "Computer Science",
            progress: 48,
            isCompleted: false
        )

        let ebookCourse = CachedCourse(
            accountID: secondaryAccount.id,
            courseID: 401,
            shortName: "EBOOK-101",
            fullName: "Algorithms Reference Library",
            displayName: "Algorithms Reference Library",
            summary: "Interactive textbooks and downloadable PDF chapters.",
            categoryName: "E-Books",
            progress: 30,
            isCompleted: false
        )

        context.insert(csCourse)
        context.insert(dbCourse)
        context.insert(ebookCourse)

        let week1 = CachedSection(
            accountID: accountID,
            courseID: 101,
            sectionID: 1,
            name: "Week 1: Kernel Architecture & Processes",
            summary: "Introduction to process control blocks and context switching.",
            sectionIndex: 1
        )
        week1.course = csCourse

        let week2 = CachedSection(
            accountID: accountID,
            courseID: 101,
            sectionID: 2,
            name: "Week 2: Deadlocks & Semaphores",
            summary: "Synchronization primitives and banker's algorithm.",
            sectionIndex: 2
        )
        week2.course = csCourse

        context.insert(week1)
        context.insert(week2)

        let pdfModule = CachedModule(
            accountID: accountID,
            courseID: 101,
            sectionID: 1,
            moduleID: 9001,
            name: "Lecture 01 — Process Scheduling Slides",
            moduleType: "resource",
            moduleDescription: "Core scheduling algorithms (FCFS, SJF, Round Robin, MLFQ).",
            fileURLString: "https://moodle.example.edu/pluginfile.php/123/mod_resource/content/1/Lecture01.pdf",
            fileName: "Lecture01.pdf",
            mimeType: "application/pdf",
            fileSize: 1_840_000,
            isCompleted: true,
            sortOrder: 0
        )
        pdfModule.section = week1

        let assignModule = CachedModule(
            accountID: accountID,
            courseID: 101,
            sectionID: 2,
            moduleID: 9002,
            name: "Lab 2: POSIX Mutex & Condition Variables",
            moduleType: "assign",
            moduleDescription: "Implement a bounded producer-consumer queue in C.",
            webURLString: "https://moodle.example.edu/mod/assign/view.php?id=9002",
            isCompleted: false,
            sortOrder: 0
        )
        assignModule.section = week2

        let quizModule = CachedModule(
            accountID: accountID,
            courseID: 101,
            sectionID: 2,
            moduleID: 9003,
            name: "Checkpoint Quiz 1",
            moduleType: "quiz",
            moduleDescription: "Timed 15-minute quiz covering CPU scheduling and IPC.",
            webURLString: "https://moodle.example.edu/mod/quiz/view.php?id=9003",
            isCompleted: false,
            sortOrder: 1
        )
        quizModule.section = week2

        context.insert(pdfModule)
        context.insert(assignModule)
        context.insert(quizModule)

        let upcoming1 = CachedAssignment(
            accountID: accountID,
            assignmentID: 501,
            courseID: 101,
            courseName: "CS304 — Operating Systems",
            name: "Lab 2: POSIX Mutex & Condition Variables",
            introHTML: "<p>Implement a thread-safe bounded buffer queue.</p>",
            dueDate: .now.addingTimeInterval(86_400 * 2),
            submissionStatus: "new",
            gradingStatus: "notgraded"
        )
        let upcoming2 = CachedAssignment(
            accountID: accountID,
            assignmentID: 502,
            courseID: 205,
            courseName: "CS312 — Database Systems",
            name: "Assignment 3: B+ Tree Split Trace",
            introHTML: "<p>Trace insertion and deletion steps for order-4 B+ tree.</p>",
            dueDate: .now.addingTimeInterval(86_400 * 5),
            submissionStatus: "submitted",
            gradingStatus: "graded",
            gradeDisplay: "19.5 / 20"
        )
        context.insert(upcoming1)
        context.insert(upcoming2)

        let grade1 = CachedGradeItem(
            accountID: accountID,
            gradeItemID: 7001,
            courseID: 101,
            courseName: "CS304 — Operating Systems",
            itemName: "Lab 1: System Call Tracer",
            itemType: "mod",
            gradeFormatted: "18.50",
            gradeRaw: 18.5,
            gradeMin: 0,
            gradeMax: 20,
            percentageFormatted: "92.50 %",
            feedback: "Clean error handling and thorough edge-case coverage.",
            weightFormatted: "15.00 %"
        )
        let grade2 = CachedGradeItem(
            accountID: accountID,
            gradeItemID: 7002,
            courseID: 205,
            courseName: "CS312 — Database Systems",
            itemName: "Midterm Exam",
            itemType: "mod",
            gradeFormatted: "27.00",
            gradeRaw: 27.0,
            gradeMin: 0,
            gradeMax: 30,
            percentageFormatted: "90.00 %",
            feedback: "Strong relational algebra proofs.",
            weightFormatted: "30.00 %"
        )
        context.insert(grade1)
        context.insert(grade2)

        return container
    }
}
#endif
