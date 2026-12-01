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

/// The unread zigzag in its slot: 5x15 in 10x17.5 stroked 2.25 in the message
/// row's unread slot, 4x12 in 8x14 stroked 1.8 in collapsed messages and
/// search results, 3x9 in 6x11 stroked 1.35 in thread child rows.
public struct ZigzagMark: View {
    /// The two sizes of the mark.
    public enum Size: Sendable {
        /// The message row's unread slot (Figma "Message row" 6:78): the regular mark scaled 1.25.
        case large
        /// Collapsed messages and search results.
        case regular
        /// Thread child rows (Figma 100:248).
        case small
    }

    /// Which size to draw.
    let size: Size

    /// Create the mark.
    ///
    /// - Parameter size: The size; regular by default.
    public init(size: Size = .regular) {
        self.size = size
    }

    /// The stroked zigzag.
    public var body: some View {
        let metrics: (shape: CGSize, slot: CGSize, line: CGFloat) = Self.metrics(of: size)
        ZigzagShape()
            .stroke(Palette.accent, style: StrokeStyle(lineWidth: metrics.line, lineCap: .round, lineJoin: .round))
            .frame(width: metrics.shape.width, height: metrics.shape.height)
            .frame(width: metrics.slot.width, height: metrics.slot.height)
            .accessibilityLabel("Unread")
    }

    /// The shape size, slot size and stroke width of a size.
    ///
    /// - Parameter size: The size.
    /// - Returns: Its metrics.
    static func metrics(of size: Size) -> (shape: CGSize, slot: CGSize, line: CGFloat) {
        switch size {
        case .large:
            return (CGSize(width: 5, height: 15), CGSize(width: 10, height: 17.5), 2.25)
        case .regular:
            return (CGSize(width: 4, height: 12), CGSize(width: 8, height: 14), 1.8)
        case .small:
            return (CGSize(width: 3, height: 9), CGSize(width: 6, height: 11), 1.35)
        }
    }
}
