import RimuCore
import SwiftUI

/// One message in the list, after the Figma "Message row": 76 high, radius 8,
/// padding 10/12, three lines 2 apart. The selected (current) row gets
/// bg/selected and an outline (`RowLook.outline`): a 2 pt accent ring while
/// the list has keyboard focus, a 1 pt border/control outline while focus is
/// elsewhere; with Increase Contrast every row has the 1 pt outline and the
/// current row's is text/primary. The outline is drawn inside, over the row, and
/// moves nothing: the row keeps its height when focus moves. With several
/// rows selected, rows in the selection have bg/selected ("In selection") and
/// a 32 pt accent circle with a check in place of the avatar; the current row
/// keeps its outline, without fill when it was toggled out. A conversation of several messages shows
/// a 12 pt disclosure chevron after its count; clicking it expands or
/// collapses the conversation without selecting the row. A mailbox row leads
/// with the 10x32 "Unread slot" (the zigzag when unread, empty when read, so
/// avatars line up), then the 32 pt avatar when sender avatars are on, then
/// the text (Figma "Message row" 6:78). Search results keep their own row
/// (Figma "Search result" 6:101): padding 12, the mark by the sender, and the
/// folder the message is in after the subject.
/// Everything in the row (text, line heights, padding, gaps, radius, the
/// slot, avatar and icons) grows with the text size (Figma "Text size",
/// the list at Large); the outline keeps its width.
struct MessageRowView: View {
    /// The leading metrics of a mailbox row (Figma "Message row" 6:78).
    enum SlotLayout {
        /// Padding before the slot.
        static let leadingPadding: CGFloat = 6

        /// The padding before the slot, plus an inset for the outline; the
        /// inset is 0 today (`RowLook.inset`), the outline being drawn over the row.
        ///
        /// - Parameter outlineWidth: The row's outline width (0 without one).
        /// - Returns: 6, plus the outline's width.
        static func leading(outlineWidth: CGFloat) -> CGFloat {
            leadingPadding + outlineWidth
        }

        /// The padding before the slot at the active text size (the outline keeps its width).
        ///
        /// - Parameter outlineWidth: The row's outline width (0 without one).
        /// - Returns: The scaled 6, plus the outline's width.
        static func scaledLeading(outlineWidth: CGFloat) -> CGFloat {
            Metrics.scaled(leadingPadding) + outlineWidth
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
    /// Where the message is, for a search result; `nil` shows nothing.
    var folder: ResultFolder?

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
    }
    /// The row's outline (`RowLook.outline`), or `nil` for none.
    var outline: RowLook.Outline?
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
    /// preview (or search snippet), framed, filled and outlined.
    var body: some View {
        let inset: CGFloat = RowLook.inset(outline)
        content
        .padding(.vertical, Metrics.scaled(10) + inset)
        .frame(
            maxWidth: .infinity,
            minHeight: Self.minimumHeight(showsSnippet: showsSnippet, scale: Metrics.factor) + 2 * inset,
            alignment: .topLeading)
        .background(background, in: RoundedRectangle(cornerRadius: Metrics.scaled(8), style: .continuous))
        .rowOutline(outline, cornerRadius: Metrics.scaled(8))
        .clipShape(RoundedRectangle(cornerRadius: Metrics.scaled(8), style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // One element with one composed label, so the fragments and icons inside do not matter.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            RowAccessibility.label(
                for: row, account: accountIndex == nil ? nil : accountName, folder: folder?.title, showsPreview: showsSnippet))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : [.isButton])
    }

    /// A mailbox row: padding 6, the unread slot, 6, the avatar when on, 6,
    /// the text with its own inset 4, padding 12. A search result: padding 12,
    /// the avatar when given (10 before the text), the text.
    @ViewBuilder
    private var content: some View {
        let inset: CGFloat = RowLook.inset(outline)
        if isSearchResult {
            HStack(alignment: .top, spacing: Metrics.scaled(10)) {
                leadingMark
                lines
            }
            .padding(.horizontal, Metrics.scaled(12) + inset)
        } else {
            HStack(alignment: .top, spacing: Metrics.scaled(SlotLayout.gap)) {
                unreadSlot
                leadingMark
                lines
                    .padding(.leading, Metrics.scaled(SlotLayout.contentInset))
            }
            .padding(.leading, SlotLayout.scaledLeading(outlineWidth: inset))
            .padding(.trailing, Metrics.scaled(SlotLayout.trailingPadding) + inset)
        }
    }

    /// The avatar, or the check in its place for a row in a multiple
    /// selection (`RowLook.leading`), or nothing.
    @ViewBuilder
    private var leadingMark: some View {
        let look: SelectionLook? = selectionLook
        switch RowLook.leading(
            hasAvatar: avatar != nil, inSelection: look?.inSelection ?? false, selecting: look?.selecting ?? false)
        {
        case .avatar:
            if let avatar {
                SenderAvatar(sender: avatar, size: Metrics.scaled(32), logos: logos)
            }
        case .check:
            SelectionCheck(size: Metrics.scaled(32))
        case .none:
            EmptyView()
        }
    }

    /// The "Unread slot": 10x32, the large zigzag centred when unread, empty when read.
    private var unreadSlot: some View {
        ZStack {
            if !row.isRead {
                ZigzagMark(size: .large)
                    .scaleEffect(Metrics.factor)
            }
        }
        .frame(width: Metrics.scaled(SlotLayout.slotSize.width), height: Metrics.scaled(SlotLayout.slotSize.height))
    }

    /// Top line, subject and preview (or search snippet), 2 apart.
    private var lines: some View {
        VStack(alignment: .leading, spacing: Metrics.scaled(2)) {
            topLine
            if let folder {
                ResultSubjectLayout(gap: Metrics.scaled(10)) {
                    subject
                    ResultFolderView(folder: folder, color: Palette.faintText(isSelected: isFilled))
                }
            } else {
                subject
            }
            if showsSnippet {
                excerpt
            }
        }
    }

    /// The subject. Sender leads: it is Body, text/primary when unread, text/secondary when read.
    private var subject: some View {
        MatchedText(text: MessageFormatting.subject(of: row), place: row.subject.isEmpty ? nil : .subject, font: Typography.body)
            .foregroundStyle(row.isRead && !isSearchResult ? Palette.textSecondary : Palette.textPrimary)
            .lineLimit(1)
            .frame(height: Metrics.scaled(18))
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
    /// the two 18 pt lines 2 apart (58). Each part grows with the text size.
    ///
    /// - Parameters:
    ///   - showsSnippet: Whether the snippet line shows.
    ///   - scale: The text size's factor (1 at Default).
    /// - Returns: The minimum height.
    static func minimumHeight(showsSnippet: Bool, scale: CGFloat = 1) -> CGFloat {
        /// A part at the factor.
        func part(_ value: CGFloat) -> CGFloat { TextScale.scaled(value, by: scale) }
        return showsSnippet ? part(76) : part(10) + part(18) + part(2) + part(18) + part(10)
    }

    /// Whether the row is drawn on bg/selected (its faint text then takes text/secondary).
    private var isFilled: Bool {
        selectionLook?.filled ?? isSelected
    }

    /// bg/selected when selected, bg/hover under the pointer.
    private var background: Color {
        if isFilled {
            return Palette.selected
        }
        return hovering ? Palette.hover : Color.clear
    }

    /// Sender (after the unread zigzag in a search result only), thread
    /// count, disclosure chevron, the answered and forwarded marks (`RowMark`),
    /// attachment, star, account icon and time, 6 apart.
    private var topLine: some View {
        HStack(spacing: Metrics.scaled(6)) {
            if isSearchResult && !row.isRead {
                ZigzagMark()
                    .scaleEffect(Metrics.factor)
                    .frame(width: Metrics.scaled(8), height: Metrics.scaled(14))
            }
            MatchedText(
                text: MessageFormatting.sender(of: row), place: Self.hasSender(row) ? .sender : nil,
                font: row.isRead || isSearchResult ? Typography.headline : Typography.headlineBold)
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
                .frame(height: Metrics.scaled(18))
            Spacer(minLength: Metrics.scaled(6))
            if row.threadCount > 1 {
                Text("\(row.threadCount)")
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .monospacedDigit()
                    .foregroundStyle(Palette.faintText(isSelected: isFilled))
                    .accessibilityLabel("\(row.threadCount) messages")
            }
            if let isExpanded {
                IconView(isExpanded ? .chevronDown : .chevronRight, size: Metrics.scaled(12), color: Palette.textTertiary)
                    .frame(width: Metrics.scaled(12), height: Metrics.scaled(12))
                    .contentShape(Rectangle())
                    .highPriorityGesture(TapGesture().onEnded { onToggle?() })
                    .accessibilityHidden(true)
            }
            ForEach(RowMark.marks(of: row), id: \.self) { mark in
                RowMarkView(mark: mark, look: RowMark.Look(isCurrent: isSelected, isFilled: isFilled, isRead: row.isRead))
            }
            if row.hasAttachments {
                IconView(.paperclip, size: Metrics.scaled(12), color: Palette.textTertiary)
                    .accessibilityLabel("Has attachments")
            }
            if row.isStarred {
                IconView(.star, size: Metrics.scaled(12), color: Palette.warning, facetColor: Palette.warning.opacity(0.35))
                    .accessibilityLabel("Starred")
            }
            if let accountIndex {
                AccountIconView(index: accountIndex)
                    .scaleEffect(Metrics.factor)
                    .frame(width: Metrics.scaled(16), height: Metrics.scaled(16))
            }
            Text(SnoozeText.rowTime(of: row) ?? MessageFormatting.listDate(row.date))
                .font(Typography.caption)
                .tracking(Typography.captionTracking)
                .monospacedDigit()
                .foregroundStyle(Palette.faintText(isSelected: isFilled))
                .frame(height: Metrics.scaled(14))
        }
        .frame(height: Metrics.scaled(18))
    }

    /// The highlighted search snippet when there is one, else the body preview.
    @ViewBuilder
    private var excerpt: some View {
        if row.snippet.isEmpty {
            Text(row.preview)
                .font(Typography.callout)
                .foregroundStyle(isSearchResult ? Palette.textSecondary : Palette.faintText(isSelected: isFilled))
                .lineLimit(1)
                .frame(height: Metrics.scaled(16))
        } else {
            SnippetText(parts: row.snippet)
                .lineLimit(1)
                .frame(height: Metrics.scaled(16))
        }
    }
}
