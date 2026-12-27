import AppKit

/// Holds a weak reference to a view's window so the view can close it.
@MainActor
final class WindowHandle {
    /// The window.
    weak var window: NSWindow?

    /// Whether another window is part of this one: a popover or a sheet over
    /// it, also one that macOS shows, or what such a window opened.
    ///
    /// - Parameter other: The other window.
    /// - Returns: `false` for the window itself, and for one that stands alone or belongs to another.
    func owns(_ other: NSWindow) -> Bool {
        guard let window else {
            return false
        }
        var owner: NSWindow? = other.parent ?? other.sheetParent
        while let current = owner, current !== window {
            owner = current.parent ?? current.sheetParent
        }
        return owner != nil
    }

    /// Close the window (a compose window saves its draft on the way out).
    func close() {
        window?.performClose(nil)
    }
}
