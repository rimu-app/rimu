import AppKit

/// Keys the open quick-reply box takes while one of its fields is edited.
public enum QuickReplyKey: Equatable, Sendable {
    /// A compose key (Esc, Up, Down, Return, Tab, `⌘Return`), handled as in compose.
    case compose(ComposeKey)
    /// `⌘O`: move the reply into the full compose window.
    case fullEditor

    /// The quick-reply key for a key press. Zen and the preview exist only in
    /// the full editor, so their keys are not taken.
    ///
    /// - Parameters:
    ///   - keyCode: The hardware key code.
    ///   - characters: The characters ignoring modifiers.
    ///   - modifiers: The device-independent modifiers.
    /// - Returns: The key, or `nil` for keys the box leaves to the field.
    public static func from(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) -> QuickReplyKey? {
        let others: NSEvent.ModifierFlags = modifiers.intersection([.control, .option, .shift])
        if modifiers.contains(.command), others.isEmpty, characters?.lowercased() == "o" {
            return .fullEditor
        }
        guard let key: ComposeKey = ComposeKey.from(keyCode: keyCode, characters: characters, modifiers: modifiers) else {
            return nil
        }
        switch key {
        case .escape, .up, .down, .accept, .tab, .send:
            return .compose(key)
        case .toggleZen, .togglePreview:
            return nil
        }
    }
}
