import AppKit

/// The keys the find field takes for itself while it is edited; every other
/// key types into it or belongs to the menus.
enum FindKey: Equatable {
    /// Go to the next match (Return).
    case next
    /// Go to the previous match (`⇧` Return).
    case previous
    /// Close the bar (Esc).
    case close

    /// The key a press stands for.
    ///
    /// - Parameters:
    ///   - characters: The characters the key produced.
    ///   - modifiers: The device-independent modifier flags.
    /// - Returns: The key, or `nil` when the press is none of these.
    static func from(characters: String, modifiers: NSEvent.ModifierFlags) -> FindKey? {
        guard modifiers.isDisjoint(with: [.command, .control, .option]) else {
            return nil
        }
        switch characters {
        case "\r", "\u{3}":
            return modifiers.contains(.shift) ? .previous : .next
        case KeyboardMap.escape:
            return .close
        default:
            // Deliberate fallback: every other key is typed into the field.
            return nil
        }
    }
}
