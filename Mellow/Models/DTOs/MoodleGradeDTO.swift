import Foundation

nonisolated struct MoodleGradeReportDTO: Codable, Sendable, Equatable {
    let usergrades: [MoodleUserGradeDTO]
}

nonisolated struct MoodleUserGradeDTO: Codable, Sendable, Equatable {
    let courseid: Int
    let userid: Int
    let userfullname: String?
    let gradeitems: [MoodleGradeItemDTO]
}

nonisolated struct MoodleGradeItemDTO: Codable, Sendable, Identifiable, Equatable {
    let id: Int
    let itemname: String?
    let itemtype: String?
    let itemmodule: String?
    let graderaw: Double?
    let grademin: Double?
    let grademax: Double?
    let gradeformatted: String?
    let percentageformatted: String?
    let weightformatted: String?
    let feedback: String?
}
