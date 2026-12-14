import RimuCore
import SwiftUI

/// One message in the list, after the Figma "Message row": 76 high, radius 8,
/// padding 10/12, three lines 2 apart. Selected rows get bg/selected and a
/// 2 pt accent bar on the left edge. With several rows selected, rows in the
/// selection have bg/selected without the bar ("In selection"); the cursor
/// row keeps the bar, without fill when it was toggled out. A conversation of several messages shows
/// a 12 pt disclosure chevron after its count; clicking it expands or
/// collapses the conversation without selecting the row. A mailbox row leads
/// with the 10x32 "Unread slot" (the zigzag when unread, empty when read, so
/// avatars line up), then the 32 pt avatar when sender avatars are on, then
/// the text (Figma "Message row" 6:78). Search results keep their own row
/// (Figma "Search result" 6:101): padding 12, the mark by the sender.
struct MessageRowView: View {
    /// The leading metrics of a mailbox row (Figma "Message row" 6:78).
    enum SlotLayout {
        /// Padding before the slot.
        static let leadingPadding: CGFloat = 6
        /// The cursor row's accent bar, which the slot sits inside: Figma's
        /// inside stroke takes part in the layout, so a barred row's content is 2 further right.
        static let barWidth: CGFloat = 2

        /// The padding before the slot.
        ///
        /// - Parameter hasBar: Whether the row draws the 2 pt accent bar.
        /// - Returns: 6, or 8 behind the bar.
        static func leading(hasBar: Bool) -> CGFloat {
            hasBar ? leadingPadding + barWidth : leadingPadding
        }
        /// Padding after the content.
        static let trailingPadding: CGFloat = 12
        /// The unread slot.
        static let slotSize: CGSize = CGSize(width: 10, height: 32)
        /// Between the slot, the avatar and the content.
        static let gap: CGFloat = 6
        /// The content column's own left padding.
        static let contentInset: CGFloat = 4
    }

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
    /// The account's position for its icon, or `nil` to hide the icon (one account).
    let accountIndex: Int?
    /// The account's name, read by VoiceOver where the row shows the account's icon.
    var accountName: String?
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

    /// The leading part (the unread slot and avatar for a mailbox row, the
    /// avatar alone for a search result), then the top line, subject and
    /// preview (or search snippet), framed, filled and barred.
    var body: some View {
        content
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: Self.minimumHeight(showsSnippet: showsSnippet), alignment: .topLeading)
        .background(background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .leading) {
            if hasBar {
                Rectangle().fill(Palette.accent).frame(width: 2)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // One element with one composed label, so the fragments and icons inside do not matter.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            RowAccessibility.label(
                for: row, account: accountIndex == nil ? nil : accountName, showsPreview: showsSnippet))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : [.isButton])
    }

    /// A mailbox row: padding 6, the unread slot, 6, the avatar when on, 6,
    /// the text with its own inset 4, padding 12. A search result: padding 12,
    /// the avatar when given (10 before the text), the text.
    @ViewBuilder
    private var content: some View {
        if isSearchResult {
            HStack(alignment: .top, spacing: 10) {
                if let avatar {
                    SenderAvatar(sender: avatar, size: 32, logos: logos)
                }
                lines
            }
            .padding(.horizontal, 12)
        } else {
            HStack(alignment: .top, spacing: SlotLayout.gap) {
                unreadSlot
                if let avatar {
                    SenderAvatar(sender: avatar, size: 32, logos: logos)
                }
                lines
                    .padding(.leading, SlotLayout.contentInset)
            }
            .padding(.leading, SlotLayout.leading(hasBar: hasBar))
            .padding(.trailing, SlotLayout.trailingPadding)
        }
    }

    /// Whether the row draws the 2 pt accent bar on its left edge (the cursor row).
    private var hasBar: Bool {
        selectionLook?.hasBar ?? isSelected
    }

    /// The "Unread slot": 10x32, the large zigzag centred when unread, empty when read.
    private var unreadSlot: some View {
        ZStack {
            if !row.isRead {
                ZigzagMark(size: .large)
            }
        }
        .frame(width: SlotLayout.slotSize.width, height: SlotLayout.slotSize.height)
    }

    /// Top line, subject and preview (or search snippet), 2 apart.
    private var lines: some View {
        VStack(alignment: .leading, spacing: 2) {
            topLine
            // Sender leads: the subject is Body, text/primary when unread, text/secondary when read.
            MatchedText(text: MessageFormatting.subject(of: row), place: row.subject.isEmpty ? nil : .subject, font: Typography.body)
                .foregroundStyle(row.isRead && !isSearchResult ? Palette.textSecondary : Palette.textPrimary)
                .lineLimit(1)
                .frame(height: 18)
            if showsSnippet {
                excerpt
            }
        }
    }

    /// Whether the row shows a real sender (a name or an address), not the
    /// "(no sender)" placeholder, which a search never matches.
    ///
    /// - Parameter row: The message.
    /// - Returns: `true` with a name or an address.
    static func hasSender(_ row: MessageRow) -> Bool {
        row.fromName?.isEmpty == false || row.fromEmail?.isEmpty == false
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

    /// Sender (after the unread zigzag in a search result only), thread
    /// count, disclosure chevron, attachment, star, account icon and time, 6 apart.
    private var topLine: some View {
        HStack(spacing: 6) {
            if isSearchResult && !row.isRead {
                ZigzagMark()
            }
            MatchedText(
                text: MessageFormatting.sender(of: row), place: Self.hasSender(row) ? .sender : nil,
                font: row.isRead || isSearchResult ? Typography.headline : Typography.headlineBold)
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
                AccountIconView(index: accountIndex)
            }
            Text(SnoozeText.rowTime(of: row) ?? MessageFormatting.listDate(row.date))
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
