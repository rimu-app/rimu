import AppKit

/// Tells the keys of an input method apart from the app's own.
enum InputMethodKeys {
    /// Whether a key press belongs to an input method: one is composing in the
    /// text with the keyboard, and Command is not held. Esc, Return, Tab and
    /// the arrows then choose, accept or cancel what it offers.
    ///
    /// The app reads keys before the text does, so it has to leave these alone.
    ///
    /// - Parameters:
    ///   - event: The key press.
    ///   - window: The window it is for.
    /// - Returns: `true` to hand the press on untouched.
    @MainActor
    static func own(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard !event.modifierFlags.contains(.command), let text = window.firstResponder as? NSTextView else {
            return false
        }
        return text.hasMarkedText()
    }
}
