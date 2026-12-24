import AppKit
import CoreSpotlight

/// Makes the app a regular foreground app when started with `swift run`
/// (no bundle), quits when its window closes, and lets open drafts save
/// and waiting mail go out before quitting.
public final class RimuAppDelegate: NSObject, NSApplicationDelegate {
    /// The longest a quit waits for drafts to save.
    public static let quitTimeout: Duration = .seconds(3)
    /// Saves drafts, sends waiting mail and stops live updates before quitting; set once the core is open.
    @MainActor public static var prepareForQuit: (@MainActor () async -> Void)?
    /// Opens a result picked in Spotlight, by its identifier; set once the core is open.
    @MainActor public static var openSpotlightItem: (@MainActor (String) -> Void)? {
        didSet { deliverPendingSpotlightItem() }
    }
    /// A result picked before the core was open (the pick launched the app).
    @MainActor private static var pendingSpotlightItem: String?
    /// Opens a compose window for a `mailto:` link; set once the core is open.
    @MainActor public static var openMailtoLink: (@MainActor (MailtoLink) -> Void)? {
        didSet { deliverPendingMailtoLinks() }
    }
    /// Links opened before the core was open (a link launched the app).
    @MainActor private static var pendingMailtoLinks: [MailtoLink] = []
    /// Opens an .eml file in a message window; set once the core is open.
    @MainActor public static var openMessageFile: (@MainActor (URL) -> Void)? {
        didSet { deliverPendingMessageFiles() }
    }
    /// Files opened before the core was open (a file launched the app).
    @MainActor private static var pendingMessageFiles: [URL] = []
    /// Whether a quit is already waiting for `prepareForQuit`.
    @MainActor private var isQuitting: Bool = false
    /// Whether `prepareForQuit` has finished, so the next quit goes through.
    @MainActor private var isReadyToQuit: Bool = false

    /// Delay quitting until open drafts are saved (bounded by `quitTimeout`
    /// inside `prepareForQuit`) and waiting mail is sent, so nothing is lost
    /// or left unsent.
    ///
    /// - Parameter sender: The application.
    /// - Returns: `.terminateLater` while saving, else `.terminateNow`.
    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let prepare = Self.prepareForQuit, !isReadyToQuit else {
            return .terminateNow
        }
        // Cancel this quit, finish the saves on the normal run loop, then quit
        // again. `.terminateLater` is not usable here: while AppKit waits for
        // the reply it runs the run loop in a mode in which main-actor tasks
        // are not serviced, so the saves would never run and quit would hang.
        if !isQuitting {
            isQuitting = true
            Task { @MainActor in
                await prepare()
                self.isReadyToQuit = true
                NSApp.terminate(nil)
            }
        }
        return .terminateCancel
    }

    /// Become a regular app and come to the front, and start keeping
    /// message web views ready (`MessageWebViewPool`), the first of them
    /// built now so that the first message opened does not wait for WebKit
    /// to start.
    ///
    /// - Parameter notification: Unused.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        MessageWebViewPool.shared.start()
        Task { @MainActor in DevSnapshot.runIfRequested() }
        // A snapshot run leaves the folders of the app in daily use alone.
        if ProcessInfo.processInfo.environment["RIMU_SNAPSHOT_DIR"] == nil {
            Task.detached(priority: .utility) { TemporaryFolders.removeLeftBehind() }
        }
    }

    /// A result picked in Spotlight: open its conversation (once the core is open).
    ///
    /// - Parameters:
    ///   - application: The application.
    ///   - userActivity: The activity; only Spotlight's "open this item" is handled.
    ///   - restorationHandler: Unused.
    /// - Returns: `true` when the activity was a picked Spotlight result.
    public func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        MainActor.assumeIsolated { Self.handle(userActivity) }
    }

    /// Route a picked Spotlight result to the app, or keep it until the core is open.
    ///
    /// - Parameter userActivity: The activity.
    /// - Returns: `true` when it was a picked Spotlight result.
    @MainActor
    @discardableResult
    public static func handle(_ userActivity: NSUserActivity) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
            let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String
        else {
            return false
        }
        pendingSpotlightItem = identifier
        deliverPendingSpotlightItem()
        return true
    }

    /// Hand the kept Spotlight result to the app, if it is ready.
    @MainActor
    private static func deliverPendingSpotlightItem() {
        guard let open = openSpotlightItem, let identifier = pendingSpotlightItem else {
            return
        }
        pendingSpotlightItem = nil
        open(identifier)
    }

    /// Take the system's "open this URL" events before SwiftUI sees them.
    /// Left to SwiftUI, a link is also given to the first scene that
    /// accepts external events, which shows that window anew: the main
    /// window faded out and came back behind the compose window, and with
    /// the main scene declining, the next one (Add Account) opened instead.
    ///
    /// - Parameter notification: The launch notification.
    public func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(openURLEvent(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        // "Open these documents" too (Open With, a drop on the Dock icon,
        // `open -a`), for the same reason: SwiftUI would open a scene for them.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(openDocumentsEvent(_:reply:)),
            forEventClass: AEEventClass(kCoreEventClass),
            andEventID: AEEventID(kAEOpenDocuments)
        )
    }

    /// An "open these documents" event from the system: each file opens in
    /// a message window (now, or once the core is open).
    ///
    /// - Parameters:
    ///   - event: The event; its direct object is the file, or a list of files.
    ///   - reply: The reply, left empty.
    @objc private func openDocumentsEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let object = event.paramDescriptor(forKeyword: keyDirectObject) else {
            return
        }
        let urls: [URL] = Self.fileURLs(in: object)
        MainActor.assumeIsolated {
            for url in urls {
                Self.open(url)
            }
        }
    }

    /// The files an "open documents" event names.
    ///
    /// - Parameter object: The event's direct object: one file, or a list.
    /// - Returns: The file URLs, in order.
    static func fileURLs(in object: NSAppleEventDescriptor) -> [URL] {
        if object.descriptorType == typeAEList {
            guard object.numberOfItems > 0 else {
                return []
            }
            return (1...object.numberOfItems).compactMap { object.atIndex($0)?.fileURLValue }
        }
        return object.fileURLValue.map { [$0] } ?? []
    }

    /// An "open this URL" event from the system: a `mailto:` link opens a
    /// compose window; anything else is ignored.
    ///
    /// - Parameters:
    ///   - event: The event; its direct object is the URL's text.
    ///   - reply: The reply, left empty.
    @objc private func openURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: text) else {
            return
        }
        MainActor.assumeIsolated {
            _ = Self.open(url)
        }
    }

    /// URLs handed over through AppKit instead of the events above (kept for
    /// a path that bypasses them): `mailto:` links, as the Mac's
    /// mail app or picked with "Open With", and files. Anything else is ignored.
    ///
    /// - Parameters:
    ///   - application: The application.
    ///   - urls: The URLs.
    public func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls {
                Self.open(url)
            }
        }
    }

    /// Route a URL the system handed over.
    ///
    /// - Parameter url: The URL.
    /// - Returns: `true` when it was a `mailto:` link and a compose window
    ///   opens for it, or a file, which opens in a message window when it
    ///   is a message (now, or once the core is open).
    @MainActor
    @discardableResult
    public static func open(_ url: URL) -> Bool {
        if url.isFileURL {
            pendingMessageFiles.append(url)
            deliverPendingMessageFiles()
            return true
        }
        guard let link = MailtoLink.parse(url) else {
            return false
        }
        open(link)
        return true
    }

    /// Hand the kept files to the app, if it is ready.
    @MainActor
    private static func deliverPendingMessageFiles() {
        guard let open = openMessageFile, !pendingMessageFiles.isEmpty else {
            return
        }
        let files: [URL] = pendingMessageFiles
        pendingMessageFiles = []
        for file in files {
            open(file)
        }
    }

    /// Open a compose window for a link, or keep it until the core is open.
    ///
    /// - Parameter link: The link's content.
    @MainActor
    public static func open(_ link: MailtoLink) {
        pendingMailtoLinks.append(link)
        deliverPendingMailtoLinks()
    }

    /// Hand the kept links to the app, if it is ready.
    @MainActor
    private static func deliverPendingMailtoLinks() {
        guard let open = openMailtoLink, !pendingMailtoLinks.isEmpty else {
            return
        }
        let links: [MailtoLink] = pendingMailtoLinks
        pendingMailtoLinks = []
        for link in links {
            open(link)
        }
    }

    /// Remove the attachments written for Quick Look and Open this session.
    ///
    /// - Parameter notification: Unused.
    public func applicationWillTerminate(_ notification: Notification) {
        AttachmentSession.shared.removeAll()
    }

    /// Quit with the last window, since the app has one window.
    ///
    /// - Parameter sender: The application.
    /// - Returns: `true`.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
