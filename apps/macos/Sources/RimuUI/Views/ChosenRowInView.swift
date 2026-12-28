import SwiftUI

/// Keeps the row Return would take in sight in a scrolling list under a text
/// field: when the model asks for it, and when the list gets another height,
/// also its first one (a list that fitted its window until then). In between
/// the list stays where it was scrolled to.
private struct ChosenRowInView: ViewModifier {
    /// Counts the times the model asked for the row.
    let reveals: Int
    /// Scrolls to the row.
    let show: () -> Void
    /// The list's height; 0 until it was laid out.
    @State private var height: CGFloat = 0

    /// The list.
    ///
    /// - Parameter content: The scroll view.
    /// - Returns: The scroll view that follows the row.
    func body(content: Content) -> some View {
        content
            .onChange(of: reveals) { _, _ in show() }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            .onChange(of: height) { _, _ in show() }
    }
}

extension View {
    /// Keep the row Return would take in sight in this scroll view.
    ///
    /// - Parameters:
    ///   - reveals: Counts the times the model asked for the row.
    ///   - show: Scrolls to the row.
    /// - Returns: The scroll view that follows the row.
    func keepsChosenRowInView(reveals: Int, show: @escaping () -> Void) -> some View {
        modifier(ChosenRowInView(reveals: reveals, show: show))
    }
}
