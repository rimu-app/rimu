import AppKit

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

    /// Create an environment.
    ///
    /// - Parameters:
    ///   - preferences: Preference store.
    ///   - dock: Dock tile.
    ///   - notifications: Notification poster.
    ///   - isAppActive: Whether the app is frontmost.
    ///   - activateApp: Brings the app forward.
    public init(
        preferences: PreferenceStore,
        dock: DockBadge,
        notifications: NotificationPoster,
        isAppActive: @escaping @MainActor () -> Bool,
        activateApp: @escaping @MainActor () -> Void
    ) {
        self.preferences = preferences
        self.dock = dock
        self.notifications = notifications
        self.isAppActive = isAppActive
        self.activateApp = activateApp
    }

    /// Nothing real: preferences in memory, no dock, no notifications (tests).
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
    /// the process has a bundle (else none), `NSApp` activation.
    public static func live() -> AppEnvironment {
        AppEnvironment(
            preferences: UserDefaults.standard,
            dock: AppDockBadge(),
            notifications: NotificationPosterFactory.make(),
            isAppActive: { NSApp.isActive },
            activateApp: { NSApp.activate() }
        )
    }
}
