import Foundation

nonisolated struct MoodleCourseSectionDTO: Codable, Sendable, Identifiable, Equatable {
    let id: Int
    let name: String
    let visible: Int?
    let summary: String?
    let section: Int?
    let uservisible: Bool?
    let modules: [MoodleModuleDTO]
}

nonisolated struct MoodleModuleDTO: Codable, Sendable, Identifiable, Equatable {
    let id: Int
    let url: String?
    let name: String
    let instance: Int?
    let description: String?
    let visible: Int?
    let uservisible: Bool?
    let modicon: String?
    let modname: String
    let modplural: String?
    let completion: Int?
    let completiondata: MoodleModuleCompletionDTO?
    let contents: [MoodleModuleContentDTO]?
}

nonisolated struct MoodleModuleCompletionDTO: Codable, Sendable, Equatable {
    let state: Int
    let timecompleted: TimeInterval?
}

nonisolated struct MoodleModuleContentDTO: Codable, Sendable, Equatable {
    let type: String
    let filename: String
    let filepath: String?
    let filesize: Int?
    let fileurl: String?
    let timecreated: TimeInterval?
    let timemodified: TimeInterval?
    let mimetype: String?
}
