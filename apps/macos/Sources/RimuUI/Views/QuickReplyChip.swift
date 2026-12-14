import SwiftUI

/// A recipient as the Figma "Filter chip" (Style=Neutral): bg/inset, radius
/// 6, padding 3/6/3/10, the name (Callout, text/primary), 8 apart from a 12 pt
/// remove icon (text/tertiary).
struct QuickReplyChip: View {
    /// The recipient.
    let chip: RecipientChip
    /// Removes it.
    let onRemove: () -> Void

    /// The chip.
    var body: some View {
        HStack(spacing: 8) {
            Text(chip.label)
                .font(Typography.callout)
                .foregroundStyle(chip.isValid ? Palette.textPrimary : Palette.danger)
                .lineLimit(1)
                .frame(height: Metrics.scaled(16))
            Button(action: onRemove) {
                IconView(.x, size: Metrics.scaled(12), color: Palette.textTertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(chip.label)")
        }
        .padding(.top, 3)
        .padding(.bottom, 3)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .background(Palette.inset, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help(chip.entry)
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
