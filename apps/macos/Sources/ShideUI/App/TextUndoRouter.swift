import AppKit

/// Decides where ⌘Z and ⇧⌘Z go: to the text being edited, or to the mail
/// actions' undo history.
///
/// While a text view or a field's editor has the keyboard (the compose
/// editor, the address and subject fields, search, Settings fields), undo
/// and redo belong to that text. Otherwise ⌘Z takes back the newest mail
/// action and ⇧⌘Z does nothing (mail actions have no redo).
@MainActor
enum TextUndoRouter {
    /// Where an undo or redo key should go.
    enum Target: Equatable {
        /// The text with the keyboard handles it.
        case text
        /// The mail actions' undo history handles it.
        case mailActions
    }

    /// The target for a first responder.
    ///
    /// - Parameter isEditingText: Whether a text view (including a field
    ///   editor) is the key window's first responder.
    /// - Returns: `.text` while typing, else `.mailActions`.
    nonisolated static func target(isEditingText: Bool) -> Target {
        isEditingText ? .text : .mailActions
    }

    /// Whether a text view has the keyboard in the key window.
    static var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }

    /// Send undo to the text with the keyboard.
    ///
    /// - Returns: Whether a responder took it.
    @discardableResult
    static func undoText() -> Bool {
        NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
    }

    /// Send redo to the text with the keyboard.
    ///
    /// - Returns: Whether a responder took it.
    @discardableResult
    static func redoText() -> Bool {
        NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
    }
}
