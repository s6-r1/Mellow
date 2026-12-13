import SwiftUI

struct MellowCommands: Commands {
    var appState: AppState
    var authManager: AuthManager
    var appUpdater: AppUpdater
    var onRefresh: () -> Void

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if let readyVersion = appUpdater.readyToInstallVersion {
                Button(AppUpdater.restartTitle(forVersion: readyVersion)) {
                    Task {
                        await appUpdater.installReadyUpdate()
                    }
                }
            } else {
                Button("Check for Updates…") {
                    appState.presentUpdates()
                    Task {
                        await appUpdater.checkForUpdates(userInitiated: true)
                    }
                }
            }
        }

        CommandGroup(after: .newItem) {
            Button("Add Moodle Account or Site…") {
                appState.presentAddAccount()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        }

        CommandMenu("Moodle") {
            Button("Refresh Courses & Deadlines") {
                onRefresh()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!authManager.isSignedIn)

            Button("Quick Search") {
                appState.triggerQuickSearch()
            }
            .keyboardShortcut("k", modifiers: .command)
        }
    }
}
