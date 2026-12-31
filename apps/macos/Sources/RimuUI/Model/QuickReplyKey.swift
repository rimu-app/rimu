import AppKit

/// Keys the open quick-reply box takes while one of its fields is edited.
public enum QuickReplyKey: Equatable, Sendable {
    /// The hardware key code of Backspace.
    static let deleteKeyCode: UInt16 = 51

    /// A compose key (Esc, Up, Down, Return, Tab, `⌘Return`, `⌥⌘E`), handled as in compose.
    case compose(ComposeKey)
    /// `⌘O`: move the reply into the full compose window.
    case fullEditor
    /// Backspace (an empty address input removes the last chip).
    case deleteBackward
    /// A key for the recipients of the address input's field; it comes
    /// before the others, which get it when it does nothing there.
    case recipient(RecipientKeyPress)

    /// The quick-reply key for a key press. Zen and the preview exist only in
    /// the full editor, so their keys are not taken.
    ///
    /// - Parameters:
    ///   - keyCode: The hardware key code.
    ///   - characters: The characters ignoring modifiers.
    ///   - modifiers: The device-independent modifiers.
    ///   - preset: The shortcut preset in use (Gmail unless given).
    /// - Returns: The key, or `nil` for keys the box leaves to the field.
    public static func from(
        keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags, preset: KeymapPreset = .gmail
    ) -> QuickReplyKey? {
        let others: NSEvent.ModifierFlags = modifiers.intersection([.control, .option, .shift])
        if modifiers.contains(.command), others.isEmpty, characters?.lowercased() == "o" {
            return .fullEditor
        }
        if keyCode == Self.deleteKeyCode, modifiers.intersection([.command, .control, .option, .shift]).isEmpty {
            return .deleteBackward
        }
        guard let key: ComposeKey = ComposeKey.from(
            keyCode: keyCode, characters: characters, modifiers: modifiers, preset: preset)
        else {
            return nil
        }
        switch key {
        case .escape, .up, .down, .accept, .tab, .send, .toggleEncryption:
            return .compose(key)
        case .toggleZen, .togglePreview:
            return nil
        }
    }
}
