import SwiftUI

/// Draws an account's shape (Figma "Account shape"): 12 pt, centred in a
/// 16 pt box, scaled to the size asked for.
public struct AccountShapeView: View {
    /// The shape.
    private let kind: AccountShapeKind
    /// Its colour.
    private let color: Color
    /// The box's edge length in points.
    private let size: CGFloat

    /// Create a shape view.
    ///
    /// - Parameters:
    ///   - kind: The shape.
    ///   - color: Its colour.
    ///   - size: The box's edge length in points (the shape takes 12 of every 16).
    public init(_ kind: AccountShapeKind, color: Color, size: CGFloat = 16) {
        self.kind = kind
        self.color = color
        self.size = size
    }

    /// The filled shape in its box.
    public var body: some View {
        kind.layer.path
            .fill(color, style: FillStyle(eoFill: true))
            .frame(width: 16, height: 16)
            .scaleEffect(size / 16, anchor: .topLeading)
            .frame(width: size, height: size, alignment: .topLeading)
            .accessibilityHidden(true)
    }
}

extension AccountShapeKind {
    /// The shape's outline from the Figma component, in the 16x16 box; the
    /// ring's hole needs the even-odd rule.
    var layer: IconLayer {
        switch self {
        case .circle:
            return IconLayer(x: 2.6, y: 2.6, paths: [Self.disc])
        case .ring:
            return IconLayer(x: 2.6, y: 2.6, paths: [Self.disc + " " + Self.hole])
        case .square:
            return IconLayer(
                x: 3.2, y: 3.2,
                paths: [
                    "M 1.44 0 L 8.16 0 C 8.9553 0 9.6 0.6447 9.6 1.44 L 9.6 8.16 C 9.6 8.9553 8.9553 9.6 8.16 9.6 "
                        + "L 1.44 9.6 C 0.6447 9.6 0 8.9553 0 8.16 L 0 1.44 C 0 0.6447 0.6447 0 1.44 0 Z"
                ])
        case .diamond:
            return IconLayer(
                x: 2.077, y: 2.077,
                paths: [
                    "M 5.083 0.343 C 5.3073 0.1232 5.6089 0 5.923 0 C 6.2371 0 6.5387 0.1232 6.763 0.343 "
                        + "L 11.503 5.083 C 11.7229 5.3073 11.8461 5.6089 11.8461 5.923 C 11.8461 6.2371 11.7229 6.5387 11.503 6.763 "
                        + "L 6.763 11.503 C 6.5387 11.7229 6.2371 11.8461 5.923 11.8461 C 5.6089 11.8461 5.3073 11.7229 5.083 11.503 "
                        + "L 0.343 6.763 C 0.1232 6.5387 0 6.2371 0 5.923 C 0 5.6089 0.1232 5.3073 0.343 5.083 L 5.083 0.343 Z"
                ])
        case .triangle:
            return IconLayer(
                x: 2.14, y: 2.65,
                paths: [
                    "M 4.8168 0.6083 C 4.9214 0.4237 5.0732 0.2701 5.2566 0.1632 C 5.44 0.0563 5.6485 0 5.8608 0 "
                        + "C 6.073 0 6.2815 0.0563 6.4649 0.1632 C 6.6483 0.2701 6.8001 0.4237 6.9048 0.6083 "
                        + "L 11.5608 8.8283 C 11.6663 9.0111 11.7218 9.2185 11.7215 9.4295 C 11.7213 9.6406 11.6655 9.8478 11.5596 10.0304 "
                        + "C 11.4537 10.213 11.3015 10.3644 11.1184 10.4694 C 10.9354 10.5743 10.7278 10.6292 10.5168 10.6283 "
                        + "L 1.2048 10.6283 C 0.9937 10.6292 0.7862 10.5743 0.6031 10.4694 C 0.42 10.3644 0.2679 10.213 0.162 10.0304 "
                        + "C 0.0561 9.8478 0.0002 9.6406 0 9.4295 C -0.0002 9.2185 0.0552 9.0111 0.1608 8.8283 L 4.8168 0.6083 Z"
                ])
        case .cross:
            return IconLayer(
                x: 2.6, y: 2.6,
                paths: [
                    "M 3.72 0.84 C 3.72 0.6172 3.8085 0.4036 3.966 0.246 C 4.1236 0.0885 4.3372 0 4.56 0 "
                        + "L 6.24 0 C 6.4628 0 6.6764 0.0885 6.834 0.246 C 6.9915 0.4036 7.08 0.6172 7.08 0.84 "
                        + "L 7.08 3.72 L 9.96 3.72 C 10.1828 3.72 10.3964 3.8085 10.554 3.966 C 10.7115 4.1236 10.8 4.3372 10.8 4.56 "
                        + "L 10.8 6.24 C 10.8 6.4628 10.7115 6.6764 10.554 6.834 C 10.3964 6.9915 10.1828 7.08 9.96 7.08 "
                        + "L 7.08 7.08 L 7.08 9.96 C 7.08 10.1828 6.9915 10.3964 6.834 10.554 C 6.6764 10.7115 6.4628 10.8 6.24 10.8 "
                        + "L 4.56 10.8 C 4.3372 10.8 4.1236 10.7115 3.966 10.554 C 3.8085 10.3964 3.72 10.1828 3.72 9.96 "
                        + "L 3.72 7.08 L 0.84 7.08 C 0.6172 7.08 0.4036 6.9915 0.246 6.834 C 0.0885 6.6764 0 6.4628 0 6.24 "
                        + "L 0 4.56 C 0 4.3372 0.0885 4.1236 0.246 3.966 C 0.4036 3.8085 0.6172 3.72 0.84 3.72 L 3.72 3.72 L 3.72 0.84 Z"
                ])
        }
    }

    /// A circle of radius 5.4, the outline of the circle and the ring.
    private static let disc: String =
        "M 10.8 5.4 C 10.8 8.3823 8.3823 10.8 5.4 10.8 C 2.4177 10.8 0 8.3823 0 5.4 "
        + "C 0 2.4177 2.4177 0 5.4 0 C 8.3823 0 10.8 2.4177 10.8 5.4 Z"

    /// A circle of radius 2.88 on the same centre, the ring's hole.
    private static let hole: String =
        "M 8.28 5.4 C 8.28 6.9906 6.9906 8.28 5.4 8.28 C 3.8094 8.28 2.52 6.9906 2.52 5.4 "
        + "C 2.52 3.8094 3.8094 2.52 5.4 2.52 C 6.9906 2.52 8.28 3.8094 8.28 5.4 Z"
}

extension AccountShapeColor {
    /// The colour to draw with (marker/<colour>).
    var color: Color {
        switch self {
        case .blue: return Palette.markerBlue
        case .green: return Palette.markerGreen
        case .amber: return Palette.markerAmber
        case .coral: return Palette.markerCoral
        case .pink: return Palette.markerPink
        case .violet: return Palette.markerViolet
        }
    }
}
