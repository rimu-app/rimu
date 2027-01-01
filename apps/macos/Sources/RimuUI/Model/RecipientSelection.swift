import AppKit

/// What a click on a recipient does to the selection.
public enum RecipientClick: Equatable, Sendable {
    /// Select only this one.
    case select
    /// Add it, or take it away (`⌘` click).
    case toggle
    /// Select everything from the first one clicked up to it (`⇧` click).
    case extend

    /// The click for the modifier keys held.
    ///
    /// - Parameter modifiers: The modifier keys.
    /// - Returns: What the click does.
    static func from(_ modifiers: NSEvent.ModifierFlags) -> RecipientClick {
        if modifiers.contains(.shift) {
            return .extend
        }
        return modifiers.contains(.command) ? .toggle : .select
    }
}

/// The recipients selected in one address field. It remembers the entries it
/// was made for: once the field holds others, it stands for nothing
/// (`ComposeModel.currentSelection`).
struct RecipientSelection: Equatable, Sendable {
    /// The field.
    let field: AddressField
    /// The field's entries when they were selected.
    let entries: [String]
    /// The positions selected.
    private(set) var indexes: Set<Int>
    /// Where a range begins.
    private var anchor: Int
    /// The end of the range that the arrows move.
    private(set) var lead: Int

    /// Select some recipients.
    ///
    /// - Parameters:
    ///   - field: The field.
    ///   - entries: The field's entries.
    ///   - indexes: The positions to select; at least one.
    init(field: AddressField, entries: [String], indexes: Set<Int>) {
        self.field = field
        self.entries = entries
        self.indexes = indexes
        self.anchor = indexes.min() ?? 0
        self.lead = indexes.max() ?? 0
    }

    /// The selected entries, in order.
    var selected: [String] {
        indexes.sorted().map { entries[$0] }
    }

    /// Change the selection with a click.
    ///
    /// - Parameters:
    ///   - index: The recipient clicked.
    ///   - click: What the click does.
    mutating func click(_ index: Int, _ click: RecipientClick) {
        switch click {
        case .select:
            indexes = [index]
            anchor = index
        case .toggle:
            if indexes.remove(index) == nil {
                indexes.insert(index)
            }
            // A range goes on from one that is still selected.
            anchor = indexes.min { abs($0 - index) < abs($1 - index) } ?? index
        case .extend:
            indexes = Set(min(anchor, index)...max(anchor, index))
        }
        lead = index
    }

    /// Move the selection with an arrow key.
    ///
    /// - Parameters:
    ///   - step: -1 for the recipient before, 1 for the one after.
    ///   - extending: Whether the recipients passed stay selected.
    /// - Returns: `false` when the step leads past the last recipient, back to the text.
    mutating func move(by step: Int, extending: Bool) -> Bool {
        let next: Int = lead + step
        guard next < entries.count else {
            return extending
        }
        click(max(next, 0), extending ? .extend : .select)
        return true
    }
}
