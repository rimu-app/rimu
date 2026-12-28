import RimuCore
import SwiftUI

/// A person's details (Figma "Contact details" 751:110105): the card of the
/// note popovers (300 wide, radius 10, bg/elevated, a 1 pt border/subtle,
/// the Popover shadow, padding 6) with the 32 pt avatar, the name (Headline)
/// over the address (Caption, text/tertiary), or the address alone (Body),
/// then a row for each thing known.
struct ContactDetailsCard: View {
    /// What it says.
    let card: ContactCard

    /// The card.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            person
            ForEach(card.rows, id: \.title) { row in
                line(row)
            }
        }
        .padding(6)
        .frame(width: NotePopoverCard<EmptyView>.width, alignment: .leading)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1))
        .compositingGroup()
        .popoverShadow()
        .accessibilityElement(children: .combine)
    }

    /// The avatar and who it is. The avatar never asks for a logo.
    private var person: some View {
        HStack(spacing: 10) {
            SenderAvatar(sender: AvatarSender(name: card.name, email: card.email), size: Metrics.scaled(32))
            VStack(alignment: .leading, spacing: 1) {
                if let name = card.name {
                    Text(name)
                        .font(Typography.headline)
                        .foregroundStyle(Palette.textPrimary)
                        .frame(minHeight: Metrics.scaled(18))
                    Text(card.email)
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .truncationMode(.middle)
                } else {
                    Text(card.email)
                        .font(Typography.body)
                        .foregroundStyle(Palette.textPrimary)
                        .truncationMode(.middle)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
    }

    /// One row: what it is, and its value at the right.
    ///
    /// - Parameter row: The row.
    /// - Returns: The row's view.
    private func line(_ row: ContactCard.Row) -> some View {
        HStack(spacing: 8) {
            Text(row.title)
                .font(Typography.body)
                .foregroundStyle(row.value == nil ? Palette.textTertiary : Palette.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.scaled(18))
            if let value = row.value {
                Text(value)
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize()
            }
        }
        .lineLimit(1)
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
    }
}
