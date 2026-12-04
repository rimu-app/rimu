import CoreGraphics

/// Where a floating list (the recipient suggestions) goes on the screen:
/// under the control it belongs to, above it only when there is more room
/// there and the list does not fit below, never outside the screen's usable
/// area, and no taller than the room it has (the list then scrolls).
public struct PopoverPlacement: Equatable, Sendable {
    /// The side of the control the list is on.
    public enum Side: Equatable, Sendable {
        /// Under the control (the usual place).
        case below
        /// Over the control (not enough room under it).
        case above
    }

    /// The list's frame, in screen coordinates (origin at the bottom left).
    public let frame: CGRect
    /// The side it is on.
    public let side: Side

    /// Place a list next to a control.
    ///
    /// - Parameters:
    ///   - anchor: The control's frame, in screen coordinates.
    ///   - size: The size the list wants.
    ///   - visible: The screen's usable area (without the menu bar and Dock).
    ///   - gap: The distance between the control and the list.
    ///   - minimumHeight: The least height the list is given, however little room there is.
    /// - Returns: The list's frame and side; its height is `size.height`, or less when the room is short.
    public static func place(
        anchor: CGRect, size: CGSize, within visible: CGRect, gap: CGFloat, minimumHeight: CGFloat
    ) -> PopoverPlacement {
        let roomBelow: CGFloat = anchor.minY - gap - visible.minY
        let roomAbove: CGFloat = visible.maxY - anchor.maxY - gap
        let side: Side = size.height <= roomBelow || roomBelow >= roomAbove ? .below : .above
        let room: CGFloat
        switch side {
        case .below:
            room = roomBelow
        case .above:
            room = roomAbove
        }
        let height: CGFloat = min(size.height, max(room, min(minimumHeight, size.height)))
        let x: CGFloat = max(visible.minX, min(anchor.minX, visible.maxX - size.width))
        let y: CGFloat
        switch side {
        case .below:
            y = anchor.minY - gap - height
        case .above:
            y = anchor.maxY + gap
        }
        return PopoverPlacement(frame: CGRect(x: x, y: y, width: size.width, height: height), side: side)
    }
}
