import SwiftUI

struct SettingsView: View {
    var authManager: AuthManager
    var appState: AppState
    var appUpdater: AppUpdater = AppUpdater()

    var body: some View {
        TabView {
            accountsTab
                .tabItem {
                    Label("Accounts & Sites", systemImage: "person.2.circle")
                }

            updatesTab
                .tabItem {
                    Label("Updates", systemImage: "arrow.down.circle")
                }

            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }
        }
        .frame(width: 540, height: 370)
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
                            if let portalHost = account.portalURL?.host() {
                                Text("Portal: \(portalHost) • \(account.loginMethod?.displayName ?? "Web Session")")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        Spacer()

                        Button("Reconnect") {
                            appState.presentReconnect(
                                for: account,
                                fallbackPortalURLString: authManager.lastPortalURLString
                            )
                        }
                        .buttonStyle(.glass)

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

    private var updatesTab: some View {
        @Bindable var bindableUpdater = appUpdater

        return Form {
            Section("Software Update") {
                LabeledContent("Installed Version", value: "\(appUpdater.currentVersionString) (\(appUpdater.currentBuildString))")
                LabeledContent("Update Source", value: "GitHub Releases (\(AppUpdater.owner)/\(AppUpdater.repo))")
                if let lastCheckedAt = appUpdater.lastCheckedAt {
                    LabeledContent(
                        "Last Checked",
                        value: lastCheckedAt.formatted(date: .abbreviated, time: .shortened)
                    )
                }

                Toggle("Automatically check for updates", isOn: $bindableUpdater.automaticallyChecksForUpdates)
                Toggle("Automatically download updates in background", isOn: $bindableUpdater.automaticallyDownloadsUpdates)
            }

            Section("Status") {
                updateStatusRow
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    @ViewBuilder
    private var updateStatusRow: some View {
        switch appUpdater.state {
        case .idle, .upToDate:
            HStack {
                Label("Mellow is up to date.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Spacer()
                Button("Check Now") {
                    Task {
                        await appUpdater.checkForUpdates(userInitiated: true)
                    }
                }
                .buttonStyle(.glass)
            }

        case .checking:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking GitHub Releases…")
                    .foregroundStyle(.secondary)
            }

        case .available(let release):
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mellow \(release.displayVersion) is available")
                        .font(.body.weight(.semibold))
                    Text(release.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Details…") {
                    appState.presentUpdates()
                }
                .buttonStyle(.glass)
                Button("Download") {
                    Task {
                        await appUpdater.downloadUpdate(release)
                    }
                }
                .buttonStyle(.glassProminent)
            }

        case .downloading(let release, let progress, _, _):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Downloading Mellow \(release.displayVersion)…")
                    Spacer()
                    Button("Cancel") {
                        appUpdater.cancelDownload()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
                ProgressView(value: progress)
            }

        case .readyToInstall(let release, _):
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mellow \(release.displayVersion) ready to install")
                        .font(.body.weight(.semibold))
                    Text("Verified release disk image downloaded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(AppUpdater.restartTitle(forVersion: release.displayVersion)) {
                    Task {
                        await appUpdater.installReadyUpdate()
                    }
                }
                .buttonStyle(.glassProminent)
            }

        case .installing(let release):
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing Mellow \(release.displayVersion) and relaunching…")
                    .foregroundStyle(.secondary)
            }

        case .failed(let message):
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Update check failed", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Button("Retry") {
                    Task {
                        await appUpdater.checkForUpdates(userInitiated: true)
                    }
                }
                .buttonStyle(.glass)
            }
        }
    }

    private var generalTab: some View {
        @Bindable var bindableAuth = authManager

        return Form {
            Section("Keyboard Shortcuts") {
                LabeledContent("Refresh Courses & Deadlines", value: "⌘R")
                LabeledContent("Quick Course & Resource Search", value: "⌘K")
                LabeledContent("Add Moodle Account or Site", value: "⇧⌘N")
                LabeledContent("Settings", value: "⌘,")
            }

            Section("Storage & Security") {
                Toggle("Save portal URL, cookies, and login info in Keychain", isOn: $bindableAuth.rememberLoginInfo)
                LabeledContent("Offline Cache", value: "SwiftData")
                LabeledContent("Credential Storage", value: "macOS Keychain (Per-Account)")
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
        appState: AppState(),
        appUpdater: AppUpdater()
    )
}
#endif
