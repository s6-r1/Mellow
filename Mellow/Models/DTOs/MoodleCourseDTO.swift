import Foundation

nonisolated struct MoodleCourseDTO: Codable, Sendable, Identifiable, Equatable {
    let id: Int
    let shortname: String
    let fullname: String
    let displayname: String?
    let summary: String?
    let startdate: TimeInterval?
    let enddate: TimeInterval?
    let visible: Int?
    let progress: Double?
    let completed: Bool?
    let category: Int?
    let coursecategory: String?
}
