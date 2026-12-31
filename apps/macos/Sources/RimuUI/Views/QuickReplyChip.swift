import SwiftUI

/// A recipient as the Figma "Filter chip" (Style=Neutral): bg/inset, radius
/// 6, padding 3/6/3/10, the name (Callout, text/primary), 8 apart from a 12 pt
/// remove icon (text/tertiary). A selected one is on accent/default with
/// text/on-accent, and the one the pointer carries lifted (`recipientGround`).
struct QuickReplyChip: View {
    /// The recipient.
    let chip: RecipientChip
    /// Whether it is selected.
    var isSelected: Bool = false
    /// Whether the pointer carries it.
    var isLifted: Bool = false
    /// Whether the message cannot be encrypted to them (status/danger on status/danger-soft).
    var lacksKey: Bool = false
    /// Removes it.
    let onRemove: () -> Void

    /// The corner radius.
    static let radius: CGFloat = 6
    /// The width at the right end that the remove button takes.
    static var removeButtonWidth: CGFloat { Metrics.scaled(12) + 10 }

    /// The chip.
    var body: some View {
        HStack(spacing: 8) {
            Text(chip.label)
                .font(Typography.callout)
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .frame(height: Metrics.scaled(16))
            Button(action: onRemove) {
                IconView(.x, size: Metrics.scaled(12), color: isSelected ? Palette.textOnAccent : Palette.textTertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(chip.label)")
        }
        .padding(.top, 3)
        .padding(.bottom, 3)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .recipientGround(isLifted: isLifted, isSelected: isSelected, lacksKey: lacksKey, radius: Self.radius)
    }

    /// The name's colour.
    private var labelColor: Color {
        if isSelected {
            return Palette.textOnAccent
        }
        return chip.isValid && !lacksKey ? Palette.textPrimary : Palette.danger
    }
}

/// A bare 16 pt icon that acts as a button (the recipients row's plus).
struct IconButtonPlain: View {
    /// The icon.
    let icon: Icon
    /// The accessibility title.
    let title: String
    /// The action.
    let action: () -> Void

    /// The icon button.
    var body: some View {
        Button(action: action) {
            IconView(icon, color: Palette.textTertiary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
