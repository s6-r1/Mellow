import Foundation
import SwiftData

@Model
final class CachedCalendarEvent {
    @Attribute(.unique) var compositeID: String
    var accountID: String
    var eventID: Int
    var courseID: Int?
    var name: String
    var eventDescription: String
    var moduleName: String?
    var eventType: String?
    var startDate: Date
    var durationSeconds: TimeInterval
    var webURLString: String?

    init(
        accountID: String,
        eventID: Int,
        courseID: Int? = nil,
        name: String,
        eventDescription: String = "",
        moduleName: String? = nil,
        eventType: String? = nil,
        startDate: Date,
        durationSeconds: TimeInterval = 0,
        webURLString: String? = nil
    ) {
        self.compositeID = "\(accountID)::\(eventID)"
        self.accountID = accountID
        self.eventID = eventID
        self.courseID = courseID
        self.name = name
        self.eventDescription = eventDescription
        self.moduleName = moduleName
        self.eventType = eventType
        self.startDate = startDate
        self.durationSeconds = durationSeconds
        self.webURLString = webURLString
    }
}
