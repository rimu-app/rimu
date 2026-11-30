import CoreGraphics

/// The reading pane's scroll rule for `n`/`p`: the focused message's header
/// (the top of its row) must be fully visible; when it is not, it goes to the
/// top of the visible area with a small margin.
public enum FocusScroll {
    /// What the pane does with its scroll position.
    public enum Action: Equatable, Sendable {
        /// The header is fully visible (or nothing is measured yet): no scroll.
        case none
        /// Scroll the header's scroll target with `UnitPoint(x: 0, y: anchorY)`,
        /// which puts its top `margin` below the visible area's top.
        case alignTop(anchorY: CGFloat)
    }

    /// The margin above a header scrolled to the top, in points.
    public static let margin: CGFloat = 12

    /// Decide whether and where to scroll.
    ///
    /// - Parameters:
    ///   - viewportHeight: The visible area's height (0 while not measured).
    ///   - headerTop: The header's top in the visible area's coordinates
    ///     (negative above it, beyond `viewportHeight` below it).
    ///   - headerHeight: The header area's height.
    ///   - margin: Space to leave above the header when scrolling.
    /// - Returns: `.none` when the header lies fully inside the visible area,
    ///   else `.alignTop` with the anchor that puts the header's top `margin`
    ///   below the top (0 when the area is too small for header and margin).
    public static func action(
        viewportHeight: CGFloat, headerTop: CGFloat, headerHeight: CGFloat, margin: CGFloat = FocusScroll.margin
    ) -> Action {
        guard viewportHeight > 0 else {
            return .none
        }
        if headerTop >= 0 && headerTop + headerHeight <= viewportHeight {
            return .none
        }
        // `scrollTo(_:anchor:)` aligns the point `y` of the target with the point
        // `y` of the viewport: target top = y * (viewport - header).
        let room: CGFloat = viewportHeight - headerHeight
        guard room > margin else {
            return .alignTop(anchorY: 0)
        }
        return .alignTop(anchorY: margin / room)
    }
}
