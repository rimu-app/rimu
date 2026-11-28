import ShideCore
import SwiftUI

/// One message in the list: sender, subject, preview or snippet, date and marks.
struct MessageRowView: View {
    /// The message.
    let row: MessageRow
    /// Whether this row is open in the reading pane.
    let isSelected: Bool

    /// Three lines with a left accent bar when selected.
    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(isSelected ? Palette.accent : Color.clear)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 2) {
                topLine
                Text(MessageFormatting.subject(of: row))
                    .font(row.isRead ? Typography.body : Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                excerpt
            }
            .padding(.vertical, 8)
            .padding(.leading, 9)
            .padding(.trailing, 12)
        }
        .background(isSelected ? Palette.selected : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Unread zigzag, sender, attachment and star marks, and the date.
    private var topLine: some View {
        HStack(spacing: 6) {
            if !row.isRead {
                ZigzagMark()
            }
            Text(MessageFormatting.sender(of: row))
                .font(row.isRead ? Typography.body : Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if row.hasAttachments {
                Image(systemName: "paperclip")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .accessibilityLabel("Has attachments")
            }
            if row.isStarred {
                Image(systemName: "star.fill")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.warning)
                    .accessibilityLabel("Starred")
            }
            Text(MessageFormatting.listDate(row.date))
                .font(Typography.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.textTertiary)
        }
    }

    /// The highlighted search snippet when there is one, else the body preview.
    @ViewBuilder
    private var excerpt: some View {
        if row.snippet.isEmpty {
            Text(row.preview)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
        } else {
            SnippetText(parts: row.snippet)
                .lineLimit(2)
        }
    }
}
