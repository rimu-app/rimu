import SwiftUI

/// The quick reply's recipients row as a SwiftUI layout over
/// `RecipientsFlow`: every subview but the last flows and wraps; the last
/// (the From control) sits at the right end of the first line.
struct RecipientsRowLayout: Layout {
    /// The most of the row's width the From control takes.
    static let trailingShare: CGFloat = 0.5

    /// The size the row needs at the proposed width.
    ///
    /// - Parameters:
    ///   - proposal: The proposed size.
    ///   - subviews: The items, then the From control.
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

    /// Place the items and the From control.
    ///
    /// - Parameters:
    ///   - bounds: The area.
    ///   - proposal: The proposed size.
    ///   - subviews: The items, then the From control.
    ///   - cache: Unused.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged: RecipientsFlow.Arrangement = arrangement(subviews: subviews, width: bounds.width)
        let frames: [CGRect] = arranged.frames + [arranged.trailing]
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }

    /// Arrange the subviews at their natural sizes.
    ///
    /// - Parameters:
    ///   - subviews: The items, then the From control.
    ///   - width: The available width.
    /// - Returns: The arrangement.
    private func arrangement(subviews: Subviews, width: CGFloat) -> RecipientsFlow.Arrangement {
        guard let last = subviews.last else {
            return RecipientsFlow.arrange(sizes: [], trailing: .zero, width: width)
        }
        let items: [CGSize] = subviews.dropLast().map { $0.sizeThatFits(.unspecified) }
        var trailing: CGSize = last.sizeThatFits(.unspecified)
        // A long sending address truncates rather than taking the whole line.
        let cap: CGFloat = width * Self.trailingShare
        if trailing.width > cap {
            trailing = last.sizeThatFits(ProposedViewSize(width: cap, height: nil))
        }
        return RecipientsFlow.arrange(sizes: items, trailing: trailing, width: width)
    }
}
