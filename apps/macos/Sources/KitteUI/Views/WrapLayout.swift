import SwiftUI

/// Items left to right at their natural sizes, wrapping onto further lines
/// (`RecipientsFlow` without a trailing item), each line's items centred on it.
struct WrapLayout: Layout {
    /// The gap between items on a line.
    let spacing: CGFloat
    /// The gap between lines.
    let lineSpacing: CGFloat

    /// The size the items need at the proposed width.
    ///
    /// - Parameters:
    ///   - proposal: The proposed size.
    ///   - subviews: The items.
    ///   - cache: Unused.
    /// - Returns: The size.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(subviews: subviews, width: proposal.width ?? 600).size
    }

    /// No alignment guides of its own. The default implementation places
    /// the subviews to merge theirs, also while a parent only measures (the
    /// reading pane's minimum-width pass), and such a placement could stay
    /// on screen; with `nil` the parent uses the default guides.
    ///
    /// - Parameters:
    ///   - guide: The guide.
    ///   - bounds: The area.
    ///   - proposal: The proposed size.
    ///   - subviews: The subviews.
    ///   - cache: Unused.
    /// - Returns: `nil`.
    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        nil
    }

    /// No vertical alignment guides of its own (see the horizontal one).
    ///
    /// - Parameters:
    ///   - guide: The guide.
    ///   - bounds: The area.
    ///   - proposal: The proposed size.
    ///   - subviews: The subviews.
    ///   - cache: Unused.
    /// - Returns: `nil`.
    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        nil
    }

    /// Place the items.
    ///
    /// - Parameters:
    ///   - bounds: The area.
    ///   - proposal: The proposed size.
    ///   - subviews: The items.
    ///   - cache: Unused.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged: RecipientsFlow.Arrangement = arrangement(subviews: subviews, width: bounds.width)
        for (subview, frame) in zip(subviews, arranged.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    /// Arrange the subviews at their natural sizes.
    ///
    /// - Parameters:
    ///   - subviews: The items.
    ///   - width: The available width.
    /// - Returns: The arrangement.
    private func arrangement(subviews: Subviews, width: CGFloat) -> RecipientsFlow.Arrangement {
        RecipientsFlow.arrange(
            sizes: subviews.map { $0.sizeThatFits(.unspecified) }, trailing: nil, width: width,
            spacing: spacing, lineSpacing: lineSpacing)
    }
}
