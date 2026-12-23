import RimuCore
import SwiftUI

/// The reading pane's pinned header (Figma "50 · Pinned header", option A,
/// 643:84409): one 52 pt row on bg/surface with a 1 pt border/subtle line
/// below, over the top of the pane once the thread header's buttons would
/// scroll away. It names the message being read (a 24 pt avatar, the sender,
/// the subject on one line) and keeps its Reply button and, after a divider,
/// the thread actions in reach.
///
/// Its thread actions lie exactly where the thread header's are when it
/// appears (`PinnedHeader.headerTop`), so they seem to stop there.
struct PinnedMessageHeader: View {
    /// The main window model.
    let model: AppModel
    /// The reader showing the conversation.
    let reader: ReaderModel
    /// The conversation's list row.
    let row: MessageRow
    /// The subject shown (translated or decrypted where the thread header's is).
    let subject: String
    /// The message being read; `nil` while none is expanded, when the row
    /// names the conversation's own sender and has no Reply button.
    let message: MessageRow?
    /// The pane's side padding.
    let sidePadding: CGFloat

    /// The message whose sender is named.
    private var named: MessageRow { message ?? row }

    /// Who and what at the left, the buttons at the right, 10 apart.
    var body: some View {
        HStack(spacing: 10) {
            avatar
            Text(MessageFormatting.sender(of: named))
                .font(Typography.headline)
                .foregroundStyle(Palette.textPrimary)
                .layoutPriority(1)
            Text(subject)
                .font(Typography.body)
                .foregroundStyle(Palette.textTertiary)
                .help(subject)
            Spacer(minLength: 0)
            if let message {
                ReplyToMessageButton(model: model, reader: reader, messageID: message.id)
                    .fixedSize()
            }
            if !model.isMessageFile(row) {
                if message != nil {
                    Rectangle().fill(Palette.borderSubtle).frame(width: 1, height: Metrics.scaled(16))
                }
                MessageActionsBar(model: model, row: row)
                    .fixedSize()
            }
        }
        .lineLimit(1)
        .padding(.horizontal, sidePadding)
        .frame(maxWidth: .infinity)
        .frame(height: PinnedHeader.height)
        .background(Palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Palette.borderSubtle).frame(height: 1)
        }
        // Clicks between the buttons stay here: the mail under the row must not get them.
        .contentShape(Rectangle())
        .onTapGesture {}
        // The wheel over the row still scrolls the conversation.
        .overlay { ScrollPassThrough() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Message controls")
    }

    /// The 24 pt avatar, as a collapsed message's: the sender's colour while
    /// sender avatars are on, else the plain initials.
    private var avatar: some View {
        let own: Bool = named.fromEmail.map { model.ownAddresses.contains($0.lowercased()) } ?? false
        return SenderAvatar(
            sender: AvatarSender(name: named.fromName, email: named.fromEmail, isOwn: own), size: Metrics.scaled(24),
            style: model.appearance.showsSenderAvatars
                ? .colored : .plain(MessageFromRow.initials(of: MessageFormatting.sender(of: named))))
    }
}

/// The "Reply" button of one message, in its From row and in the pinned header.
struct ReplyToMessageButton: View {
    /// The main window model.
    let model: AppModel
    /// The reader showing the message; `nil` for the active one.
    let reader: ReaderModel?
    /// The message it answers.
    let messageID: UInt64

    /// The icon button.
    var body: some View {
        IconButton(icon: .reply, title: "Reply", tooltip: "Reply to this message") {
            let id: UInt64 = messageID
            // Taken at the click: another conversation may be shown when the task runs.
            let place: QuickReplyPlace? = model.quickReplyPlace(in: reader)
            Task { await model.openQuickReply(.reply, to: id, in: place) }
        }
    }
}

/// When the pinned header shows and which message it is about.
@MainActor
enum PinnedHeader {
    /// The row's height.
    static var height: CGFloat { Metrics.scaled(52) }

    /// The thread header's top, in the visible area, at which the pinned
    /// header takes over: where the row centres its own 28 pt buttons.
    static var headerTop: CGFloat { (height - Metrics.scaled(16) - 12) / 2 }

    /// How far down the visible area a message's top may be for it to be the
    /// one being read: where `n`/`p` put it, `FocusScroll.margin` below the
    /// row, and a point more for rounding.
    static var readingTop: CGFloat { height + FocusScroll.margin + 1 }

    /// The message being read.
    ///
    /// - Parameters:
    ///   - expanded: The expanded messages on screen, oldest first.
    ///   - passed: Those whose top has gone under the pinned header.
    /// - Returns: The last expanded message whose top has gone under the row,
    ///   else the first expanded one; `nil` while none is expanded.
    nonisolated static func messageID(expanded: [UInt64], passed: [UInt64]) -> UInt64? {
        expanded.last { passed.contains($0) } ?? expanded.first
    }
}

/// The expanded messages whose top has gone under the pinned header. A list
/// of ids and not of positions, so that scrolling reports only a change.
struct PassedMessagesKey: PreferenceKey {
    /// None.
    static let defaultValue: [UInt64] = []

    /// Collect the ids of all messages.
    ///
    /// - Parameters:
    ///   - value: The ids so far.
    ///   - nextValue: The next message's.
    static func reduce(value: inout [UInt64], nextValue: () -> [UInt64]) {
        value.append(contentsOf: nextValue())
    }
}
