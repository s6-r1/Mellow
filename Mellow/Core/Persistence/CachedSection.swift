import Foundation
import SwiftData

@Model
final class CachedSection {
    @Attribute(.unique) var compositeID: String
    var accountID: String
    var courseID: Int
    var sectionID: Int
    var name: String
    var summary: String
    var sectionIndex: Int
    var isVisible: Bool

    var course: CachedCourse?

    @Relationship(deleteRule: .cascade, inverse: \CachedModule.section)
    var modules: [CachedModule] = []

    init(
        accountID: String,
        courseID: Int,
        sectionID: Int,
        name: String,
        summary: String = "",
        sectionIndex: Int,
        isVisible: Bool = true
    ) {
        self.compositeID = "\(accountID)::\(courseID)::\(sectionID)"
        self.accountID = accountID
        self.courseID = courseID
        self.sectionID = sectionID
        self.name = name
        self.summary = summary
        self.sectionIndex = sectionIndex
        self.isVisible = isVisible
    }
}
