import Foundation
import SwiftData

enum MellowModelContainer {
    static let schema = Schema([
        CachedCourse.self,
        CachedSection.self,
        CachedModule.self,
        CachedAssignment.self,
        CachedGradeItem.self,
        CachedCalendarEvent.self
    ])

    static func makeSharedContainer() throws -> ModelContainer {
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    #if DEBUG
    static func makePreviewContainer() -> ModelContainer {
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        do {
            return try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            fatalError("Failed to create preview ModelContainer: \(error)")
        }
    }
    #endif
}
