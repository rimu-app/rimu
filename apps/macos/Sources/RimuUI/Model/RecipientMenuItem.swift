import Foundation

/// The lines of a recipient's right-click menu; they act on every selected recipient.
enum RecipientMenuItem: Equatable, Hashable {
    /// Move them to another field.
    case move(AddressField)
    /// Copy their addresses.
    case copy
    /// Remove them.
    case remove

    /// The menu of a field's recipients.
    ///
    /// - Parameters:
    ///   - field: Their field.
    ///   - canMove: Whether they can go to another field (not in Zen, which has only To).
    /// - Returns: The other fields in order, then Copy and Remove.
    static func items(for field: AddressField, canMove: Bool) -> [RecipientMenuItem] {
        (canMove ? AddressField.allCases.filter { $0 != field }.map(RecipientMenuItem.move) : []) + [.copy, .remove]
    }

    /// The line's text.
    ///
    /// - Parameter count: How many recipients are selected.
    /// - Returns: The text.
    func title(count: Int) -> String {
        switch self {
        case .move(let field): return "Move to \(field.label)"
        case .copy: return count == 1 ? "Copy Address" : "Copy Addresses"
        case .remove: return "Remove"
        }
    }

    /// The key that does the same.
    ///
    /// - Parameter field: The recipients' field.
    /// - Returns: The keycap's text; `nil` for a field no single key leads to.
    func key(from field: AddressField) -> String? {
        switch self {
        case .move(let target):
            if target == field.next {
                return "⌥ ↓"
            }
            return target == field.previous ? "⌥ ↑" : nil
        case .copy: return "⌘ C"
        case .remove: return "⌫"
        }
    }
}

extension AddressField {
    /// The field's label.
    var label: String {
        switch self {
        case .to: return "To"
        case .cc: return "Cc"
        case .bcc: return "Bcc"
        }
    }

    /// The field under it, if any.
    var next: AddressField? {
        switch self {
        case .to: return .cc
        case .cc: return .bcc
        case .bcc: return nil
        }
    }

    /// The field over it, if any.
    var previous: AddressField? {
        switch self {
        case .to: return nil
        case .cc: return .to
        case .bcc: return .cc
        }
    }
}
