import CoreGraphics

/// The heights of the Zen column. The open original takes at most half of the
/// view; in a low window it takes less, and the gap above the column shrinks,
/// so that two lines of the text always stay.
struct ZenLayout: Equatable {
    /// The gap above the column: 98, less in a low window with the card open.
    let top: CGFloat
    /// The most height the original's card may take.
    let maxCardHeight: CGFloat

    /// The column's gap above it.
    private static let fullTop: CGFloat = 98
    /// The least gap above the column.
    private static let leastTop: CGFloat = 24
    /// The card's height that the gap above the column makes room for.
    private static let leastCard: CGFloat = 120

    /// Divide a view.
    ///
    /// - Parameters:
    ///   - height: The Zen view's height.
    ///   - hasRecipientsLine: Whether the To line shows.
    ///   - hasCard: Whether the original is open.
    init(height: CGFloat, hasRecipientsLine: Bool, hasCard: Bool) {
        let rest: CGFloat = Self.restHeight(hasRecipientsLine: hasRecipientsLine)
        let missing: CGFloat = hasCard ? max(0, Self.fullTop + rest + Metrics.scaled(Self.leastCard) - height) : 0
        top = max(Self.leastTop, Self.fullTop - missing)
        maxCardHeight = max(0, min(height / 2, height - top - rest))
    }

    /// Everything but the gap above and the card: the To line and its gap,
    /// the subject and its gap, two lines of the text, the gaps around the
    /// card, the footer and the gap below it.
    ///
    /// - Parameter hasRecipientsLine: Whether the To line shows.
    /// - Returns: The height.
    private static func restHeight(hasRecipientsLine: Bool) -> CGFloat {
        let recipients: CGFloat = hasRecipientsLine ? Metrics.scaled(20) + 12 : 0
        return recipients + Metrics.scaled(20) + 28 + Metrics.scaled(60) + 16 + 32 + Metrics.scaled(19) + 32
    }
}
