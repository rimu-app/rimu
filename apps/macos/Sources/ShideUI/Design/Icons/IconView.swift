import SwiftUI

/// Draws an icon from the Figma set: the facet filled with icon/facet, then the
/// lines stroked at 1.25 with mitred joins and butt caps, scaled from 16x16.
public struct IconView: View {
    /// The icon.
    let icon: Icon
    /// Edge length in points.
    let size: CGFloat
    /// The line colour (text/secondary by default; tinted for selected or accent states).
    let color: Color
    /// The facet colour (icon/facet by default).
    let facetColor: Color

    /// Create an icon view.
    ///
    /// - Parameters:
    ///   - icon: The icon.
    ///   - size: Edge length in points.
    ///   - color: The line colour.
    ///   - facetColor: The facet colour.
    public init(_ icon: Icon, size: CGFloat = 16, color: Color = Palette.textSecondary, facetColor: Color = Palette.iconFacet) {
        self.icon = icon
        self.size = size
        self.color = color
        self.facetColor = facetColor
    }

    /// The facet under the lines, scaled to `size`.
    public var body: some View {
        let geometry: IconGeometry = icon.geometry
        let scale: CGFloat = size / 16
        ZStack {
            if let facet = geometry.facet {
                facet.path.fill(facetColor)
            }
            geometry.lines.path.stroke(
                color,
                style: StrokeStyle(lineWidth: 1.25, lineCap: .butt, lineJoin: .miter)
            )
        }
        .frame(width: 16, height: 16)
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}
