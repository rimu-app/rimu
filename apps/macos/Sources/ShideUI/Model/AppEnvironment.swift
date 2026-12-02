import AppKit
import ShideCore

/// What the main window model needs from the system for notifications and
/// the dock, injected so tests and `swift run` never touch the real ones.
@MainActor
public struct AppEnvironment {
    /// Where notification and dock preferences are kept.
    public let preferences: PreferenceStore
    /// The dock tile.
    public let dock: DockBadge
    /// Where notifications go.
    public let notifications: NotificationPoster
    /// Whether the app is frontmost.
    public let isAppActive: @MainActor () -> Bool
    /// Bring the app to the front (a notification was clicked).
    public let activateApp: @MainActor () -> Void
    /// Opens the Google sign-in page in the browser.
    public let urlOpener: UrlOpener
    /// The system's search index (Spotlight); `nil` when this process leaves it alone.
    public let systemSearch: SystemSearchIndex?

    /// The clock (new-mail notifications skip mail older than a day).
    public let now: @MainActor () -> Date

    /// Create an environment.
    ///
    /// - Parameters:
    ///   - preferences: Preference store.
    ///   - dock: Dock tile.
    ///   - notifications: Notification poster.
    ///   - isAppActive: Whether the app is frontmost.
    ///   - activateApp: Brings the app forward.
    ///   - urlOpener: Opens the Google sign-in page.
    ///   - systemSearch: The system's search index, or `nil` for none.
    ///   - now: The clock.
    public init(
        preferences: PreferenceStore,
        dock: DockBadge,
        notifications: NotificationPoster,
        isAppActive: @escaping @MainActor () -> Bool,
        activateApp: @escaping @MainActor () -> Void,
        urlOpener: UrlOpener = NoURLOpener(),
        systemSearch: SystemSearchIndex? = nil,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.now = now
        self.urlOpener = urlOpener
        self.systemSearch = systemSearch
        self.preferences = preferences
        self.dock = dock
        self.notifications = notifications
        self.isAppActive = isAppActive
        self.activateApp = activateApp
    }

    /// Nothing real: preferences in memory, no dock, no notifications, no Spotlight (tests).
    public static func inert() -> AppEnvironment {
        AppEnvironment(
            preferences: MemoryPreferences(),
            dock: NoDockBadge(),
            notifications: NoNotifications(),
            isAppActive: { false },
            activateApp: {}
        )
    }

    /// The app's: `UserDefaults`, the dock tile, system notifications when
    /// the process has a bundle (else none), `NSApp` activation, Spotlight
    /// for the packaged app on its own data directory.
    public static func live() -> AppEnvironment {
        AppEnvironment(
            preferences: UserDefaults.standard,
            dock: AppDockBadge(),
            notifications: NotificationPosterFactory.make(),
            isAppActive: { NSApp.isActive },
            activateApp: { NSApp.activate() },
            urlOpener: BrowserURLOpener(),
            systemSearch: SpotlightIndex.makeIfWanted()
        )
    }
}
