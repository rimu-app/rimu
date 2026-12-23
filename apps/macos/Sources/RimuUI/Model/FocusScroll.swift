import CoreGraphics

/// The reading pane's scroll rule for `n`/`p`: show as much of the focused
/// message as possible. A message already fully visible stays put. One that
/// fits in the visible area is brought in whole with the smallest move: its
/// top to the top when it starts above, its bottom to the bottom when it
/// ends below. One taller than the visible area goes to the top, so its
/// start is read first. A small margin is kept at the edge it is moved to.
public enum FocusScroll {
    /// What the pane does with its scroll position.
    public enum Action: Equatable, Sendable {
        /// The message is fully visible (or nothing is measured yet): no scroll.
        case none
        /// Scroll the message's header scroll target with
        /// `UnitPoint(x: 0, y: anchorY)`, which puts the message's top where
        /// the rule wants it.
        case alignTop(anchorY: CGFloat)
    }

    /// The margin kept between the message and the edge it is moved to, in points.
    public static let margin: CGFloat = 12

    /// Decide whether and where to scroll.
    ///
    /// - Parameters:
    ///   - viewportHeight: The visible area's height (0 while not measured).
    ///   - messageTop: The message's top in the visible area's coordinates
    ///     (negative above it, beyond `viewportHeight` below it).
    ///   - messageHeight: The whole message's height (header and body).
    ///   - headerHeight: The height of the header area that is the scroll
    ///     target (its top is the message's top).
    ///   - topInset: How much of the visible area's top the pinned header covers.
    ///   - margin: Space to leave at the edge the message is moved to.
    /// - Returns: `.none` when the message lies fully inside the visible
    ///   area, else `.alignTop` with the anchor that puts the message's top
    ///   at the wanted place: `margin` below the top (or the pinned header) when it starts above or
    ///   is too tall to fit, else as low as keeps its bottom `margin` above
    ///   the bottom (anchor 0 when the area is too small for header and margin).
    public static func action(
        viewportHeight: CGFloat, messageTop: CGFloat, messageHeight: CGFloat, headerHeight: CGFloat,
        topInset: CGFloat = 0, margin: CGFloat = FocusScroll.margin
    ) -> Action {
        guard viewportHeight > 0 else {
            return .none
        }
        let height: CGFloat = max(messageHeight, headerHeight)
        if messageTop >= topInset && messageTop + height <= viewportHeight {
            return .none
        }
        let highest: CGFloat = topInset + margin
        let fits: Bool = highest + height + margin <= viewportHeight
        let startsAbove: Bool = messageTop < highest
        // Where the message's top should be, in the visible area's coordinates.
        let wantedTop: CGFloat = fits && !startsAbove ? viewportHeight - margin - height : highest
        // `scrollTo(_:anchor:)` aligns the point `y` of the target with the point
        // `y` of the viewport: target top = y * (viewport - header).
        let room: CGFloat = viewportHeight - headerHeight
        guard room > highest else {
            return .alignTop(anchorY: 0)
        }
        return .alignTop(anchorY: min(1, max(0, wantedTop / room)))
    }
}
