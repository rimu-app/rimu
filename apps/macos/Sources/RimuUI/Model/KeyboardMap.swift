/// Maps plain key presses to commands (the Gmail set).
///
/// `Cmd+Z` and `Cmd+R` are menu shortcuts and are not handled here. Under a
/// layout without Latin letters the characters are those of the key's
/// position (`ShortcutCharacters`).
public enum KeyboardMap {
    /// The escape character as reported by key events.
    static let escape: String = "\u{1B}"

    /// The command for a key press.
    ///
    /// - Parameters:
    ///   - characters: The characters the key produced (with Shift applied).
    ///   - hasCommandLikeModifier: Whether Command, Control or Option was held;
    ///     such presses are never single-key shortcuts.
    /// - Returns: The command, or `nil` when the key is not a shortcut.
    public static func command(characters: String, hasCommandLikeModifier: Bool) -> MailCommand? {
        guard !hasCommandLikeModifier else {
            return nil
        }
        switch characters {
        case "j": return .next
        case "k": return .previous
        case "e": return .archive
        case "#": return .trash
        case "!": return .spam
        case "b": return .snooze
        case "s": return .toggleStar
        case "U": return .markUnread
        case "I": return .markRead
        case "c": return .compose
        case "r": return .reply
        case "a": return .replyAll
        case "f": return .forward
        case "n": return .nextInThread
        case "p": return .previousInThread
        case "N": return .lastInThread
        case "P": return .firstInThread
        case "O": return .openInNewTab
        case "x": return .toggleSelection
        case "J": return .extendSelectionDown
        case "K": return .extendSelectionUp
        case "v": return .move
        case "l": return .label
        case "o": return .openConversation
        case "z": return .undo
        case "/": return .focusSearch
        case escape: return .clearSearch
        default:
            // Deliberate fallback: any other key on the keyboard is not a shortcut.
            return nil
        }
    }
}
