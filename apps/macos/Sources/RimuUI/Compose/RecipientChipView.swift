import SwiftUI

/// The Figma "Recipient" chip: radius 12, bg/inset, padding 2/8/2/4, an 18 pt
/// initials avatar and the name (Body). Invalid entries are drawn in danger,
/// selected ones on accent/default with text/on-accent, and the one the
/// pointer carries lifted (`recipientGround`).
struct RecipientPill: View {
    /// The corner radius.
    static let radius: CGFloat = 12
    /// The height, for a row without recipients.
    static var height: CGFloat { Metrics.scaled(18) + 4 }
    /// The width at the right end that the remove button takes.
    static var removeButtonWidth: CGFloat { Metrics.scaled(10) + 14 }

    /// The recipient.
    let chip: RecipientChip
    /// Whether it is selected.
    var isSelected: Bool = false
    /// Whether the pointer carries it.
    var isLifted: Bool = false
    /// Whether the message cannot be encrypted to them (status/danger on status/danger-soft).
    var lacksKey: Bool = false
    /// Removes it; `nil` draws no remove button.
    var onRemove: (() -> Void)?

    /// Avatar, label and remove button.
    var body: some View {
        HStack(spacing: 6) {
            Text(MessageFromRow.initials(of: chip.label))
                .font(.system(size: Typography.size(6.2), weight: .medium))
                .foregroundStyle(Palette.textSecondary)
                .frame(width: Metrics.scaled(18), height: Metrics.scaled(18))
                .background(Palette.inset, in: Circle())
                // bg/inset lets the accent through.
                .background(isSelected ? Palette.surface : Color.clear, in: Circle())
            Text(chip.label)
                .font(Typography.body)
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            if let onRemove {
                Button(action: onRemove) {
                    IconView(.x, size: Metrics.scaled(10), color: isSelected ? Palette.textOnAccent : Palette.textTertiary)
                        // A 22 pt target (not 24: the chip is 22 high); the layout frame stays 10 pt.
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(chip.label)")
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 2)
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .recipientGround(isLifted: isLifted, isSelected: isSelected, lacksKey: lacksKey, radius: Self.radius)
    }

    /// The label's colour.
    private var labelColor: Color {
        if isSelected {
            return Palette.textOnAccent
        }
        return chip.isValid && !lacksKey ? Palette.textPrimary : Palette.danger
    }
}

/// A recipient of an address field of the full editor: its remove button
/// shows on hover, and it can be selected, dragged to another field and
/// right-clicked (`RecipientInteraction`).
struct RecipientChipView: View {
    /// The chip.
    let chip: RecipientChip
    /// Its position in the field.
    let index: Int
    /// The field.
    let field: AddressField
    /// How it acts.
    let interaction: RecipientInteraction
    /// Removes the chip.
    let onRemove: () -> Void
    /// Whether the pointer is over the chip (shows the remove button).
    @State private var hovering: Bool = false

    /// The pill.
    var body: some View {
        let isSelected: Bool = interaction.model.selectedRecipients(in: field).contains(index)
        let showsRemove: Bool = hovering && interaction.model.recipientDrag == nil
        let lacksKey: Bool = interaction.model.lacksKey(chip)
        RecipientPill(chip: chip, isSelected: isSelected, lacksKey: lacksKey, onRemove: showsRemove ? onRemove : nil)
            .recipient(
                interaction, chip: chip, at: index, in: field,
                buttonWidth: showsRemove ? RecipientPill.removeButtonWidth : 0)
            .onHover { hovering = $0 }
            // The remove button shows only on hover; VoiceOver gets the same action.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Self.accessibilityLabel(for: chip) + (lacksKey ? ", no key" : ""))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction(named: "Remove", onRemove)
            .recipientMoveActions(interaction, at: index, in: field)
    }

    /// What VoiceOver reads for a chip.
    ///
    /// - Parameter chip: The chip.
    /// - Returns: Its label; for an invalid entry the label and ", invalid address".
    static func accessibilityLabel(for chip: RecipientChip) -> String {
        chip.isValid ? chip.label : "\(chip.label), invalid address"
    }
}
