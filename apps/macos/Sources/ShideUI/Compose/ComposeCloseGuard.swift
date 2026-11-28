import AppKit

/// Asks before a compose window with changes closes, whichever way it is
/// closed (Esc, Cmd+W, the title bar button).
///
/// It sits in front of SwiftUI's own window delegate and forwards every
/// other delegate message to it.
@MainActor
final class ComposeCloseGuard: NSObject, NSWindowDelegate {
    /// The draft whose state decides.
    private weak var model: ComposeModel?
    /// The guarded window.
    private weak var window: NSWindow?
    /// SwiftUI's delegate, which receives everything else.
    nonisolated(unsafe) private weak var original: NSWindowDelegate?

    /// Put the guard in front of a window's delegate (once per window).
    ///
    /// - Parameters:
    ///   - window: The compose window, or `nil` when the view left it.
    ///   - model: The draft.
    func attach(to window: NSWindow?, model: ComposeModel) {
        self.model = model
        guard let window, window !== self.window else {
            return
        }
        self.window = window
        if window.delegate !== self {
            original = window.delegate
            window.delegate = self
        }
    }

    /// Close the window after the user confirmed discarding.
    func closeAfterConfirmation() {
        window?.performClose(nil)
    }

    /// Allow the close when the draft is untouched, confirmed or sent;
    /// otherwise show the confirmation and refuse.
    ///
    /// - Parameter sender: The window.
    /// - Returns: Whether it may close.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let model, !model.requestClose() {
            return false
        }
        return original?.windowShouldClose?(sender) ?? true
    }

    /// Answer for the selectors this guard or the original delegate handles.
    ///
    /// - Parameter selector: The selector.
    /// - Returns: Whether a delegate handles it.
    override nonisolated func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    /// Send selectors this guard does not implement to the original delegate.
    ///
    /// - Parameter selector: The selector.
    /// - Returns: The original delegate, or `nil` when the guard handles it.
    override nonisolated func forwardingTarget(for selector: Selector!) -> Any? {
        super.responds(to: selector) ? nil : original
    }
}
