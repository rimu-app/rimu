import SwiftUI

/// The unread mark: a small zigzag like a folded paper strip (a shide).
///
/// Figma "Unread mark": an 8x14 frame holding a 4x12 vector at (2, 1) with
/// the path `M 3.5 0 L 0 4 L 4 7.5 L 0.5 12`, stroked 1.8 in accent/default
/// with round joins and caps.
public struct ZigzagShape: Shape {
    /// Create the shape.
    public init() {}

    /// Draw the zigzag scaled from its 4x12 design box into `rect`.
    ///
    /// - Parameter rect: The bounds.
    /// - Returns: The open path, meant to be stroked.
    public func path(in rect: CGRect) -> Path {
        let sx: CGFloat = rect.width / 4
        let sy: CGFloat = rect.height / 12
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }
        var path: Path = Path()
        path.move(to: point(3.5, 0))
        path.addLine(to: point(0, 4))
        path.addLine(to: point(4, 7.5))
        path.addLine(to: point(0.5, 12))
        return path
    }
}

/// The unread zigzag in its 8x14 slot, as in list rows.
public struct ZigzagMark: View {
    /// Create the mark.
    public init() {}

    /// The stroked zigzag.
    public var body: some View {
        ZigzagShape()
            .stroke(Palette.accent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            .frame(width: 4, height: 12)
            .frame(width: 8, height: 14)
            .accessibilityLabel("Unread")
    }
}
