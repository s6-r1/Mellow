import Foundation

nonisolated struct MoodleSiteInfoDTO: Codable, Sendable, Equatable {
    let sitename: String
    let username: String
    let firstname: String?
    let lastname: String?
    let fullname: String
    let userid: Int
    let siteurl: String
    let userpictureurl: String?
    let release: String?
    let version: String?
    let functions: [MoodleSiteFunctionDTO]?
}

nonisolated struct MoodleSiteFunctionDTO: Codable, Sendable, Equatable {
    let name: String
    let version: String?
}
