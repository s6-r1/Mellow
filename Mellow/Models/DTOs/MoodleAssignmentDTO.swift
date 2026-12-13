import Foundation

nonisolated struct MoodleAssignmentsResponseDTO: Codable, Sendable, Equatable {
    let courses: [MoodleAssignmentCourseDTO]
}

nonisolated struct MoodleAssignmentCourseDTO: Codable, Sendable, Identifiable, Equatable {
    let id: Int
    let fullname: String
    let shortname: String
    let assignments: [MoodleAssignmentDTO]
}

nonisolated struct MoodleAssignmentDTO: Codable, Sendable, Identifiable, Equatable {
    let id: Int
    let cmid: Int?
    let course: Int
    let name: String
    let intro: String?
    let duedate: TimeInterval?
    let allowsubmissionsfromdate: TimeInterval?
    let cutoffdate: TimeInterval?
    let grade: Int?
    let introattachments: [MoodleAssignmentAttachmentDTO]?
}

nonisolated struct MoodleAssignmentAttachmentDTO: Codable, Sendable, Equatable {
    let filename: String
    let filepath: String?
    let filesize: Int?
    let fileurl: String?
    let mimetype: String?
}
