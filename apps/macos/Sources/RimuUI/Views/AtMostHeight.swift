import SwiftUI

/// As high as its content wants to be, up to a limit and to the room there
/// is: a scroll view with few rows is as low as they are, and one with many
/// scrolls instead of reaching past a small window.
struct AtMostHeight: Layout {
    /// The most height.
    let limit: CGFloat

    /// The content's own height, limited.
    ///
    /// - Parameters:
    ///   - proposal: The room.
    ///   - subviews: The content.
    ///   - cache: Unused.
    /// - Returns: The size.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal: CGSize = subviews.reduce(.zero) { size, content in
            let wanted: CGSize = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            return CGSize(width: max(size.width, wanted.width), height: max(size.height, wanted.height))
        }
        return CGSize(width: ideal.width, height: max(min(ideal.height, limit, proposal.height ?? limit), 0))
    }

    /// Give the content all of it.
    ///
    /// - Parameters:
    ///   - bounds: The place.
    ///   - proposal: The room.
    ///   - subviews: The content.
    ///   - cache: Unused.
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for content in subviews {
            content.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}
