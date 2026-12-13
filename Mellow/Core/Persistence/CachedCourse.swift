import Foundation
import SwiftData

@Model
final class CachedCourse {
    @Attribute(.unique) var compositeID: String
    var accountID: String
    var courseID: Int
    var shortName: String
    var fullName: String
    var displayName: String
    var summary: String
    var categoryName: String
    var progress: Double?
    var isCompleted: Bool
    var lastSyncedAt: Date

    @Relationship(deleteRule: .cascade, inverse: \CachedSection.course)
    var sections: [CachedSection] = []

    init(
        accountID: String,
        courseID: Int,
        shortName: String,
        fullName: String,
        displayName: String? = nil,
        summary: String = "",
        categoryName: String = "",
        progress: Double? = nil,
        isCompleted: Bool = false,
        lastSyncedAt: Date = .now
    ) {
        self.compositeID = "\(accountID)::\(courseID)"
        self.accountID = accountID
        self.courseID = courseID
        self.shortName = shortName
        self.fullName = fullName
        self.displayName = displayName ?? fullName
        self.summary = summary
        self.categoryName = categoryName
        self.progress = progress
        self.isCompleted = isCompleted
        self.lastSyncedAt = lastSyncedAt
    }
}
