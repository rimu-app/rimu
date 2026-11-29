import ShideCore
import SwiftUI

/// The reading pane, after the Figma "Reading pane": bg/surface, padding 24
/// top and 40 at the sides (200 in a mail tab, the same view over the tab's
/// own reader, which first shows one message under an "Older messages" row);
/// the thread header ("N messages" in its meta line),
/// then the conversation in a card (radius 10, border/subtle): earlier
/// messages as one-line rows, expanded ones with their From row, remote
/// content note, body and attachments; then the reply buttons. Each expanded
/// body hugs its measured height and the pane scrolls as one document.
struct ReadingPaneView: View {
    /// The side padding of the mailbox tab's pane.
    static let mailboxSidePadding: CGFloat = 40
    /// The side padding of a mail tab's pane.
    static let mailTabSidePadding: CGFloat = 200

    /// The main window model.
    let model: AppModel
    /// The reader shown: the mailbox tab's or a mail tab's.
    let reader: ReaderModel
    /// The horizontal padding around the conversation.
    var sidePadding: CGFloat = ReadingPaneView.mailboxSidePadding

    /// The state-dependent content on the surface colour.
    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Palette.surface)
    }

    /// The pane for each reader state.
    @ViewBuilder
    private var content: some View {
        switch reader.state {
        case .empty where model.firstSync?.isDone == true:
            NewestMailReadyView()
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
        case .thread(let row, _):
            let messages: [ThreadMessage] = reader.visibleMessages
            let hidden: [MessageRow] = reader.hiddenMessages
            pane(row, count: messages.count) {
                if !hidden.isEmpty {
                    OlderMessagesRow(summary: OlderMessagesSummary(others: hidden)) {
                        reader.showThread()
                    }
                }
                ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                    Group {
                        if message.isExpanded {
                            // The single message of a mail tab's first state does not collapse.
                            ExpandedMessageView(
                                model: model, reader: reader, message: message,
                                onCollapse: reader.isSingleMessage
                                    ? nil
                                    : {
                                        let id: UInt64 = message.id
                                        Task { await model.toggleMessage(id) }
                                    })
                        } else {
                            CollapsedMessageRow(message: message.message) {
                                let id: UInt64 = message.id
                                Task { await model.expandMessage(id) }
                            }
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if index < messages.count - 1 {
                            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
                        }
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

    /// The scrolling pane: header, the card around `content`, the reply buttons.
    ///
    /// - Parameters:
    ///   - row: The list row.
    ///   - count: Messages in the conversation.
    ///   - content: The card's rows.
    /// - Returns: The pane.
    private func pane<Content: View>(_ row: MessageRow, count: Int, @ViewBuilder content: () -> Content) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ThreadHeader(model: model, row: row, messageCount: count)
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.borderSubtle, lineWidth: 1)
                )
                ReplyActionsBar(model: model)
                    .padding(.top, 16)
            }
            .padding(.top, 24)
            .padding(.horizontal, sidePadding)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.automatic)
    }
}

/// The Figma "Collapsed message": padding 10/16, 10 apart; a 24 pt initials
/// avatar, the sender (Body Medium), the preview (Body, text/tertiary, filling)
/// and the date (Caption). Clicking expands it.
struct CollapsedMessageRow: View {
    /// The message.
    let message: MessageRow
    /// Expands it.
    let onExpand: () -> Void

    /// The one-line row.
    var body: some View {
        Button(action: onExpand) {
            HStack(spacing: 10) {
                Text(MessageFromRow.initials(of: MessageFormatting.sender(of: message)))
                    .font(.system(size: 8.25, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Palette.inset, in: Circle())
                Text(MessageFormatting.sender(of: message))
                    .font(Typography.bodyMedium)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(1)
                    .fixedSize()
                if !message.isRead {
                    ZigzagMark()
                }
                Text(message.preview)
                    .font(Typography.body)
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
        .help("Show this message")
        .accessibilityLabel("\(MessageFormatting.sender(of: message)), \(message.preview)")
    }
}

/// An expanded message of the conversation (Figma "Message (expanded)"):
/// padding 16/16/20/16, 14 apart; the From row (clicking it collapses the
/// message in a conversation), the remote content note, the fitted body and
/// the attachments. Shown by the mailbox tab's reader and by mail tabs.
struct ExpandedMessageView: View {
    /// The main window model.
    let model: AppModel
    /// The reader showing the message (the mailbox tab's or a mail tab's).
    let reader: ReaderModel
    /// The message.
    let message: ThreadMessage
    /// Collapses the message (a click on its From row); `nil` where it cannot collapse.
    var onCollapse: (() -> Void)?

    /// The message's parts.
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MessageFromRow(model: model, row: message.message, details: message.details)
                .contentShape(Rectangle())
                .onTapGesture {
                    onCollapse?()
                }
                .help(onCollapse != nil && reader.state.messages.count > 1 ? "Click to collapse" : "")
            switch message.body {
            case .notLoaded, .loading:
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 60)
            case .failed(let reason):
                EmptyStateView(icon: .alert, title: "This message could not be shown", message: reason)
                    .frame(minHeight: 120)
            case .loaded(let rendered):
                let note: RemoteContentNote = RemoteContentNote(body: rendered)
                if note.isShown {
                    RemoteContentBar(note: note) { action in
                        let id: UInt64 = message.id
                        Task { await model.remoteContent(action, messageID: id, in: reader) }
                    }
                }
                FittedMessageBody(document: rendered.document, messageID: message.id, loader: reader.inlineImageLoader)
                    // A new document (another message, or remote content loaded) starts a fresh layout.
                    .id(BodyHeightCache.Key(messageID: message.id, document: rendered.document))
                if let attachments = message.details?.attachments, !attachments.isEmpty {
                    AttachmentsRow(attachments: attachments, actions: AttachmentActions(model: model, messageID: message.id))
                }
            }
        }
        .padding(.top, 16)
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
    }
}
