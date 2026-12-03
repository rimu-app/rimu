import AppKit
import SwiftUI

/// Reports the `NSWindow` that hosts a SwiftUI view, for AppKit-level hooks
/// (key monitors, the compose window's close guard).
struct WindowReader: NSViewRepresentable {
    /// Called on the main thread whenever the hosting window changes (`nil` when removed).
    let onWindow: @MainActor (NSWindow?) -> Void

    /// Create the probe view.
    ///
    /// - Parameter context: Unused.
    /// - Returns: An empty view that reports its window.
    func makeNSView(context: Context) -> ProbeView {
        let view: ProbeView = ProbeView()
        view.onWindow = onWindow
        return view
    }

    /// Keep the callback current.
    ///
    /// - Parameters:
    ///   - view: The probe view.
    ///   - context: Unused.
    func updateNSView(_ view: ProbeView, context: Context) {
        view.onWindow = onWindow
    }

    /// An invisible view that reports when it moves to a window.
    final class ProbeView: NSView {
        /// Receives the window.
        var onWindow: (@MainActor (NSWindow?) -> Void)?

        /// Report the new window.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}
