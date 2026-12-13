import Foundation
import SwiftData

@Model
final class CachedAssignment {
    @Attribute(.unique) var compositeID: String
    var accountID: String
    var assignmentID: Int
    var courseID: Int
    var courseName: String
    var name: String
    var introHTML: String
    var dueDate: Date?
    var cutoffDate: Date?
    var submissionStatus: String
    var gradingStatus: String
    var gradeDisplay: String?

    init(
        accountID: String,
        assignmentID: Int,
        courseID: Int,
        courseName: String,
        name: String,
        introHTML: String = "",
        dueDate: Date? = nil,
        cutoffDate: Date? = nil,
        submissionStatus: String = "new",
        gradingStatus: String = "notgraded",
        gradeDisplay: String? = nil
    ) {
        self.compositeID = "\(accountID)::\(assignmentID)"
        self.accountID = accountID
        self.assignmentID = assignmentID
        self.courseID = courseID
        self.courseName = courseName
        self.name = name
        self.introHTML = introHTML
        self.dueDate = dueDate
        self.cutoffDate = cutoffDate
        self.submissionStatus = submissionStatus
        self.gradingStatus = gradingStatus
        self.gradeDisplay = gradeDisplay
    }
}
