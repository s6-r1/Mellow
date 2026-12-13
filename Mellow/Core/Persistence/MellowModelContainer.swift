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
        migrateLegacySandboxStoreIfNeeded()
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private static func migrateLegacySandboxStoreIfNeeded() {
        let fm = FileManager.default
        guard let appSupport = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else {
            return
        }

        let destinationStore = appSupport.appendingPathComponent("default.store")
        guard !fm.fileExists(atPath: destinationStore.path) else { return }

        let legacySupport = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/sa.Mellow/Data/Library/Application Support", isDirectory: true)
        let legacyStore = legacySupport.appendingPathComponent("default.store")
        guard fm.fileExists(atPath: legacyStore.path) else { return }

        for suffix in ["", "-shm", "-wal"] {
            let src = legacySupport.appendingPathComponent("default.store\(suffix)")
            let dst = appSupport.appendingPathComponent("default.store\(suffix)")
            if fm.fileExists(atPath: src.path), !fm.fileExists(atPath: dst.path) {
                try? fm.copyItem(at: src, to: dst)
            }
        }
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
