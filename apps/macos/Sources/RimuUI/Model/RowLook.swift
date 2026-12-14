import CoreGraphics

/// What a list row shows for selection, keyboard focus and Increase
/// Contrast, decided apart from the views so every case can be tested
/// (Figma "Selection and keyboard focus" and "Increase Contrast").
enum RowLook {
    /// What stands at the avatar's place.
    enum Leading: Equatable {
        /// The sender's avatar.
        case avatar
        /// The 32 pt accent/default circle with a 16 pt text/on-accent check:
        /// a row in a multiple selection.
        case check
        /// Nothing: the row shows no avatar (sender avatars off, a search result).
        case none
    }

    /// The outline drawn inside a row's bounds, over its fill. It takes no
    /// part in the layout: the row's content stays where it is and the row
    /// keeps its height when the outline changes or goes.
    struct Outline: Equatable {
        /// The colour.
        let color: PaletteColor
        /// The width: 2 for the current row with the list focused, else 1.
        let width: CGFloat

        /// 2 pt accent/default: the current row while the list has keyboard focus.
        static let focusRing: Outline = Outline(color: .accent, width: 2)
        /// 1 pt border/control: the current row while focus is elsewhere, and
        /// every other row with Increase Contrast on.
        static let control: Outline = Outline(color: .borderControl, width: 1)
        /// 2 pt text/primary: the current row with the list focused and Increase Contrast on.
        static let contrastRing: Outline = Outline(color: .textPrimary, width: 2)
        /// 1 pt text/primary: the current row with focus elsewhere and Increase Contrast on.
        static let contrastCursor: Outline = Outline(color: .textPrimary, width: 1)
    }

    /// What stands at a row's avatar place: a row in a multiple selection
    /// shows the check where its avatar would be; a single selection (or a
    /// row outside the selection) keeps its avatar.
    ///
    /// - Parameters:
    ///   - hasAvatar: Whether the row shows an avatar at all.
    ///   - inSelection: Whether the row is in the multiple selection.
    ///   - selecting: Whether a multiple selection is active (any row selected beyond the cursor).
    /// - Returns: The avatar, the check, or nothing.
    static func leading(hasAvatar: Bool, inSelection: Bool, selecting: Bool) -> Leading {
        guard hasAvatar else {
            return .none
        }
        return selecting && inSelection ? .check : .avatar
    }

    /// Whether the list counts as having keyboard focus: its window is the
    /// key window and no text field is being edited, which is when the
    /// window's single keys (`j`, `k`, the arrows) act on the list. It does
    /// not ask where SwiftUI's own focus is: the keys reach the list after
    /// launch and after a click on the message too.
    ///
    /// - Parameters:
    ///   - isKeyWindow: Whether the list's window is the key window.
    ///   - isTyping: Whether a text field of the window is being edited (search, quick reply).
    /// - Returns: `true` when a key press would act on the list.
    static func listTakesKeys(isKeyWindow: Bool, isTyping: Bool) -> Bool {
        isKeyWindow && !isTyping
    }

    /// A row's outline: the current row has a 2 pt accent ring while the
    /// list has keyboard focus and a 1 pt border/control outline while focus
    /// is elsewhere; with Increase Contrast on, every other row gets the
    /// 1 pt border/control outline and the current row's outline is
    /// text/primary (2 pt with the list focused, 1 pt otherwise).
    ///
    /// - Parameters:
    ///   - isCursor: Whether the row is the current (cursor) row.
    ///   - listFocused: Whether the list has keyboard focus.
    ///   - increasedContrast: Whether Increase Contrast is on.
    /// - Returns: The outline, or `nil` for none.
    static func outline(isCursor: Bool, listFocused: Bool, increasedContrast: Bool) -> Outline? {
        switch (isCursor, listFocused, increasedContrast) {
        case (true, true, false):
            return .focusRing
        case (true, false, false):
            return .control
        case (true, true, true):
            return .contrastRing
        case (true, false, true):
            return .contrastCursor
        case (false, true, true), (false, false, true):
            return .control
        case (false, true, false), (false, false, false):
            return nil
        }
    }

    /// How far an outline moves a row's content in from each edge: nothing,
    /// whatever the outline, so a row is the same size with the 2 pt ring,
    /// the 1 pt outline and none.
    ///
    /// - Parameter outline: The outline, if any.
    /// - Returns: 0.
    static func inset(_ outline: Outline?) -> CGFloat {
        0
    }
}
