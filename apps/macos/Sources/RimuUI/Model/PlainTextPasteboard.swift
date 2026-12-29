import AppKit

/// Writing text to a clipboard as plain text only, so that it pastes the
/// same everywhere.
@MainActor
enum PlainTextPasteboard {
    /// Replace what a pasteboard holds with a text.
    ///
    /// - Parameters:
    ///   - text: The text.
    ///   - pasteboard: The pasteboard.
    /// - Returns: Whether it holds the text now.
    static func write(_ text: String, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}
