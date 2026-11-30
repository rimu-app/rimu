import ShideCore
import SwiftUI

/// One message in the list, after the Figma "Message row": 76 high, radius 8,
/// padding 10/12, three lines 2 apart. Selected rows get bg/selected and a
/// 2 pt accent bar on the left edge. With several rows selected, rows in the
/// selection have bg/selected without the bar ("In selection"); the cursor
/// row keeps the bar, without fill when it was toggled out. A conversation of several messages shows
/// a 12 pt disclosure chevron after its count; clicking it expands or
/// collapses the conversation without selecting the row. With sender
/// avatars on, a 32 pt avatar leads the row and the text is 42 narrower.
struct MessageRowView: View {
    /// The message.
    let row: MessageRow
    /// Whether this row is open in the reading pane.
    let isSelected: Bool
    /// How the row shows multiple selection.
    var selectionLook: SelectionLook?
    /// Whether the row is a search result (Figma "Search result" 6:101: the
    /// sender always Headline, the subject text/primary, the snippet text/secondary).
    var isSearchResult: Bool = false

    /// A row's part in multiple selection.
    struct SelectionLook: Equatable {
        /// Whether it is the cursor row.
        let isCursor: Bool
        /// Whether it is in the selection.
        let inSelection: Bool
        /// Whether any row is selected.
        let selecting: Bool

        /// Whether the row is filled with bg/selected.
        var filled: Bool {
            selecting ? inSelection : isCursor
        }

        /// Whether the row has the 2 pt accent bar (the cursor row).
        var hasBar: Bool {
            isCursor
        }
    }
    /// The account's position for its dot, or `nil` to hide the dot (one account).
    let accountIndex: Int?
    /// Whether the snippet line shows (Settings › Appearance); off makes the row shorter.
    var showsSnippet: Bool = true
    /// Whether the conversation is expanded, or `nil` for a row without children (no chevron).
    var isExpanded: Bool?
    /// Expands or collapses the conversation (a click on the chevron).
    var onToggle: (() -> Void)?

    /// Whether the pointer is over the row.
    @State private var hovering: Bool = false

    /// The sender's avatar at the far left (Figma "Main window, with avatars"),
    /// or `nil` for the row without one.
    var avatar: AvatarSender?
    /// Where the avatar's company logo comes from.
    var logos: SenderLogoStore?

    /// The avatar (32 pt, 10 before the text, top-aligned) when there is
    /// one, then the top line, subject and preview (or search snippet).
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let avatar {
                SenderAvatar(sender: avatar, size: 32, logos: logos)
            }
            lines
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: Self.minimumHeight(showsSnippet: showsSnippet), alignment: .topLeading)
        .background(background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .leading) {
            if selectionLook?.hasBar ?? isSelected {
                Rectangle().fill(Palette.accent).frame(width: 2)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : [.isButton])
    }

    /// Top line, subject and preview (or search snippet), 2 apart.
    private var lines: some View {
        VStack(alignment: .leading, spacing: 2) {
            topLine
            // Sender leads: the subject is Body, text/primary when unread, text/secondary when read.
            Text(MessageFormatting.subject(of: row))
                .font(Typography.body)
                .foregroundStyle(row.isRead && !isSearchResult ? Palette.textSecondary : Palette.textPrimary)
                .lineLimit(1)
                .frame(height: 18)
            if showsSnippet {
                excerpt
            }
        }
    }

    /// The row height: 76 with the snippet line; without it, the padding and
    /// the two 18 pt lines 2 apart (58).
    ///
    /// - Parameter showsSnippet: Whether the snippet line shows.
    /// - Returns: The minimum height.
    static func minimumHeight(showsSnippet: Bool) -> CGFloat {
        showsSnippet ? 76 : 10 + 18 + 2 + 18 + 10
    }

    /// bg/selected when selected, bg/hover under the pointer.
    private var background: Color {
        if selectionLook?.filled ?? isSelected {
            return Palette.selected
        }
        return hovering ? Palette.hover : Color.clear
    }

    /// Unread zigzag, sender, thread count, disclosure chevron, attachment,
    /// star, account dot and time, 6 apart.
    private var topLine: some View {
        HStack(spacing: 6) {
            if !row.isRead {
                ZigzagMark()
            }
            Text(MessageFormatting.sender(of: row))
                .font(row.isRead || isSearchResult ? Typography.headline : Typography.headlineBold)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: 18)
            Spacer(minLength: 6)
            if row.threadCount > 1 {
                Text("\(row.threadCount)")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
                    .accessibilityLabel("\(row.threadCount) messages")
            }
            if let isExpanded {
                IconView(isExpanded ? .chevronDown : .chevronRight, size: 12, color: Palette.textTertiary)
                    .frame(width: 12, height: 12)
                    .contentShape(Rectangle())
                    .highPriorityGesture(TapGesture().onEnded { onToggle?() })
                    .accessibilityHidden(true)
            }
            if row.hasAttachments {
                IconView(.paperclip, size: 12, color: Palette.textTertiary)
                    .accessibilityLabel("Has attachments")
            }
            if row.isStarred {
                IconView(.star, size: 12, color: Palette.warning, facetColor: Palette.warning.opacity(0.35))
                    .accessibilityLabel("Starred")
            }
            if let accountIndex {
                AccountDot(index: accountIndex)
            }
            Text(MessageFormatting.listDate(row.date))
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .monospacedDigit()
                .foregroundStyle(Palette.textTertiary)
                .frame(height: 14)
        }
        .frame(height: 18)
    }

    /// The highlighted search snippet when there is one, else the body preview.
    @ViewBuilder
    private var excerpt: some View {
        if row.snippet.isEmpty {
            Text(row.preview)
                .font(Typography.callout)
                .foregroundStyle(isSearchResult ? Palette.textSecondary : Palette.textTertiary)
                .lineLimit(1)
                .frame(height: 16)
        } else {
            SnippetText(parts: row.snippet)
                .lineLimit(1)
                .frame(height: 16)
        }
    }
}
