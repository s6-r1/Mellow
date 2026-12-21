import Foundation
import Observation

enum SidebarDestination: Hashable, Sendable {
    case dashboard
    case categories
    case calendar
    case grades
    case course(Int)
}

struct ReconnectPortalTarget: Identifiable, Sendable {
    let id = UUID()
    let account: MoodleAccount
    let url: URL
}

@MainActor
@Observable
final class AppState {
    var selectedDestination: SidebarDestination? = .dashboard
    var searchText: String = ""
    var isSearchPresented: Bool = false
    var isOnboardingSheetPresented: Bool = false
    var isUpdateSheetPresented: Bool = false
    var reconnectPortalTarget: ReconnectPortalTarget?
    var onboardingInitialAccount: MoodleAccount?

    func triggerQuickSearch() {
        isSearchPresented = true
    }

    func presentAddAccount() {
        onboardingInitialAccount = nil
        isOnboardingSheetPresented = true
    }

    func presentReconnect(for account: MoodleAccount, fallbackPortalURLString: String = "") {
        if account.authKind == .webSession || account.loginMethod == .portalWeb || account.portalURL != nil {
            let trimmedFallback = fallbackPortalURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackURL = trimmedFallback.isEmpty ? nil : URL(string: trimmedFallback)
            let targetURL = account.portalURL ?? fallbackURL ?? account.siteURL
            reconnectPortalTarget = ReconnectPortalTarget(account: account, url: targetURL)
        } else {
            onboardingInitialAccount = account
            isOnboardingSheetPresented = true
        }
    }

    func presentUpdates() {
        isUpdateSheetPresented = true
    }
}
