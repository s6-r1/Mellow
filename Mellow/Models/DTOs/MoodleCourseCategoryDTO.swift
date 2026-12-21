import Foundation

nonisolated struct MoodleCourseCategoryDTO: Identifiable, Decodable, Sendable, Hashable {
    let id: Int
    let name: String
    let parent: Int
    let coursecount: Int
    let description: String?
    let depth: Int
    let urlString: String?
    var subcategories: [MoodleCourseCategoryDTO]
    var courses: [MoodleCategoryCourseDTO]

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case parent
        case coursecount
        case description
        case depth
    }

    init(
        id: Int,
        name: String,
        parent: Int = 0,
        coursecount: Int = 0,
        description: String? = nil,
        depth: Int = 1,
        urlString: String? = nil,
        subcategories: [MoodleCourseCategoryDTO] = [],
        courses: [MoodleCategoryCourseDTO] = []
    ) {
        self.id = id
        self.name = name
        self.parent = parent
        self.coursecount = coursecount
        self.description = description
        self.depth = depth
        self.urlString = urlString
        self.subcategories = subcategories
        self.courses = courses
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.parent = try container.decodeIfPresent(Int.self, forKey: .parent) ?? 0
        self.coursecount = try container.decodeIfPresent(Int.self, forKey: .coursecount) ?? 0
        self.description = try container.decodeIfPresent(String.self, forKey: .description)
        self.depth = try container.decodeIfPresent(Int.self, forKey: .depth) ?? 1
        self.urlString = nil
        self.subcategories = []
        self.courses = []
    }

    /// Converts a flat list of Moodle categories (from `core_course_get_categories`) into a nested tree.
    static func buildTree(from flat: [MoodleCourseCategoryDTO]) -> [MoodleCourseCategoryDTO] {
        guard !flat.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: flat.map { ($0.id, $0) })
        var childrenByParent: [Int: [MoodleCourseCategoryDTO]] = [:]
        var roots: [MoodleCourseCategoryDTO] = []

        for category in flat {
            if category.parent == 0 || byID[category.parent] == nil {
                roots.append(category)
            } else {
                childrenByParent[category.parent, default: []].append(category)
            }
        }

        func attachChildren(to node: MoodleCourseCategoryDTO, visited: Set<Int>) -> MoodleCourseCategoryDTO {
            guard !visited.contains(node.id) else { return node }
            var nextVisited = visited
            nextVisited.insert(node.id)
            var copy = node
            let directChildren = childrenByParent[node.id] ?? []
            copy.subcategories = directChildren.map { attachChildren(to: $0, visited: nextVisited) }
            return copy
        }

        return roots.map { attachChildren(to: $0, visited: []) }
    }
}

nonisolated struct MoodleCategoryCourseDTO: Identifiable, Sendable, Hashable {
    let id: Int
    let fullName: String
    let shortName: String
    let summary: String?
    let urlString: String?

    init(
        id: Int,
        fullName: String,
        shortName: String = "",
        summary: String? = nil,
        urlString: String? = nil
    ) {
        self.id = id
        self.fullName = fullName
        self.shortName = shortName
        self.summary = summary
        self.urlString = urlString
    }
}

nonisolated struct MoodleCategoryDetailDTO: Sendable, Hashable {
    let categoryID: Int
    let subcategories: [MoodleCourseCategoryDTO]
    let courses: [MoodleCategoryCourseDTO]
}

nonisolated struct MoodleCoursesByFieldResponseDTO: Decodable, Sendable {
    let courses: [MoodleCourseDTO]
}
