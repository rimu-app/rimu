import SwiftUI

/// What follows the pointer while a label or folder is dragged in the
/// sidebar (Figma "Folder levels", dragging): a card with its icon and name,
/// 28 high and at least 120 wide, padding 8, 8 apart, bg/elevated, a 1 pt
/// border/subtle, radius 6, the Popover shadow, below and right of the
/// pointer. Drawn over the main window; it takes no clicks.
struct LabelDragCard: View {
    /// The drag.
    let drag: LabelDragModel

    /// How far the card is from the pointer.
    private static let offset: CGSize = CGSize(width: 10, height: 8)

    /// The card where the pointer is, while something is dragged.
    var body: some View {
        if let dragged = drag.dragged {
            GeometryReader { proxy in
                let window: CGRect = proxy.frame(in: .global)
                card(of: dragged)
                    .offset(
                        x: drag.point.x - window.minX + Self.offset.width, y: drag.point.y - window.minY + Self.offset.height)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// The card.
    ///
    /// - Parameter dragged: The dragged row.
    /// - Returns: Its icon and name.
    private func card(of dragged: LabelDragModel.Dragged) -> some View {
        HStack(spacing: 8) {
            IconView(dragged.icon)
                .scaleEffect(Metrics.factor)
                .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
            Text(dragged.title)
                .font(Typography.body)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .frame(minWidth: Metrics.scaled(120), maxWidth: Metrics.scaled(200), alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: Metrics.scaled(28))
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        // One layer, so the shadow falls around the card only.
        .compositingGroup()
        .popoverShadow()
    }
}
