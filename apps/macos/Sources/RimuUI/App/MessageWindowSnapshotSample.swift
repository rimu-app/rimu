import AppKit

/// Snapshot aid for message windows: double-clicks the first list row with
/// real mouse events, so a snapshot run exercises the gesture end to end and
/// photographs the window it opens (saved with the other windows).
@MainActor
enum MessageWindowSnapshotSample {
    /// The first row's centre from the main window's left edge, with the
    /// sidebar (232) and the list (380) at their design widths.
    private static let rowCentreX: CGFloat = 232 + 190
    /// The first row's centre from the window's top edge: the toolbar (52),
    /// the list's top padding (4) and half a row (76 / 2).
    private static let rowCentreY: CGFloat = 52 + 4 + 38

    /// Post a double-click on the first list row of the main window, if
    /// `RIMU_SNAPSHOT_DOUBLE_CLICK=1` asks for it. The events go through the
    /// application's queue, as a person's clicks do.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - window: The main window.
    static func apply(environment: [String: String], to window: NSWindow?) {
        guard environment["RIMU_SNAPSHOT_DOUBLE_CLICK"] == "1", let window else {
            return
        }
        let location: CGPoint = CGPoint(x: rowCentreX, y: window.frame.height - rowCentreY)
        for clickCount in [1, 2] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event: NSEvent = NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount,
                    pressure: type == .leftMouseDown ? 1 : 0)
                else {
                    continue
                }
                NSApp.postEvent(event, atStart: false)
            }
        }
    }
}
