import Foundation
import SwiftData

@Model
final class CachedGradeItem {
    @Attribute(.unique) var compositeID: String
    var accountID: String
    var gradeItemID: Int
    var courseID: Int
    var courseName: String
    var itemName: String
    var itemType: String
    var gradeFormatted: String
    var gradeRaw: Double?
    var gradeMin: Double?
    var gradeMax: Double?
    var percentageFormatted: String
    var feedback: String
    var weightFormatted: String

    init(
        accountID: String,
        gradeItemID: Int,
        courseID: Int,
        courseName: String,
        itemName: String,
        itemType: String = "mod",
        gradeFormatted: String = "—",
        gradeRaw: Double? = nil,
        gradeMin: Double? = nil,
        gradeMax: Double? = nil,
        percentageFormatted: String = "—",
        feedback: String = "",
        weightFormatted: String = "—"
    ) {
        self.compositeID = "\(accountID)::\(courseID)::\(gradeItemID)"
        self.accountID = accountID
        self.gradeItemID = gradeItemID
        self.courseID = courseID
        self.courseName = courseName
        self.itemName = itemName
        self.itemType = itemType
        self.gradeFormatted = gradeFormatted
        self.gradeRaw = gradeRaw
        self.gradeMin = gradeMin
        self.gradeMax = gradeMax
        self.percentageFormatted = percentageFormatted
        self.feedback = feedback
        self.weightFormatted = weightFormatted
    }
}
