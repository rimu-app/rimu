import CoreGraphics

/// The reading pane's scroll rule for an open quick reply after it opened:
/// the pane scrolls to its end (the Send row) when the box grows under a
/// reader who could see that end (a new line of text, recipients wrapping,
/// an attachment or a note arriving), and at a change of the text whenever
/// the end is out of view. A reader who scrolled up to read the message and
/// is not typing is left where they are.
public enum QuickReplyFollow {
    /// How far past the visible area's bottom the box's end may lie and still
    /// count as visible, and the smallest growth that counts, in points.
    public static let tolerance: CGFloat = 1

    /// Whether the pane scrolls to its end after the box changed height.
    ///
    /// - Parameters:
    ///   - oldBottom: The box's bottom before the change, in the visible
    ///     area's coordinates (beyond `viewportHeight` when below it).
    ///   - oldHeight: The box's height before the change.
    ///   - newHeight: Its height now.
    ///   - viewportHeight: The visible area's height (0 while not measured).
    /// - Returns: `true` when the box grew and its end was visible before.
    public static func followsGrowth(
        oldBottom: CGFloat, oldHeight: CGFloat, newHeight: CGFloat, viewportHeight: CGFloat
    ) -> Bool {
        guard viewportHeight > 0, newHeight - oldHeight >= tolerance else {
            return false
        }
        return oldBottom <= viewportHeight + tolerance
    }

    /// Whether the pane scrolls to its end after the text changed.
    ///
    /// - Parameters:
    ///   - bottom: The box's bottom in the visible area's coordinates, as
    ///     last laid out (`nil` while not measured).
    ///   - viewportHeight: The visible area's height (0 while not measured).
    /// - Returns: `true` when the box's end lies below the visible area.
    public static func followsTyping(bottom: CGFloat?, viewportHeight: CGFloat) -> Bool {
        guard let bottom, viewportHeight > 0 else {
            return false
        }
        return bottom > viewportHeight + tolerance
    }
}
