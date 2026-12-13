import Foundation

nonisolated struct MoodleCalendarEventsResponseDTO: Codable, Sendable, Equatable {
    let events: [MoodleCalendarEventDTO]
}

nonisolated struct MoodleCalendarEventDTO: Codable, Sendable, Identifiable, Equatable {
    let id: Int
    let name: String
    let description: String?
    let courseid: Int?
    let modulename: String?
    let instance: Int?
    let eventtype: String?
    let timestart: TimeInterval
    let timeduration: TimeInterval?
    let url: String?
}
