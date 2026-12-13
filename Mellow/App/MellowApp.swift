import AppKit
import SwiftData
import SwiftUI

@MainActor
final class MellowAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MoodleFileDownloadHelper.clearSessionCache()
    }

    func applicationWillTerminate(_ notification: Notification) {
        MoodleFileDownloadHelper.clearSessionCache()
    }
}

@main
struct MellowApp: App {
    @NSApplicationDelegateAdaptor(MellowAppDelegate.self) private var appDelegate
    @State private var appState = AppState()
    @State private var authManager = AuthManager()
    @State private var syncEngine = SyncEngine()
    @State private var appUpdater = AppUpdater()

    private let sharedContainer: ModelContainer = {
        do {
            return try MellowModelContainer.makeSharedContainer()
        } catch {
            fatalError("Could not initialize Mellow SwiftData container: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView(
                appState: appState,
                authManager: authManager,
                syncEngine: syncEngine,
                appUpdater: appUpdater
            )
            .modelContainer(sharedContainer)
        }
        .commands {
            MellowCommands(
                appState: appState,
                authManager: authManager,
                appUpdater: appUpdater
            ) {
                Task {
                    await syncEngine.refreshAll(
                        for: authManager.activeAccount,
                        modelContext: sharedContainer.mainContext
                    )
                }
            }
        }

        Settings {
            SettingsView(
                authManager: authManager,
                appState: appState,
                appUpdater: appUpdater
            )
            .modelContainer(sharedContainer)
        }
    }
}
