import SwiftUI

/// One item of a menu drawn as a card (the message list's right-click menu,
/// a message's "More" menu): 28 high, radius 5, padding 5/8, 6 apart: the
/// title (Body, text/primary) and the key's keycap at the right; bg/hover
/// while highlighted; at 45% while disabled.
struct MenuCardRow: View {
    /// The item's title.
    let title: String
    /// The keycap's text, if the item has a key.
    let key: String?
    /// Whether it is the highlighted item.
    let isHighlighted: Bool
    /// Whether it can be chosen.
    var isEnabled: Bool = true
    /// Whether VoiceOver focus moves to it when the menu opens.
    let focusesOnOpen: Bool
    /// The pointer came over it.
    let onHover: @MainActor () -> Void
    /// It was clicked.
    let onChoose: @MainActor () -> Void

    /// The row.
    var body: some View {
        Button(action: onChoose) {
            HStack(spacing: 6) {
                Text(title)
                    .font(Typography.body)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: Metrics.scaled(18), alignment: .leading)
                if let key {
                    Keycap(text: key)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: RowMenu.rowHeight(scale: Metrics.factor))
            .background(
                isHighlighted ? Palette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { inside in
            if inside {
                onHover()
            }
        }
        .menuItemAccessibility(
            title: title, trailing: key.map(MenuAccessibility.spokenKey), selected: isHighlighted,
            focusOnOpen: focusesOnOpen)
    }
}

/// The hairline between two groups of a menu card: 1 pt border/subtle, 4
/// above and below and 8 at the sides.
struct MenuCardSeparator: View {
    /// The line.
    var body: some View {
        Rectangle()
            .fill(Palette.borderSubtle)
            .frame(height: 1)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Draw a menu's lines as a card: bg/elevated, a 1 pt border/subtle,
    /// radius 8, the Popover shadow, padding 4 inside the border.
    ///
    /// - Parameter width: The card's width.
    /// - Returns: The card.
    func menuCard(width: CGFloat) -> some View {
        padding(RowMenu.padding)
            .frame(width: width)
            .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
            // One layer, so the shadow falls around the card only.
            .compositingGroup()
            .popoverShadow()
    }
}
