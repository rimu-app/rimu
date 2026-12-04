import SwiftUI

/// The Rimu mark: a strip folded three times, reading as an S (Figma
/// component "Rimu mark", 48 pt box). The middle fold is shaded (45% opacity).
///
/// The drawing dates from when the app was called Shide (the folded paper
/// strip, the S); it has not been redrawn for the new name yet. The app
/// icon is a different drawing, the rimu's crown (`Packaging/Rimu.icon`).
public struct RimuMark: View {
    /// Edge length in points.
    let size: CGFloat

    /// Create the mark.
    ///
    /// - Parameter size: Edge length in points (56 on the welcome screen, 40 in the reading pane).
    public init(size: CGFloat = 48) {
        self.size = size
    }

    /// The three folds in accent/default, scaled from 48 pt.
    public var body: some View {
        ZStack {
            Self.fold("M 13 0 L 25 0 L 12 13 L 0 13 L 13 0 Z", x: 11, y: 6).fill(Palette.accent)
            Self.fold("M 0 0 L 12 0 L 26 11 L 14 11 L 0 0 Z", x: 11, y: 19).fill(Palette.accent.opacity(0.45))
            Self.fold("M 13 0 L 25 0 L 12 13 L 0 13 L 13 0 Z", x: 12, y: 30).fill(Palette.accent)
        }
        .frame(width: 48, height: 48)
        .scaleEffect(size / 48, anchor: .topLeading)
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityLabel("Rimu")
    }

    /// One fold from its Figma path and offset.
    ///
    /// - Parameters:
    ///   - data: The path.
    ///   - x: Horizontal offset.
    ///   - y: Vertical offset.
    /// - Returns: The path (empty if malformed).
    static func fold(_ data: String, x: CGFloat, y: CGFloat) -> Path {
        (try? IconPathParser.parse(data, offset: CGPoint(x: x, y: y))) ?? Path()
    }
}
