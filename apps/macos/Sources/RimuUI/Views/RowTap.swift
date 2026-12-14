import SwiftUI

/// A click on a row that none of its controls takes: anywhere in the row's
/// rectangle, gaps included. The gaps are covered by a clear layer behind
/// the row and not by a content shape on the row itself, because that
/// shape would keep every click of the row inside its rectangle, and a
/// popover the row hangs below itself would get none.
///
/// A popover inside the row is still part of the row, so it takes its own
/// clicks (`swallowsRowTap`) or they would count as clicks on the row.
struct RowTap: ViewModifier {
    /// What a click does.
    let action: @MainActor () -> Void

    /// The row with its click.
    ///
    /// - Parameter content: The row.
    /// - Returns: The row, clickable on its content and in its gaps.
    func body(content: Content) -> some View {
        content
            .onTapGesture(perform: action)
            .background(Color.clear.contentShape(Rectangle()).onTapGesture(perform: action))
    }
}

extension View {
    /// Run an action for a click on the row that none of its controls takes (see `RowTap`).
    ///
    /// - Parameter action: What the click does.
    /// - Returns: The row with its click.
    func onRowTap(perform action: @escaping @MainActor () -> Void) -> some View {
        modifier(RowTap(action: action))
    }

    /// Keep clicks on this view from counting as clicks on the row it
    /// belongs to (see `RowTap`): for a popover a row hangs outside itself.
    ///
    /// - Returns: The view, taking its own clicks and doing nothing with them.
    func swallowsRowTap() -> some View {
        onTapGesture {}
    }
}
