import AppKit

/// Snapshot aid for the message list's right-click menu: right-clicks a
/// list row with real mouse events, so a snapshot run exercises the click
/// end to end and photographs the menu it opens.
@MainActor
enum RowMenuSnapshotSample {
    /// A row's centre from the main window's left edge, with the sidebar
    /// (232) and the list (380) at their design widths.
    private static let rowCentreX: CGFloat = 232 + 190
    /// The first row's top from the window's top edge: the toolbar (52), the
    /// list's top padding (4) and one group header (32).
    private static let firstRowTop: CGFloat = 52 + 4 + 32
    /// A row's height.
    private static let rowHeight: CGFloat = 76

    /// Post a right-click on a list row of the main window, if
    /// `RIMU_SNAPSHOT_RIGHT_CLICK=<n>` asks for it (0 is the first row; the
    /// rows are taken to sit under one group header). The events go through
    /// the application's queue, as a person's clicks do, after a short wait
    /// so that rows another snapshot option has just shown are on screen.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - window: The main window.
    static func apply(environment: [String: String], to window: NSWindow?) async {
        guard let index = environment["RIMU_SNAPSHOT_RIGHT_CLICK"].flatMap(Int.init), index >= 0, let window else {
            return
        }
        try? await Task.sleep(for: .milliseconds(500))
        let fromTop: CGFloat = firstRowTop + rowHeight * CGFloat(index) + rowHeight / 2
        let location: CGPoint = CGPoint(x: rowCentreX, y: window.frame.height - fromTop)
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            guard let event: NSEvent = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .rightMouseDown ? 1 : 0)
            else {
                continue
            }
            NSApp.postEvent(event, atStart: false)
        }
    }
}
