import RimuCore
import SwiftUI

/// The Figma "Thread child row" (100:248): one message of an expanded
/// conversation, right under its conversation row. 28 high, radius 8,
/// padding 22 left and 12 right; inside, a line with a 1 pt border/strong
/// guide on its left over the full height (consecutive rows join into one
/// guide), padding 10 left and 6 vertical, 6 apart: the small unread mark,
/// the sender (88 wide; Body, Semibold when unread; "You" for the user's own
/// messages; "Draft" in text/accent for a message in a Drafts mailbox), the
/// snippet (Callout, text/secondary, filling) and the time (Caption,
/// text/tertiary). Selected: bg/selected with the current row's outline
/// (`RowLook.outline`: a 2 pt accent ring with the list focused, else 1 pt
/// border/control), drawn inside; with Increase Contrast every row has an
/// outline. The outline is drawn over the row and moves nothing.
struct ThreadChildRow: View {
    /// What the sender position shows.
    enum SenderLabel: Equatable {
        /// "Draft" in text/accent.
        case draft
        /// A sender name ("You" for the user).
        case sender(String)
    }

    /// The message.
    let message: MessageRow
    /// Whether the message is a draft (it is in a Drafts mailbox).
    var isDraft: Bool = false
    /// Whether this child is selected.
    let isSelected: Bool
    /// The user's own addresses, lower-cased (their messages read "You").
    let ownAddresses: Set<String>
    /// The row's outline (`RowLook.outline`), or `nil` for none.
    var outline: RowLook.Outline?

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The row.
    var body: some View {
        HStack(spacing: Metrics.scaled(6)) {
            if !message.isRead {
                ZigzagMark(size: .small)
                    .scaleEffect(Metrics.factor)
                    .frame(width: Metrics.scaled(6), height: Metrics.scaled(11))
            }
            senderText
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: Metrics.scaled(88), alignment: .leading)
            Text(message.preview)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Metrics.scaled(16))
            Text(MessageFormatting.listDate(message.date))
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .monospacedDigit()
                .foregroundStyle(Palette.faintText(isSelected: isSelected))
                .frame(height: Metrics.scaled(14))
        }
        .padding(.leading, Metrics.scaled(10))
        .padding(.vertical, Metrics.scaled(6))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .leading) {
            Rectangle().fill(Palette.borderStrong).frame(width: 1)
        }
        .padding(.leading, Metrics.scaled(22))
        .padding(.trailing, Metrics.scaled(12))
        .padding(RowLook.inset(outline))
        .frame(height: Metrics.scaled(28) + 2 * RowLook.inset(outline))
        .background(background, in: RoundedRectangle(cornerRadius: Metrics.scaled(8), style: .continuous))
        .rowOutline(outline, cornerRadius: Metrics.scaled(8))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.scaled(8), style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // One element with one composed label.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            RowAccessibility.childLabel(
                for: message, sender: Self.label(of: message, ownAddresses: ownAddresses, isDraft: isDraft)))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : [.isButton])
    }

    /// bg/selected when selected, bg/hover under the pointer.
    private var background: Color {
        if isSelected {
            return Palette.selected
        }
        return hovering ? Palette.hover : Color.clear
    }

    /// The sender position: "Draft" (Body, text/accent) or the sender (Body,
    /// Semibold when unread, text/primary).
    @ViewBuilder
    private var senderText: some View {
        switch Self.label(of: message, ownAddresses: ownAddresses, isDraft: isDraft) {
        case .draft:
            Text("Draft")
                .font(Typography.body)
                .foregroundStyle(Palette.textAccent)
        case .sender(let name):
            Text(name)
                .font(message.isRead ? Typography.body : Typography.headline)
                .foregroundStyle(Palette.textPrimary)
        }
    }

    /// What the sender position shows.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - ownAddresses: The user's addresses, lower-cased.
    ///   - isDraft: Whether the message is a draft.
    /// - Returns: "Draft", or the sender ("You" for the user).
    static func label(of message: MessageRow, ownAddresses: Set<String>, isDraft: Bool) -> SenderLabel {
        isDraft ? .draft : .sender(MessageFormatting.sender(of: message, ownAddresses: ownAddresses))
    }
}
