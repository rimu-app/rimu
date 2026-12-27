import AppKit

/// Snapshot aid: clicks or drags in the main window with real mouse events,
/// so a snapshot run exercises the gesture end to end and photographs what
/// it shows.
@MainActor
enum MouseSnapshotSample {
    /// The steps a drag is made of between its first and its last point.
    private static let dragSteps: Int = 12

    /// The numbers of a comma-separated value.
    ///
    /// - Parameters:
    ///   - value: The value ("120,640").
    ///   - count: How many there must be.
    /// - Returns: The numbers, or `nil` when it is unset or has another count.
    static func numbers(_ value: String?, count: Int) -> [Double]? {
        let parts: [Double] = (value ?? "").split(separator: ",").compactMap { Double($0) }
        return parts.count == count ? parts : nil
    }

    /// Click at `RIMU_SNAPSHOT_CLICK_AT=<x>,<y>` and drag along
    /// `RIMU_SNAPSHOT_DRAG=<x>,<y>,<x>,<y>`, in points from the window's
    /// top-left corner. The drag stays held for the picture, unless
    /// `RIMU_SNAPSHOT_DROP=1` lets go. It begins after a short wait, so that
    /// rows another snapshot option has just shown are on screen.
    ///
    /// - Parameters:
    ///   - environment: The process environment.
    ///   - window: The main window.
    static func apply(environment: [String: String], to window: NSWindow?) async {
        guard let window else {
            return
        }
        if let click = numbers(environment["RIMU_SNAPSHOT_CLICK_AT"], count: 2) {
            try? await Task.sleep(for: .milliseconds(500))
            let point: CGPoint = CGPoint(x: click[0], y: click[1])
            post(.leftMouseDown, at: point, in: window)
            post(.leftMouseUp, at: point, in: window)
        }
        if let drag = numbers(environment["RIMU_SNAPSHOT_DRAG"], count: 4) {
            try? await Task.sleep(for: .milliseconds(500))
            let start: CGPoint = CGPoint(x: drag[0], y: drag[1])
            let end: CGPoint = CGPoint(x: drag[2], y: drag[3])
            post(.leftMouseDown, at: start, in: window)
            for step in 1...dragSteps {
                try? await Task.sleep(for: .milliseconds(20))
                let part: CGFloat = CGFloat(step) / CGFloat(dragSteps)
                let point: CGPoint = CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
                post(.leftMouseDragged, at: point, in: window)
            }
            if environment["RIMU_SNAPSHOT_DROP"] == "1" {
                try? await Task.sleep(for: .milliseconds(100))
                post(.leftMouseUp, at: end, in: window)
            }
        }
    }

    /// Post a mouse event through the application's queue, as a person's events go.
    ///
    /// - Parameters:
    ///   - type: The event.
    ///   - point: Where, from the window's top-left corner.
    ///   - window: The window.
    private static func post(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) {
        guard let event: NSEvent = NSEvent.mouseEvent(
            with: type, location: CGPoint(x: point.x, y: window.frame.height - point.y), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        else {
            return
        }
        NSApp.postEvent(event, atStart: false)
    }
}
