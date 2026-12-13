import Foundation
import Observation

enum SidebarDestination: Hashable, Sendable {
    case dashboard
    case calendar
    case grades
    case course(Int)
}

@MainActor
@Observable
final class AppState {
    var selectedDestination: SidebarDestination? = .dashboard
    var searchText: String = ""
    var isSearchPresented: Bool = false
    var isOnboardingSheetPresented: Bool = false
    var isUpdateSheetPresented: Bool = false

    func triggerQuickSearch() {
        isSearchPresented = true
    }

    func presentAddAccount() {
        isOnboardingSheetPresented = true
    }

    func presentUpdates() {
        isUpdateSheetPresented = true
    }
}
