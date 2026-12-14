import SwiftUI

/// The box of the Figma "Search field" (component 5:78), shared by the main
/// search field and Settings' "Filter senders": padding 6/8/6/10, 32 high,
/// radius 8, and the fill, inside stroke and outside ring of a
/// `SearchFieldStyle`. The content inside (icon, text field, keycap) is the
/// caller's; so is the width, which takes in the padding.
struct SearchFieldChrome: ViewModifier {
    /// The look for the field's focus state.
    let style: SearchFieldStyle
    /// The narrowest the box gets, if limited.
    let minWidth: CGFloat?
    /// The box's preferred width, if any.
    let idealWidth: CGFloat?
    /// The widest the box gets (`.infinity` fills the space offered).
    let maxWidth: CGFloat?

    /// Pad the content to the field's box and draw its fill, stroke and ring.
    ///
    /// - Parameter content: The field's row (icon, text field, trailing item).
    /// - Returns: The boxed row.
    func body(content: Content) -> some View {
        content
            .padding(.top, 6)
            .padding(.bottom, 6)
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: Metrics.scaled(32))
            .frame(minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth)
            .background(style.fill, in: RoundedRectangle(cornerRadius: SearchFieldStyle.cornerRadius, style: .continuous))
            .overlay {
                if let stroke = style.stroke {
                    RoundedRectangle(cornerRadius: SearchFieldStyle.cornerRadius, style: .continuous)
                        .strokeBorder(stroke.color, lineWidth: stroke.width)
                }
            }
            .overlay {
                if let ring = style.ring {
                    RoundedRectangle(cornerRadius: SearchFieldStyle.ringCornerRadius, style: .continuous)
                        .strokeBorder(ring.color, lineWidth: ring.width)
                        .padding(-ring.width)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    /// Draw this row as a Figma "Search field" box (`SearchFieldChrome`).
    ///
    /// - Parameters:
    ///   - style: The look for the field's focus state.
    ///   - minWidth: The narrowest the box gets, if limited.
    ///   - idealWidth: The box's preferred width, if any.
    ///   - maxWidth: The widest the box gets (`.infinity` fills the space offered).
    /// - Returns: The boxed row.
    func searchFieldChrome(
        _ style: SearchFieldStyle, minWidth: CGFloat? = nil, idealWidth: CGFloat? = nil, maxWidth: CGFloat? = nil
    ) -> some View {
        modifier(SearchFieldChrome(style: style, minWidth: minWidth, idealWidth: idealWidth, maxWidth: maxWidth))
    }
}
