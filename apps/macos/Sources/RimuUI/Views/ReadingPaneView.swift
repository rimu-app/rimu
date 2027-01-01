import RimuCore
import SwiftUI

/// The reading pane, after the Figma "Reading pane": bg/surface, padding 24
/// top and 40 at the sides (200 in a mail tab and 48 in a message window,
/// the same view over their own readers); the thread header ("N messages" in its meta line),
/// then the conversation in a card (radius 10, border/subtle): earlier
/// messages as one-line rows, expanded ones with their From row, remote
/// content note, body and attachments; replies and forwards still waiting
/// to go out as "Outgoing message" rows at the end of the card (counted in
/// "N messages"); then the quick reply. Each expanded
/// body hugs its measured height and the pane scrolls as one document. Once
/// `n`/`p` moved the focus, the focused message has a 2 pt accent bar on its
/// left edge and its header is scrolled into view. Once the thread header's
/// buttons would scroll away, `PinnedMessageHeader` keeps them, and the Reply
/// of the message being read, at the top of the pane. `⌘F` puts `FindBar`
/// above it all.
struct ReadingPaneView: View {
    /// The side padding of the mailbox tab's pane.
    static let mailboxSidePadding: CGFloat = 40
    /// The side padding of a mail tab's pane.
    static let mailTabSidePadding: CGFloat = 200
    /// The side padding of a message window's pane.
    static let messageWindowSidePadding: CGFloat = 48

    /// The main window model.
    let model: AppModel
    /// The reader shown: the mailbox tab's or a mail tab's.
    let reader: ReaderModel
    /// The horizontal padding around the conversation.
    var sidePadding: CGFloat = ReadingPaneView.mailboxSidePadding
    /// Whether the window shows titles under icons.
    @Environment(\.showsIconTitles) private var showsIconTitles: Bool
    /// The top of the first expanded message in the visible area.
    @State private var anchorOffset: CGFloat = 0
    /// The visible area's height.
    @State private var viewportHeight: CGFloat = 0
    /// Where to put the first expanded message after an unfold (a fraction of the visible height).
    @State private var pendingAnchor: CGFloat?
    /// Where the focused header is and whether `n`/`p` still keep it in view
    /// (a plain object, so its frequent updates never redraw the pane).
    @State private var focusTracker: FocusScrollTracker = FocusScrollTracker()
    /// Whether the thread header's buttons have reached the top, so the pinned header shows.
    @State private var showsPinnedHeader: Bool = false
    /// The expanded messages whose top has gone under the pinned header.
    @State private var passedIDs: [UInt64] = []

    /// The state-dependent content on the surface colour, below the find bar
    /// while words are being found, with the link
    /// destination label at its bottom-left (12 from the edges) while a link
    /// in a message body is hovered or focused.
    var body: some View {
        VStack(spacing: 0) {
            if reader.find.isOpen {
                FindBar(find: reader.find, sidePadding: sidePadding) { model.leaveFind(reader.find) }
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Palette.surface)
        .environment(\.searchHighlight, reader.highlight)
        .overlay(alignment: .bottomLeading) {
            if let destination = reader.linkHover.shown {
                LinkDestinationLabel(destination: destination)
                    .padding(.leading, 12)
                    .padding(.bottom, 12)
            }
        }
    }

    /// The pane for each reader state.
    @ViewBuilder
    private var content: some View {
        switch reader.state {
        case .empty where model.keepsEmptyReaderQuiet:
            // The list says why there is nothing.
            Color.clear
        case .empty where model.firstSync?.isDone == true:
            NewestMailReadyView(preset: model.keymap.preset)
        case .empty:
            EmptyStateView(
                icon: .mail,
                title: "No message selected",
                message: model.list.rows.isEmpty ? nil : "Press J or K to move through the list."
            )
        case .loading(let row):
            pane(row, count: max(1, Int(row.threadCount))) {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
        case .thread(let row, let all):
            let messages: [ThreadMessage] = reader.visibleMessages
            let anchorID: UInt64? = messages.first { $0.isExpanded }?.id
            let outgoing: [OutboxEntry] = reader.outgoing
            pane(row, count: all.count + outgoing.count) {
                if !reader.foldedIDs.isEmpty {
                    OlderMessagesRow(
                        summary: FoldedMessagesSummary(folded: reader.foldedMessages),
                        coloredAvatars: model.appearance.showsSenderAvatars
                    ) {
                        unfold(keeping: anchorID)
                    }
                }
                ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                    // One container per message: a `Group` would give the zero-height
                    // anchor its own separator line (seen above the first message).
                    VStack(alignment: .leading, spacing: 0) {
                        if message.id == anchorID {
                            // Where the first expanded message starts, to keep it in place on unfold.
                            Color.clear.frame(height: 0)
                                .id(Self.anchorScrollID)
                                .background(GeometryReader { geometry in
                                    Color.clear.preference(
                                        key: AnchorOffsetKey.self, value: geometry.frame(in: .named(Self.viewportSpace)).minY)
                                })
                        }
                        if message.isExpanded {
                            ExpandedMessageView(model: model, reader: reader, message: message) {
                                let id: UInt64 = message.id
                                model.startToggling(id)
                            }
                        } else {
                            CollapsedMessageRow(
                                message: message.message, ownAddresses: model.ownAddresses,
                                coloredAvatar: model.appearance.showsSenderAvatars,
                                isDraft: model.isDraft(message.message)
                            ) {
                                let id: UInt64 = message.id
                                model.startExpanding(id)
                            }
                        }
                    }
                    .background(alignment: .top) {
                        // The header area n/p scroll into view on arrival; the focused
                        // one reports where it is, for the scroll decision.
                        Color.clear.frame(height: Self.headerScrollHeight)
                            .id(Self.messageScrollID(message.id))
                    }
                    .background(GeometryReader { geometry in
                        // The whole message's frame: the focused one reports it.
                        let frame: CGRect = geometry.frame(in: .named(Self.viewportSpace))
                        Color.clear.preference(
                            key: FocusHeaderKey.self,
                            value: reader.focusedID == message.id
                                ? FocusHeaderFrame(id: message.id, top: frame.minY, height: frame.height)
                                : nil)
                            .preference(
                                key: PassedMessagesKey.self,
                                value: message.isExpanded && frame.minY <= PinnedHeader.readingTop ? [message.id] : [])
                    })
                    .overlay(alignment: .leading) {
                        // Figma 141:12637: a 2 pt accent/default bar on the focused message's
                        // left edge, full height, once n/p were used in this thread.
                        if reader.showsFocus && reader.focusedID == message.id {
                            FocusBar(
                                top: index == 0 && reader.foldedIDs.isEmpty ? Self.cardRadius : 0,
                                bottom: index == messages.count - 1 && outgoing.isEmpty ? Self.cardRadius : 0)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if index < messages.count - 1 {
                            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
                        }
                    }
                    // An open trackers, (i) or remote content popover may reach over the messages below.
                    .zIndex(
                        reader.trackersPopover == message.id || reader.whyPopover == message.id
                            || reader.remoteContentPopover == message.id ? 1 : 0)
                }
                // Replies and forwards still waiting to go out: the card's last rows.
                ForEach(Array(outgoing.enumerated()), id: \.element.id) { index, entry in
                    OutgoingMessageRow(
                        entry: entry, sender: model.outgoingSender(entry),
                        coloredAvatar: model.appearance.showsSenderAvatars, isLast: index == outgoing.count - 1,
                        status: { date in model.outgoingStatus(entry, at: date) }
                    ) { link in
                        let id: Int64 = entry.id
                        model.startOutgoingLink(link, for: id)
                    }
                }
            }
        case .failed(let row, let reason):
            pane(row, count: 1) {
                EmptyStateView(icon: .alert, title: "This conversation could not be shown", message: reason)
                    .frame(minHeight: 160)
            }
        }
    }

    /// The scrolling pane: header, the card around `content`, the quick reply.
    ///
    /// - Parameters:
    ///   - row: The list row.
    ///   - count: Messages in the conversation.
    ///   - content: The card's rows.
    /// - Returns: The pane.
    private func pane<Content: View>(_ row: MessageRow, count: Int, @ViewBuilder content: () -> Content) -> some View {
        let rows: Content = content()
        let viewport: String = Self.viewportSpace
        let translatedSubject: String? = model.subjectInPlaceOfRow(in: reader)
        let pinnedTop: CGFloat = PinnedHeader.headerTop(titled: showsIconTitles)
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ThreadHeader(
                        model: model, row: row, messageCount: count,
                        translatedSubject: translatedSubject, isPinned: showsPinnedHeader)
                        .onGeometryChange(for: Bool.self, of: { geometry in
                            geometry.frame(in: .named(viewport)).minY <= pinnedTop
                        }) { showsPinnedHeader = $0 }
                    VStack(alignment: .leading, spacing: 0) {
                        rows
                    }
                    // Not clipped: the web views inside must not sit under a clip
                    // shape. The "Older messages" row rounds its own top corners.
                    .overlay(
                        RoundedRectangle(cornerRadius: Self.cardRadius, style: .continuous)
                            .strokeBorder(Palette.borderSubtle, lineWidth: 1)
                    )
                    // The signature and encryption popovers and the "More" menu, above
                    // the border; while one is open the card is above the reply bar too.
                    .drawsCardPopovers()
                    .zIndex(
                        reader.signingPopover != nil || reader.encryptionPopover != nil || reader.messageMenu != nil ? 1 : 0)
                    QuickReplyBar(model: model, reader: reader, paneHeight: viewportHeight)
                        .padding(.top, 16)
                        .id(Self.quickReplyScrollID)
                        .onGeometryChange(for: QuickReplyFrame.self, of: { geometry in
                            let frame: CGRect = geometry.frame(in: .named(viewport))
                            return QuickReplyFrame(bottom: frame.maxY, height: frame.height)
                        }) { frame in
                            let old: QuickReplyFrame? = focusTracker.quickReplyFrame
                            focusTracker.quickReplyFrame = frame
                            // The open box grew (a new line, recipients wrapping, an
                            // attachment) under a reader who could see its end.
                            if let old, Self.isWriting(reader.quickReply),
                                QuickReplyFollow.followsGrowth(
                                    oldBottom: old.bottom, oldHeight: old.height, newHeight: frame.height,
                                    viewportHeight: focusTracker.viewportHeight)
                            {
                                scrollToEnd(proxy)
                            }
                        }
                }
                .padding(.top, 24)
                .padding(.horizontal, sidePadding)
                .padding(.bottom, 24)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    focusTracker.contentHeight = height
                    // A body loaded or was measured (scrolling never changes this height).
                    if focusTracker.quickReplyOpening {
                        keepQuickReplyInView(proxy)
                    } else if focusTracker.pendingID != nil {
                        keepFocusInView(proxy)
                    }
                }
                // The very end of the content, below the bottom padding: what
                // an open quick reply scrolls to, so all of it is visible.
                Color.clear.frame(height: 0).id(Self.endScrollID)
                    .background(
                        QuickReplyTextObserver(reader: reader) {
                            // The text changed: bring the Send row back when the
                            // reader had scrolled it out of view.
                            let tracker: FocusScrollTracker = focusTracker
                            DispatchQueue.main.async {
                                if Self.isWriting(reader.quickReply),
                                    QuickReplyFollow.followsTyping(
                                        bottom: tracker.quickReplyFrame?.bottom, viewportHeight: tracker.viewportHeight)
                                {
                                    proxy.scrollTo(Self.endScrollID, anchor: .bottom)
                                }
                            }
                        })
            }
            .scrollIndicators(.automatic)
            // The scroll bar starts below the pinned header.
            .contentMargins(.top, showsPinnedHeader ? PinnedHeader.height : 0, for: .scrollIndicators)
            .coordinateSpace(name: Self.viewportSpace)
            .overlay(alignment: .top) {
                if showsPinnedHeader {
                    PinnedMessageHeader(
                        model: model, reader: reader, row: row,
                        subject: translatedSubject ?? MessageFormatting.subject(of: row), message: messageBeingRead,
                        sidePadding: sidePadding)
                }
            }
            // Outside the scroll view, which would cut off the quick reply's list of keys.
            .drawsEncryptionKeys()
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                viewportHeight = height
                focusTracker.viewportHeight = height
            }
            .onPreferenceChange(AnchorOffsetKey.self) { anchorOffset = $0 }
            .onPreferenceChange(PassedMessagesKey.self) { passedIDs = $0 }
            .onPreferenceChange(FocusHeaderKey.self) { frame in
                let arrived: Bool = frame?.id != focusTracker.header?.id
                focusTracker.header = frame
                // The focused message's header was just laid out for the first time.
                if arrived, let id = frame?.id, id == focusTracker.pendingID {
                    keepFocusInView(proxy)
                }
            }
            .onChange(of: reader.focusMoves) { _, _ in
                focusTracker.pendingID = reader.focusedID
                guard reader.focusedID != nil else {
                    return
                }
                keepFocusInView(proxy)
            }
            .onChange(of: Self.quickReplyOpenings(reader.quickReply)) { _, openings in
                guard openings != nil else {
                    return
                }
                // The box opened: scroll so all of it is visible, and keep it
                // so while it finishes laying out. This wins over keeping the
                // focused message's header at the top.
                focusTracker.pendingID = nil
                focusTracker.quickReplyOpening = true
                keepQuickReplyInView(proxy)
            }
            .onChange(of: pendingAnchor) { _, fraction in
                guard let fraction else {
                    return
                }
                pendingAnchor = nil
                // After the inserted rows are laid out, put the expanded message back where it was.
                DispatchQueue.main.async {
                    proxy.scrollTo(Self.anchorScrollID, anchor: UnitPoint(x: 0, y: fraction))
                }
            }
        }
    }

    /// The message the pinned header is about (`PinnedHeader.messageID`).
    private var messageBeingRead: MessageRow? {
        let expanded: [ThreadMessage] = reader.visibleMessages.filter(\.isExpanded)
        let id: UInt64? = PinnedHeader.messageID(expanded: expanded.map(\.id), passed: passedIDs)
        return expanded.first { $0.id == id }?.message
    }

    /// After the current layout pass, scroll to the end of the content so an
    /// open quick reply is visible down to its Send row, and stop following
    /// once the layout has not changed for `focusSettleSeconds`.
    ///
    /// - Parameter proxy: The pane's scroll proxy.
    private func keepQuickReplyInView(_ proxy: ScrollViewProxy) {
        let tracker: FocusScrollTracker = focusTracker
        tracker.quickReplyGeneration += 1
        let generation: Int = tracker.quickReplyGeneration
        DispatchQueue.main.async {
            guard tracker.quickReplyOpening else {
                return
            }
            proxy.scrollTo(Self.endScrollID, anchor: .bottom)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.focusSettleSeconds) {
            if generation == tracker.quickReplyGeneration {
                tracker.quickReplyOpening = false
            }
        }
    }

    /// After the current layout pass, scroll to the end of the content (not
    /// animated, so Reduce Motion needs no special case).
    ///
    /// - Parameter proxy: The pane's scroll proxy.
    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            proxy.scrollTo(Self.endScrollID, anchor: .bottom)
        }
    }

    /// Whether a quick reply is open as the box (not the idle row).
    ///
    /// - Parameter quick: The reader's quick reply.
    /// - Returns: `true` while the box shows.
    static func isWriting(_ quick: QuickReplyModel?) -> Bool {
        guard let quick else {
            return false
        }
        return quick.isOpen && quick.isEditing
    }

    /// After the current layout pass, scroll so that as much as possible of
    /// the pending focused message shows (`FocusScroll`: whole when it fits,
    /// else from its top), and end the pending focus once the layout has not
    /// changed for `focusSettleSeconds`.
    ///
    /// - Parameter proxy: The pane's scroll proxy.
    private func keepFocusInView(_ proxy: ScrollViewProxy) {
        let tracker: FocusScrollTracker = focusTracker
        tracker.generation += 1
        let generation: Int = tracker.generation
        DispatchQueue.main.async {
            guard let id = tracker.pendingID else {
                return
            }
            // Not laid out yet: the header's first report runs this again.
            if let header = tracker.header, header.id == id {
                switch FocusScroll.action(
                    viewportHeight: tracker.viewportHeight, messageTop: header.top, messageHeight: header.height,
                    headerHeight: Self.headerScrollHeight, topInset: PinnedHeader.height)
                {
                case .none:
                    break
                case .alignTop(let anchorY):
                    proxy.scrollTo(Self.messageScrollID(id), anchor: UnitPoint(x: 0, y: anchorY))
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.focusSettleSeconds) {
            if generation == tracker.generation {
                tracker.pendingID = nil
            }
        }
    }

    /// Show the folded messages, keeping the first expanded message where it
    /// is on screen (the rows appear above it).
    ///
    /// - Parameter anchorID: The first expanded message, if any.
    private func unfold(keeping anchorID: UInt64?) {
        if anchorID != nil, viewportHeight > 0 {
            pendingAnchor = anchorOffset / viewportHeight
        }
        reader.unfold()
    }

    /// How many times an open quick reply asked for the keyboard; `nil` while
    /// there is none or it is closed. A change to a number is the box opening
    /// (`r`, `a`, `f`, a click on the idle field), when the pane scrolls
    /// down to it whatever is in view (afterwards `QuickReplyFollow` decides): a saved draft restored into the closed idle row
    /// when a conversation opens must leave the pane where it is.
    ///
    /// - Parameter quick: The reader's quick reply.
    /// - Returns: The count, or `nil`.
    static func quickReplyOpenings(_ quick: QuickReplyModel?) -> Int? {
        guard let quick, quick.isOpen else {
            return nil
        }
        return quick.focusRequests
    }

    /// The corner radius of the conversation card.
    static let cardRadius: CGFloat = 10

    /// The height of a message's top that `n`/`p` keep visible (its From row with padding).
    static var headerScrollHeight: CGFloat { Metrics.scaled(56) }

    /// How long the layout must stay unchanged after `n`/`p` before bodies
    /// loading or growing stop pulling the focused header back into view.
    static let focusSettleSeconds: Double = 2

    /// The scroll id of a message's header area.
    ///
    /// - Parameter id: The message.
    /// - Returns: The id.
    static func messageScrollID(_ id: UInt64) -> String {
        "reading-pane.message.\(id)"
    }

    /// The scroll id of the quick reply under the conversation.
    static let quickReplyScrollID: String = "reading-pane.quick-reply"
    /// Scroll id of the end of the pane's content (below the bottom padding).
    static let endScrollID: String = "reading-pane.end"

    /// The scroll id of the marker at the top of the first expanded message.
    static let anchorScrollID: String = "reading-pane.anchor"
    /// The coordinate space of the scroll view's visible area.
    static let viewportSpace: String = "reading-pane.viewport"
}

/// The focused message's 2 pt accent/default bar on its left edge, full
/// height; at the card's first or last message it follows the card's corner.
struct FocusBar: View {
    /// The card radius at the message's top-left corner (0 inside the card).
    let top: CGFloat
    /// The card radius at the message's bottom-left corner (0 inside the card).
    let bottom: CGFloat

    /// The bar.
    var body: some View {
        UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: 0, topTrailingRadius: 0,
            style: .continuous
        )
        .fill(Palette.accent)
        .mask(alignment: .leading) {
            Rectangle().frame(width: 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Where the quick reply lies in the reading pane's visible area.
struct QuickReplyFrame: Equatable {
    /// Its bottom, in the visible area's coordinates.
    let bottom: CGFloat
    /// Its height.
    let height: CGFloat
}

/// Reports every change of the open quick reply's text. A view of its own,
/// so that reading the text never redraws the reading pane.
struct QuickReplyTextObserver: View {
    /// The reader whose quick reply is watched.
    let reader: ReaderModel
    /// Called after the text changed.
    let onChange: () -> Void

    /// Nothing visible.
    var body: some View {
        Color.clear
            .onChange(of: reader.quickReply?.userText) { _, _ in
                onChange()
            }
    }
}

/// The top of the first expanded message in the reading pane's visible area.
struct AnchorOffsetKey: PreferenceKey {
    /// No marker: zero.
    static let defaultValue: CGFloat = 0

    /// Keep the latest value.
    ///
    /// - Parameters:
    ///   - value: The value so far.
    ///   - nextValue: The next one.
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Where the focused message lies in the reading pane's visible area.
struct FocusHeaderFrame: Equatable {
    /// The focused message.
    let id: UInt64
    /// The top of the message, in the visible area's coordinates.
    let top: CGFloat
    /// The whole message's height (header and body), as laid out so far.
    let height: CGFloat
}

/// The focused message's header frame (only that message reports one).
struct FocusHeaderKey: PreferenceKey {
    /// No focused message laid out: `nil`.
    static let defaultValue: FocusHeaderFrame? = nil

    /// Keep the one reported value among the messages' `nil`s.
    ///
    /// - Parameters:
    ///   - value: The value so far.
    ///   - nextValue: The next one.
    static func reduce(value: inout FocusHeaderFrame?, nextValue: () -> FocusHeaderFrame?) {
        if let next: FocusHeaderFrame = nextValue() {
            value = next
        }
    }
}

/// The Figma "Collapsed message": padding 10/16, 10 apart; a 24 pt initials
/// avatar, the sender (Body Medium), the preview (Body, text/tertiary, filling)
/// and the date (Caption). A draft reads "Draft" (text/accent) in place of the
/// sender, as in the list. Clicking expands it (a draft reopens in compose).
struct CollapsedMessageRow: View {
    /// The message.
    let message: MessageRow
    /// The user's addresses, lower-cased (their messages read "You").
    var ownAddresses: OwnAddresses = []
    /// Whether the avatar has the sender's colour (sender avatars on; the
    /// 24 pt avatar shows initials only, no logo: the frame shows none at 24).
    var coloredAvatar: Bool = false
    /// Whether the message is a draft that was never sent.
    var isDraft: Bool = false
    /// Expands it.
    let onExpand: () -> Void

    /// The sender position's text: "Draft", or the sender ("You" for the user).
    private var senderLabel: String {
        isDraft ? "Draft" : MessageFormatting.sender(of: message, ownAddresses: ownAddresses)
    }

    /// Whether the message is the user's own (its sender reads "You", which
    /// a search never matches).
    private var isOwn: Bool {
        message.fromEmail.map { ownAddresses.contains($0) } ?? false
    }

    /// The one-line row.
    var body: some View {
        Button(action: onExpand) {
            HStack(spacing: 10) {
                SenderAvatar(
                    sender: AvatarSender(
                        name: message.fromName, email: message.fromEmail,
                        isOwn: message.fromEmail.map { ownAddresses.contains($0) } ?? false),
                    size: Metrics.scaled(24),
                    style: coloredAvatar
                        ? .colored
                        : .plain(MessageFromRow.initials(of: MessageFormatting.sender(of: message, ownAddresses: ownAddresses))))
                MatchedText(
                    text: senderLabel,
                    place: isDraft || isOwn || !MessageRowView.hasSender(message) ? nil : .sender,
                    font: Typography.bodyMedium
                )
                    .foregroundStyle(isDraft ? Palette.textAccent : Palette.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                if !message.isRead {
                    ZigzagMark()
                }
                MatchedText(text: message.preview, place: .body, font: Typography.body)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(MessageFormatting.listDate(message.date))
                    .font(Typography.caption)
                    .tracking(Typography.captionTracking)
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isDraft ? "Continue writing this draft" : "Show this message")
        .accessibilityLabel("\(senderLabel), \(message.preview)")
    }
}

/// An expanded message of the conversation (Figma "Message (expanded)"):
/// padding 16/16/20/16, 14 apart; the From row (clicking it collapses the
/// message in a conversation, and it has the "Show Original" button when the
/// body is one that gets darkened and the "Simplify" button for HTML mail;
/// a message whose document is not the one its choice asks for, simplified
/// or as sent, is rendered again, and it has the "Remote content" button
/// in the note's place for an always-loaded sender), the remote content note, the translation
/// note (mail in a language the user does not read), the fitted body
/// (light-only HTML in the dark appearance is darkened, or on the light paper
/// card when the setting is off or the original was asked for, see
/// `BodyPaper`) and the attachments. Shown by the mailbox tab's reader and by mail tabs.
struct ExpandedMessageView: View {
    /// The main window model.
    let model: AppModel
    /// The reader showing the message (the mailbox tab's or a mail tab's).
    let reader: ReaderModel
    /// The message.
    let message: ThreadMessage
    /// Collapses the message (a click on its From row); `nil` where it cannot collapse.
    var onCollapse: (() -> Void)?
    /// The pane's appearance (light-only HTML is darkened or on paper in the dark one).
    @Environment(\.colorScheme) private var colorScheme: ColorScheme

    /// The colour set the pane is drawn with.
    private var activeSet: ColorSet {
        ActiveTheme.shared.theme.set(for: colorScheme == .dark ? .dark : .light)
    }

    /// Whether the message's original is shown, for the From row's "Show
    /// Original" button; `nil` (no button) unless the body is loaded and is
    /// one that gets darkened (`BodyPaper.offersOriginal`); never for a
    /// message shown simplified, which is in the app's own colours.
    private var showsOriginal: Bool? {
        guard case .loaded(let rendered) = message.body,
            SimplifiedChoices.buttonState(body: rendered, wantsSimplified: wantsSimplified) != true,
            BodyPaper.offersOriginal(
                activeSet: activeSet, needsLightPaper: rendered.needsLightPaper,
                setting: model.appearance.darkensLightEmails)
        else { return nil }
        return model.originals.showsOriginal(message.id)
    }

    /// The message's loaded body, or `nil` while there is none.
    private var loadedBody: RenderedBody? {
        guard case .loaded(let rendered) = message.body else { return nil }
        return rendered
    }

    /// Whether the message should be shown simplified: its own choice, else
    /// the Reading preference (`SimplifiedChoices`).
    private var wantsSimplified: Bool {
        model.simplified.isSimplified(message.id)
    }

    /// Whether the message is shown simplified, for the From row's
    /// "Simplify" button; `nil` (no button) unless the body is loaded and
    /// is HTML. It follows the choice at once; the document follows when
    /// it has been rendered again.
    private var isSimplified: Bool? {
        SimplifiedChoices.buttonState(body: loadedBody, wantsSimplified: wantsSimplified)
    }

    /// Whether the loaded document is not the one the choice asks for: an
    /// HTML message whose document is simplified when it should be as sent,
    /// or the other way round.
    private var needsOtherLayout: Bool {
        SimplifiedChoices.needsOtherLayout(body: loadedBody, wantsSimplified: wantsSimplified)
    }

    /// The message's remote content note where it shows in the From row
    /// (the sender is always loaded), for the row's "Remote content"
    /// button; `nil` (no button) when it shows as the line or not at all,
    /// or the body is not loaded.
    private var senderRowNote: RemoteContentNote? {
        guard let loadedBody else { return nil }
        let note: RemoteContentNote = RemoteContentNote(body: loadedBody)
        switch note.place {
        case .senderRow:
            return note
        case .banner, .hidden:
            return nil
        }
    }

    /// The From row's tooltip: "Click to collapse" in a conversation, where
    /// a click on the row collapses the message; else none.
    private var collapseTooltip: String {
        onCollapse != nil && reader.state.messages.count > 1 ? "Click to collapse" : ""
    }

    /// The message's parts.
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MessageFromRow(
                model: model, reader: reader, row: message.message, details: message.details,
                showsOriginal: showsOriginal, isSimplified: isSimplified, remoteContent: senderRowNote,
                rowTooltip: collapseTooltip)
                // Not a content shape on the row: that would keep every click inside
                // the row's rectangle, and the "Unsubscribe" popover hanging below
                // it would get none. Nor a tooltip on the row: it would replace the
                // tooltips of the row's buttons.
                .onRowTap(tooltip: collapseTooltip) {
                    onCollapse?()
                }
                // Above the note and the body, which its "Unsubscribe" and "Remote content" popovers hang over.
                .zIndex(2)
                .task(id: message.message.id) {
                    await model.unsubscribe.loadOffer(for: message.message.id)
                }
                .task(id: message.message.id) {
                    await model.invites.loadCard(for: message.message.id)
                }
                .modifier(CollapseMessageAction(onCollapse: reader.state.messages.count > 1 ? onCollapse : nil))
            switch message.body {
            case .notLoaded, .loading:
                DelayedSpinner()
                    .padding(.top, 24)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .top)
            case .failed(let reason):
                EmptyStateView(icon: .alert, title: "This message could not be shown", message: reason)
                    .frame(minHeight: 120)
            case .loaded(let rendered):
                let note: RemoteContentNote = RemoteContentNote(body: rendered)
                let translation: TranslationNote? = model.translationNote(for: message)
                if let bar = message.details?.encryption.flatMap({ EncryptionNote(status: $0).bar }) {
                    EncryptionBar(bar: bar) { link in model.follow(link) }
                }
                switch note.place {
                case .banner:
                    RemoteContentBar(
                        note: note, showsTrackers: reader.trackersPopover == message.id,
                        onTrackers: { reader.toggleTrackers(for: message.id) },
                        onCloseTrackers: { reader.closeTrackers() },
                        showsWhy: reader.whyPopover == message.id,
                        onWhy: { reader.toggleWhy(for: message.id) },
                        onCloseWhy: { reader.closeWhy() },
                        translation: translation,
                        showsTranslationMenu: reader.translationMenu == message.id,
                        onTranslationMenu: { reader.toggleTranslationMenu(for: message.id) },
                        onCloseTranslationMenu: { reader.closeTranslationMenu() },
                        onTranslation: { action in
                            let id: UInt64 = message.id
                            Task { await model.translation(action, messageID: id, in: reader) }
                        }
                    ) { action in
                        let id: UInt64 = message.id
                        Task { await model.remoteContent(action, messageID: id, in: reader) }
                    }
                    // Above the body below it, which the open popover overlaps.
                    .zIndex(1)
                case .senderRow, .hidden:
                    // Alone (the remote content note is in the From row, or there is
                    // none), the translation note keeps its own line and all its links.
                    if let translation {
                        TranslationBar(note: translation) { action in
                            let id: UInt64 = message.id
                            Task { await model.translation(action, messageID: id, in: reader) }
                        }
                    }
                }
                if let card = model.invites.card(for: message.id) {
                    InviteCardView(
                        card: card, isMenuOpen: reader.inviteMenu == message.id,
                        onAnswer: { answer in
                            let row: MessageRow = message.message
                            model.startAnswering(answer, for: row, in: reader)
                        },
                        onAddToCalendar: {
                            let id: UInt64 = message.id
                            Task { await model.addInviteToCalendar(messageID: id) }
                        },
                        onToggleMenu: { reader.toggleInviteMenu(for: message.id) },
                        onCloseMenu: { reader.closeInviteMenu() }
                    )
                    // The design's 16 pt gaps around the card in this 14 pt stack.
                    .padding(.vertical, 2)
                    // Above the body, which its "Change" menu hangs over; under the note's popovers.
                    .zIndex(0.5)
                }
                let treatment: BodyTreatment = BodyPaper.treatment(
                    activeSet: activeSet, needsLightPaper: rendered.needsLightPaper,
                    darkening: BodyPaper.darkening(
                        setting: model.appearance.darkensLightEmails,
                        showsOriginal: model.originals.showsOriginal(message.id)))
                FittedMessageBody(
                    document: rendered.document, messageID: message.id, loader: reader.inlineImageLoader,
                    treatment: treatment,
                    onLinkHover: { [linkHover = reader.linkHover] href in linkHover.report(href) },
                    onOpenQuotes: { [reader, id = message.id] open in reader.noteOpenQuotes(open, in: id) },
                    find: reader.find
                )
                // The pointer leaving the body hides the label even if the page missed it.
                .onHover { inside in
                    if !inside {
                        reader.linkHover.report(nil)
                    }
                }
                // A new document (another message, remote content loaded) or
                // another treatment (paper, darkened) starts a fresh layout.
                .id(BodyHeightCache.Key(messageID: message.id, document: rendered.document, treatment: treatment))
                if let attachments = message.details?.attachments, !attachments.isEmpty {
                    AttachmentsRow(attachments: attachments, actions: AttachmentActions(model: model, messageID: message.id))
                }
            }
        }
        .padding(.top, 16)
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
        // The message's button or the Reading preference changed how it is
        // shown (here or in another view of the message): render it again.
        .task(id: needsOtherLayout) {
            if needsOtherLayout {
                await reader.renderAgain(message.id)
            }
        }
    }
}

/// Adds the "Collapse" accessibility action to the header of an expanded
/// message that can be collapsed (the header's click does it for the mouse).
private struct CollapseMessageAction: ViewModifier {
    /// Collapses the message; `nil` where it cannot collapse (no action then).
    let onCollapse: (() -> Void)?

    /// The header with its action.
    ///
    /// - Parameter content: The header.
    /// - Returns: The header, with "Collapse" when the message can collapse.
    func body(content: Content) -> some View {
        if let onCollapse {
            content.accessibilityAction(named: "Collapse", onCollapse)
        } else {
            content
        }
    }
}
