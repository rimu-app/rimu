import AppKit

/// Keys that select, move, remove and copy the recipients of an address field.
public enum RecipientKey: Equatable, Sendable {
    /// Left: the recipient before; with Shift the ones passed stay selected.
    case previous(extending: Bool)
    /// Right: the recipient after; after the last one the text again.
    case next(extending: Bool)
    /// `⌥↑`: move the selected ones to the field before.
    case moveUp
    /// `⌥↓`: move them to the field after.
    case moveDown
    /// Backspace or Delete: remove them.
    case remove
    /// `⌘C`: copy their addresses.
    case copy

    /// The recipient key for a key press.
    ///
    /// - Parameters:
    ///   - keyCode: The hardware key code.
    ///   - characters: The characters ignoring modifiers.
    ///   - modifiers: The device-independent modifiers.
    /// - Returns: The key, or `nil` for every other key.
    static func from(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) -> RecipientKey? {
        // Arrow keys always carry the keypad and function flags.
        let held: NSEvent.ModifierFlags = modifiers.intersection([.command, .control, .option, .shift])
        switch keyCode {
        case 123 where held.isSubset(of: .shift):
            return .previous(extending: held == .shift)
        case 124 where held.isSubset(of: .shift):
            return .next(extending: held == .shift)
        case 126 where held == .option:
            return .moveUp
        case 125 where held == .option:
            return .moveDown
        case 51 where held.isEmpty, 117 where held.isEmpty:
            return .remove
        default:
            // Deliberate fallback: the keyboard is an open set; only these are recipient keys.
            return held == .command && characters?.lowercased() == "c" ? .copy : nil
        }
    }
}

/// A recipient key with where the caret was when it was pressed.
public struct RecipientKeyPress: Equatable, Sendable {
    /// The key.
    let key: RecipientKey
    /// Whether the caret is before everything typed in the field, with nothing selected there.
    let caretAtStart: Bool

    /// Read a key press of a window whose text has the keyboard.
    ///
    /// - Parameters:
    ///   - event: The key press.
    ///   - window: The window.
    /// - Returns: The press, or `nil` when it is no recipient key.
    @MainActor
    static func from(_ event: NSEvent, in window: NSWindow) -> RecipientKeyPress? {
        guard let editor = window.firstResponder as? NSTextView, !editor.hasMarkedText(),
            let key = RecipientKey.from(
                keyCode: event.keyCode, characters: event.chordCharacters, modifiers: event.modifierFlags)
        else {
            return nil
        }
        return RecipientKeyPress(key: key, caretAtStart: editor.selectedRange() == NSRange(location: 0, length: 0))
    }

    /// A key press.
    ///
    /// - Parameters:
    ///   - key: The key.
    ///   - caretAtStart: Whether the caret is before everything typed.
    init(key: RecipientKey, caretAtStart: Bool) {
        self.key = key
        self.caretAtStart = caretAtStart
    }
}

/// What a recipient key did.
public enum RecipientKeyOutcome: Equatable, Sendable {
    /// Nothing: the key goes on to the text.
    case ignored
    /// The key was used.
    case handled
    /// The selected recipients went to another field, which takes the keyboard.
    case moved(to: AddressField)
}
