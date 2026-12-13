import SwiftUI

struct SettingsView: View {
    var authManager: AuthManager
    var appState: AppState

    var body: some View {
        TabView {
            accountsTab
                .tabItem {
                    Label("Accounts & Sites", systemImage: "person.2.circle")
                }

            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }
        }
        .frame(width: 520, height: 340)
    }

    private var accountsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Saved Moodle Accounts")
                        .font(.headline)
                    Text("Switch between different accounts or university Moodle sites.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add Account…") {
                    appState.presentAddAccount()
                }
                .buttonStyle(.glassProminent)
            }

            if authManager.accounts.isEmpty {
                ContentUnavailableView(
                    "No Saved Accounts",
                    systemImage: "person.crop.circle.badge.plus",
                    description: Text("Add a Moodle site using a QR screenshot, credentials, or SSO.")
                )
            } else {
                List(authManager.accounts) { account in
                    HStack(spacing: 12) {
                        Image(systemName: "building.columns.circle.fill")
                            .font(.title2)
                            .foregroundStyle(account.id == authManager.activeAccountID ? Color.accentColor : Color.secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(account.fullName)
                                    .font(.body.weight(.semibold))
                                if account.id == authManager.activeAccountID {
                                    Text("Active")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                                }
                            }
                            Text("\(account.siteName) • \(account.siteHost)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if account.id != authManager.activeAccountID {
                            Button("Switch") {
                                authManager.switchAccount(to: account.id)
                            }
                            .buttonStyle(.glass)
                        }

                        Button("Sign Out", role: .destructive) {
                            authManager.signOut(accountID: account.id)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
            }
        }
        .padding(20)
    }

    private var generalTab: some View {
        Form {
            Section("Keyboard Shortcuts") {
                LabeledContent("Refresh Courses & Deadlines", value: "⌘R")
                LabeledContent("Quick Course & Resource Search", value: "⌘K")
                LabeledContent("Add Moodle Account or Site", value: "⇧⌘N")
                LabeledContent("Settings", value: "⌘,")
            }

            Section("Storage & Security") {
                LabeledContent("Offline Cache", value: "SwiftData (Per-Account Scoped)")
                LabeledContent("Token Storage", value: "macOS Keychain (Per-Account)")
            }
        }
        .formStyle(.grouped)
        .padding()
    }
}

#if DEBUG
#Preview {
    SettingsView(
        authManager: AuthManager.previewAuthenticated(accounts: [
            PreviewFixtures.primaryAccount,
            PreviewFixtures.secondaryAccount
        ]),
        appState: AppState()
    )
}
#endif
