import SwiftUI

/// Rows that scroll only when they have to: as high as its content while
/// there is room for it, else as high as the room, with the rest to scroll to.
struct FittingScrollView<Content: View>: View {
    /// The rows.
    @ViewBuilder let content: () -> Content

    /// The rows in their scroll view.
    var body: some View {
        FittingHeight {
            ScrollView(.vertical) { content() }
                .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Gives its one view the height it would like, or less when less is offered.
private struct FittingHeight: Layout {
    /// The offered width, and the view's own height up to the offered one.
    ///
    /// - Parameters:
    ///   - proposal: The proposed size.
    ///   - subviews: The view.
    ///   - cache: Unused.
    /// - Returns: The size.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else {
            return .zero
        }
        let natural: CGSize = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(
            width: proposal.width ?? natural.width, height: min(natural.height, proposal.height ?? natural.height))
    }

    /// Place the view over the whole area.
    ///
    /// - Parameters:
    ///   - bounds: The area.
    ///   - proposal: The proposed size.
    ///   - subviews: The view.
    ///   - cache: Unused.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
