import AppKit

/// Holds a weak reference to a view's window so the view can close it.
@MainActor
final class WindowHandle {
    /// The window.
    weak var window: NSWindow?

    /// Close the window (a compose window saves its draft on the way out).
    func close() {
        window?.performClose(nil)
    }
}
