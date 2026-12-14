import Foundation
import SwiftUI

/// Figma's drop shadow around the quick reply's card (spread 3, blur 14,
/// a Gaussian of sigma 7), drawn as rings of falling opacity rather than
/// with `.blur`, so it looks the same on screen and in a window picture,
/// which does not render SwiftUI's blur. The view is the card's frame
/// grown by `reach` on every side; the card covers its middle.
struct QuickReplyGlow: View {
    /// The shadow's colour at full strength.
    let color: Color
    /// The card's corner radius.
    let radius: CGFloat
    /// How far the shadow reaches beyond the card's edge.
    let reach: CGFloat

    /// The spread: how far the shadow's shape grows before it is blurred.
    static let spread: CGFloat = 3
    /// The blur's sigma: Figma's blur 14 is a Gaussian of radius 7.
    static let sigma: CGFloat = 7

    /// The rings.
    var body: some View {
        Canvas { context, size in
            let card: CGRect = CGRect(origin: .zero, size: size).insetBy(dx: reach, dy: reach)
            var distance: CGFloat = 0
            while distance < reach {
                let ring: CGRect = card.insetBy(dx: -(distance + 0.5), dy: -(distance + 0.5))
                let path: Path = Path(roundedRect: ring, cornerRadius: radius + distance + 0.5, style: .continuous)
                let strength: Double = Self.strength(at: distance + 0.5)
                context.stroke(path, with: .color(color.opacity(strength)), lineWidth: 1)
                distance += 1
            }
        }
    }

    /// The shadow's opacity at a distance outside the card's edge: a
    /// straight edge grown by the spread and blurred by the Gaussian.
    ///
    /// - Parameter distance: Points outside the card's edge.
    /// - Returns: The opacity, 0 to 1.
    static func strength(at distance: CGFloat) -> Double {
        let z: Double = Double(distance - spread) / (Double(sigma) * 2.0.squareRoot())
        return 0.5 * erfc(z)
    }
}
