import AppKit
import SwiftUI

/// Calls back when the mouse goes down in a window outside some areas (a
/// popover and the control that opened it), so a popover drawn inside the
/// window can close on a click away. The click itself still goes through.
@MainActor
final class OutsideClickMonitor {
    /// The window watched.
    weak var window: NSWindow?
    /// The areas that do not count as outside, in the window's SwiftUI
    /// global coordinates (top-left origin).
    var insideFrames: [CGRect] = []
    /// Clicks that do not count as outside wherever they are, if any.
    var ignores: (@MainActor (NSEvent) -> Bool)?
    /// The installed monitor.
    private var monitor: Any?

    /// Start watching.
    ///
    /// - Parameter onOutside: Called for a mouse-down outside every inside area.
    func start(onOutside: @escaping @MainActor () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            // AppKit calls local monitors on the main thread; NSEvent is just not marked Sendable.
            nonisolated(unsafe) let event: NSEvent = event
            MainActor.assumeIsolated {
                guard let self, let window = self.window, event.window === window,
                    let content = window.contentView
                else {
                    return
                }
                let location: CGPoint = event.locationInWindow
                let point: CGPoint = CGPoint(x: location.x, y: content.bounds.height - location.y)
                if !self.insideFrames.contains(where: { $0.contains(point) }), self.ignores?(event) != true {
                    onOutside()
                }
            }
            return event
        }
    }

    /// Stop watching.
    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}
