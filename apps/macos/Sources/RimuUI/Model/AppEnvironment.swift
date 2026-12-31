import AppKit
import RimuCore

/// What the main window model needs from the system for notifications and
/// the dock, injected so tests and `swift run` never touch the real ones.
@MainActor
public struct AppEnvironment {
    /// Where notification and dock preferences are kept.
    public let preferences: PreferenceStore
    /// Whether the app reaches out by itself: syncs, sends, listens for new
    /// mail, fetches the tracker list, the search model and senders' logos, and
    /// indexes in the background. Off in a snapshot run (`snapshot(preferences:)`).
    public let startsServices: Bool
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
    /// Whether heavy background work (indexing for search by meaning) should wait.
    public let power: PowerConditions
    /// Prints messages (nothing, unless the app passes its printer).
    public let printer: MailPrinting
    /// Asks where to save a message (nowhere, unless the app passes the system's save panel).
    public let savePanel: MessageSavePanel
    /// Asks which folder to save attachments into (none, unless the app passes the system's folder picker).
    public let folderPanel: AttachmentFolderPanel
    /// Shows files selected in Finder (nothing, unless the app passes the workspace's).
    public let revealFiles: @MainActor ([URL]) -> Void
    /// Puts text on the clipboard as plain text and returns whether that
    /// worked (nothing is copied, unless the app passes the Mac's clipboard).
    public let copyText: @MainActor (String) -> Bool
    /// Counts what was put on the clipboard, by any app.
    public let clipboardChanges: @MainActor () -> Int

    /// The clock (new-mail notifications skip mail older than a day).
    public let now: @MainActor () -> Date
    /// The full name of the Mac's user (Add Account's Name starts as it); empty when unknown.
    public let userFullName: @MainActor () -> String
    /// Shows the Settings window (on the page the settings model has selected).
    public let openSettings: @MainActor () -> Void
    /// Opens Keychain Access, where the user adds an S/MIME certificate.
    public let openKeychainAccess: @MainActor () -> Void
    /// Brings the main window to the front; it opens again when it was closed.
    public let showMainWindow: @MainActor () -> Void

    /// Create an environment.
    ///
    /// - Parameters:
    ///   - preferences: Preference store.
    ///   - startsServices: Whether the app reaches out by itself (it does, unless given).
    ///   - dock: Dock tile.
    ///   - notifications: Notification poster.
    ///   - isAppActive: Whether the app is frontmost.
    ///   - activateApp: Brings the app forward.
    ///   - urlOpener: Opens the Google sign-in page.
    ///   - systemSearch: The system's search index, or `nil` for none.
    ///   - power: Whether heavy background work should wait (never, unless given).
    ///   - printer: Prints messages (nothing, unless given).
    ///   - savePanel: Asks where to save a message (nowhere, unless given).
    ///   - folderPanel: Asks which folder to save attachments into (none, unless given).
    ///   - revealFiles: Shows files selected in Finder (nothing, unless given).
    ///   - copyText: Puts text on the clipboard; returns whether that worked (nothing, unless given).
    ///   - clipboardChanges: Counts what was put on the clipboard (nothing, unless given).
    ///   - now: The clock.
    ///   - userFullName: The full name of the Mac's user (none, unless given).
    ///   - openSettings: Shows the Settings window (nothing, unless given).
    ///   - openKeychainAccess: Opens Keychain Access (nothing, unless given).
    ///   - showMainWindow: Brings the main window to the front, also a closed one (nothing, unless given).
    public init(
        preferences: PreferenceStore,
        startsServices: Bool = true,
        dock: DockBadge,
        notifications: NotificationPoster,
        isAppActive: @escaping @MainActor () -> Bool,
        activateApp: @escaping @MainActor () -> Void,
        urlOpener: UrlOpener = NoURLOpener(),
        systemSearch: SystemSearchIndex? = nil,
        power: PowerConditions = NoPowerHold(),
        printer: MailPrinting = NoPrinter(),
        savePanel: MessageSavePanel = NoSavePanel(),
        folderPanel: AttachmentFolderPanel = NoFolderPanel(),
        revealFiles: @escaping @MainActor ([URL]) -> Void = { _ in },
        copyText: @escaping @MainActor (String) -> Bool = { _ in true },
        clipboardChanges: @escaping @MainActor () -> Int = { 0 },
        now: @escaping @MainActor () -> Date = { Date() },
        userFullName: @escaping @MainActor () -> String = { "" },
        openSettings: @escaping @MainActor () -> Void = {},
        openKeychainAccess: @escaping @MainActor () -> Void = {},
        showMainWindow: @escaping @MainActor () -> Void = {}
    ) {
        self.now = now
        self.userFullName = userFullName
        self.openSettings = openSettings
        self.openKeychainAccess = openKeychainAccess
        self.showMainWindow = showMainWindow
        self.urlOpener = urlOpener
        self.systemSearch = systemSearch
        self.power = power
        self.printer = printer
        self.savePanel = savePanel
        self.folderPanel = folderPanel
        self.revealFiles = revealFiles
        self.copyText = copyText
        self.clipboardChanges = clipboardChanges
        self.preferences = preferences
        self.startsServices = startsServices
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
    /// for the packaged app on its own data directory, the Mac's power state,
    /// the system's print dialog, the system's save panel and folder picker, Finder, the clipboard,
    /// the full name of the Mac's user.
    public static func live() -> AppEnvironment {
        AppEnvironment(
            preferences: UserDefaults.standard,
            dock: AppDockBadge(),
            notifications: NotificationPosterFactory.make(),
            isAppActive: { NSApp.isActive },
            activateApp: { NSApp.activate() },
            urlOpener: BrowserURLOpener(),
            systemSearch: SpotlightIndex.makeIfWanted(),
            power: SystemPowerConditions(),
            printer: WebMessagePrinter(destination: .dialog),
            savePanel: SystemSavePanel(),
            folderPanel: SystemFolderPanel(),
            revealFiles: { NSWorkspace.shared.activateFileViewerSelecting($0) },
            copyText: { PlainTextPasteboard.write($0, to: .general) },
            clipboardChanges: { NSPasteboard.general.changeCount },
            userFullName: { NSFullUserName() },
            openSettings: { SettingsOpener.open() },
            openKeychainAccess: { KeychainAccessApp.open() },
            showMainWindow: { WindowHandover.bringForward(RootView.sceneID) }
        )
    }
    /// A snapshot run's: the given preferences instead of the user's, no
    /// service that reaches out, no notifications, no Spotlight, no
    /// clipboard and no browser; the rest as in the app, so its windows look the same.
    ///
    /// - Parameter preferences: Preferences of the run's own.
    /// - Returns: The environment.
    public static func snapshot(preferences: PreferenceStore) -> AppEnvironment {
        AppEnvironment(
            preferences: preferences,
            startsServices: false,
            dock: NoDockBadge(),
            notifications: NoNotifications(),
            isAppActive: { NSApp.isActive },
            activateApp: { NSApp.activate() },
            power: SystemPowerConditions(),
            printer: WebMessagePrinter(destination: DevSnapshot.printDestination() ?? .dialog),
            savePanel: SystemSavePanel(),
            folderPanel: SystemFolderPanel(),
            openSettings: { SettingsOpener.open() }
        )
    }
}
