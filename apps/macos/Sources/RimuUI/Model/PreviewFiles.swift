import AppKit

/// The copies of attachments written only for Quick Look: removes each once
/// Quick Look has let go of it. Copies written for Open are not its business;
/// they stay until the app quits (`AttachmentSession.removeAll`).
///
/// Quick Look says that it closes while its panel is still on screen, and
/// reads the file until the panel has faded out. So a copy is removed a
/// moment later. The panel also has a button that opens the file in another
/// app and closes the panel; nothing tells Rimu that it was pressed. A copy is
/// therefore kept until the app quits when another app came to the front.
@MainActor
final class PreviewFiles {
    /// Where the copies are.
    private let session: AttachmentSession
    /// How long a copy stays after Quick Look let go of it.
    private let delay: Duration
    /// Whether another app may have been given a file since a moment.
    private let mayBeHandedOn: @MainActor (Date) -> Bool
    /// The last preview asked for; closing Quick Look counts as one, for nothing.
    private var request: Int = 0
    /// The window that one was asked for in.
    private var origin: QuickLookHost?
    /// The removals still to come; tests await them.
    private(set) var removals: [URL: Task<Void, Never>] = [:]

    /// Create the keeper of a session's preview copies.
    ///
    /// - Parameters:
    ///   - session: Where the copies are.
    ///   - delay: How long a copy stays after Quick Look let go of it.
    ///   - mayBeHandedOn: Whether another app may have been given a file since a moment.
    init(
        session: AttachmentSession, delay: Duration = .seconds(2),
        mayBeHandedOn: @escaping @MainActor (Date) -> Bool = PreviewFiles.anotherAppCameForward(since:)
    ) {
        self.session = session
        self.delay = delay
        self.mayBeHandedOn = mayBeHandedOn
    }

    /// Begin a preview, or close Quick Look: what was asked for before is no longer wanted.
    ///
    /// - Parameter origin: The window the preview was asked for in; `nil` to close Quick Look.
    /// - Returns: The request, for `isWanted(_:)`.
    @discardableResult
    func begin(from origin: QuickLookHost? = nil) -> Int {
        request += 1
        self.origin = origin
        return request
    }

    /// A window closed: a preview asked for in it is no longer wanted.
    ///
    /// - Parameter host: The window.
    func cancel(from host: QuickLookHost) {
        if origin == host {
            begin()
        }
    }

    /// Whether a preview is still the one to show once its file is written.
    ///
    /// - Parameter request: What `begin()` returned for it.
    /// - Returns: `false` after another preview was asked for, or Quick Look was closed.
    func isWanted(_ request: Int) -> Bool {
        request == self.request
    }

    /// Remove a copy soon, unless another app may have it by then.
    ///
    /// - Parameter file: The copy Quick Look let go of.
    func release(_ file: URL) {
        let released: Date = Date()
        removals[file] = Task { [session, delay, mayBeHandedOn] in
            try? await Task.sleep(for: delay)
            if !mayBeHandedOn(released) {
                await Background.value { session.discard(file) }
            }
            removals[file] = nil
        }
    }

    /// Whether another app is in front, or was started since a moment and is still launching.
    ///
    /// - Parameter moment: The moment.
    /// - Returns: `true` when Quick Look may have opened its file in that app.
    static func anotherAppCameForward(since moment: Date) -> Bool {
        // The app is started just before the panel closes.
        let earliest: Date = moment.addingTimeInterval(-2)
        return !NSApp.isActive
            || NSWorkspace.shared.runningApplications.contains { app in
                app.activationPolicy == .regular && !app.isFinishedLaunching && (app.launchDate ?? .distantPast) > earliest
            }
    }
}
