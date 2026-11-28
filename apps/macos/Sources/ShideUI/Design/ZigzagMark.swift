import SwiftUI

/// The unread mark: a small zigzag like a folded paper strip (a shide).
public struct ZigzagShape: Shape {
    /// Create the shape.
    public init() {}

    /// Draw a three-segment zigzag from top right to bottom left.
    ///
    /// - Parameter rect: The bounds.
    /// - Returns: The open path, meant to be stroked.
    public func path(in rect: CGRect) -> Path {
        var path: Path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.75, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.2, y: rect.minY + rect.height * 0.42))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.8, y: rect.minY + rect.height * 0.58))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.25, y: rect.maxY))
        return path
    }
}

/// The unread zigzag in the accent colour, sized for list rows.
public struct ZigzagMark: View {
    /// Create the mark.
    public init() {}

    /// The stroked zigzag.
    public var body: some View {
        ZigzagShape()
            .stroke(Palette.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .square, lineJoin: .miter))
            .frame(width: 6, height: 11)
            .accessibilityLabel("Unread")
    }
}
