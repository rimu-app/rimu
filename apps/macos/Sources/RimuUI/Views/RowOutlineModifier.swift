import SwiftUI

extension View {
    /// Draw a row's outline (`RowLook.outline`) inside its bounds, over its
    /// fill, with the row's corner radius. It takes no part in the layout:
    /// the row keeps its size and its content stays in place.
    ///
    /// - Parameters:
    ///   - outline: The outline, or `nil` for none.
    ///   - cornerRadius: The row's corner radius.
    /// - Returns: The row with its outline.
    func rowOutline(_ outline: RowLook.Outline?, cornerRadius: CGFloat) -> some View {
        overlay {
            if let outline {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Palette.color(outline.color), lineWidth: outline.width)
                    .allowsHitTesting(false)
            }
        }
    }
}
