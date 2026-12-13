import SwiftUI

struct MellowCommands: Commands {
    var appState: AppState
    var authManager: AuthManager
    var onRefresh: () -> Void

    var body: some Commands {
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
