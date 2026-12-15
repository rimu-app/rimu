import SwiftUI

/// A click on a row that none of its controls takes: anywhere in the row's
/// rectangle, gaps included. The gaps are covered by a clear layer behind
/// the row and not by a content shape on the row itself, because that
/// shape would keep every click of the row inside its rectangle, and a
/// popover the row hangs below itself would get none.
///
/// A popover inside the row is still part of the row, so it takes its own
/// clicks (`swallowsRowTap`) or they would count as clicks on the row.
///
/// The row's tooltip is on that clear layer too, for the gaps, and not on
/// the row: SwiftUI shows the outermost tooltip under the pointer, so one
/// on the row would stand in for the tooltip of every control in it. The
/// row's own parts that are not controls take the same text themselves
/// (`rowTooltip`).
struct RowTap: ViewModifier {
    /// The tooltip of the row's gaps; empty for none.
    var tooltip: String = ""
    /// What a click does.
    let action: @MainActor () -> Void

    /// The row with its click.
    ///
    /// - Parameter content: The row.
    /// - Returns: The row, clickable on its content and in its gaps.
    func body(content: Content) -> some View {
        content
            .onTapGesture(perform: action)
            .background(Color.clear.contentShape(Rectangle()).onTapGesture(perform: action).help(tooltip))
    }
}

extension View {
    /// Run an action for a click on the row that none of its controls takes (see `RowTap`).
    ///
    /// - Parameters:
    ///   - tooltip: The tooltip of the row's gaps, saying what the click does; empty for none.
    ///   - action: What the click does.
    /// - Returns: The row with its click.
    func onRowTap(tooltip: String = "", perform action: @escaping @MainActor () -> Void) -> some View {
        modifier(RowTap(tooltip: tooltip, action: action))
    }

    /// Give a part of a row that is not a control the row's tooltip (see
    /// `RowTap`): the text the row's gaps have, so that the whole row but
    /// its controls says what a click on it does.
    ///
    /// - Parameter tooltip: The row's tooltip; empty for none.
    /// - Returns: The part with the tooltip.
    func rowTooltip(_ tooltip: String) -> some View {
        help(tooltip)
    }

    /// Keep clicks on this view from counting as clicks on the row it
    /// belongs to (see `RowTap`): for a popover a row hangs outside itself.
    ///
    /// - Returns: The view, taking its own clicks and doing nothing with them.
    func swallowsRowTap() -> some View {
        onTapGesture {}
    }
}
