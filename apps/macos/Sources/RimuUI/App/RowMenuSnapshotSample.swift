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

    /// Where the environment asks for a right-click, from the window's
    /// top-left corner: the centre of list row `RIMU_SNAPSHOT_RIGHT_CLICK=<n>`,
    /// else the point `RIMU_SNAPSHOT_RIGHT_CLICK_AT=<x>,<y>` (for rows
    /// outside the list, such as a saved search in the sidebar).
    ///
    /// - Parameter environment: The process environment.
    /// - Returns: The point, or `nil` when no right-click is asked for.
    static func spot(environment: [String: String]) -> CGPoint? {
        if let index = environment["RIMU_SNAPSHOT_RIGHT_CLICK"].flatMap(Int.init), index >= 0 {
            return CGPoint(x: rowCentreX, y: firstRowTop + rowHeight * CGFloat(index) + rowHeight / 2)
        }
        let parts: [Double] = (environment["RIMU_SNAPSHOT_RIGHT_CLICK_AT"] ?? "").split(separator: ",")
            .compactMap { Double($0) }
        return parts.count == 2 ? CGPoint(x: parts[0], y: parts[1]) : nil
    }

    /// Post a right-click on a list row of the main window, if
    /// `RIMU_SNAPSHOT_RIGHT_CLICK=<n>` asks for it (0 is the first row; the
    /// rows are taken to sit under one group header), or at the point
    /// `RIMU_SNAPSHOT_RIGHT_CLICK_AT` gives. The events go through
    /// the application's queue, as a person's clicks do, after a short wait
    /// so that rows another snapshot option has just shown are on screen.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - window: The main window.
    static func apply(environment: [String: String], to window: NSWindow?) async {
        guard let window, let spot = spot(environment: environment) else {
            return
        }
        try? await Task.sleep(for: .milliseconds(500))
        let location: CGPoint = CGPoint(x: spot.x, y: window.frame.height - spot.y)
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
