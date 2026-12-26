import Foundation

/// Where this build of Rimu comes from. The two differ where the App Store
/// or its sandbox forbids something: updating itself, and becoming the
/// default mail app.
enum Distribution: CaseIterable, Sendable {
    /// Downloaded from the website; updates itself.
    case download
    /// From the App Store, in the App Sandbox (`RIMU_APP_STORE=1`, see package.sh).
    case appStore

    /// This build's.
    #if APP_STORE
    static let current: Distribution = .appStore
    #else
    static let current: Distribution = .download
    #endif

    /// Whether the app looks for its own updates, and so has the controls for it.
    var updatesItself: Bool {
        switch self {
        case .download: return true
        case .appStore: return false
        }
    }

    /// Whether the system lets the app make itself the default mail app.
    var canBecomeDefaultMailApp: Bool {
        switch self {
        case .download: return true
        case .appStore: return false
        }
    }
}
