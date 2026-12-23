import RimuCore
import SwiftUI

/// The Figma "Thread header": the subject (Title, tracking -0.2), a meta line
/// (account icon, account, mailbox and "N messages", then on Gmail a chip per
/// other label: Figma "Reading view, labels" 332:41051) and the thread actions at right.
///
/// A message opened from a file (Figma "Message window, opened from a file"
/// 545:67758) has the file's name in the meta line instead, with no account
/// icon, and no thread actions: it has no mailbox copy to change.
struct ThreadHeader: View {
    /// The main window model.
    let model: AppModel
    /// The open list row.
    let row: MessageRow
    /// Messages in the conversation shown.
    var messageCount: Int = 1
    /// The subject translated, while a message of the thread is shown
    /// translated, or the subject from inside an encrypted message Rimu
    /// opened; shown in place of the row's subject.
    var translatedSubject: String? = nil
    /// Whether the pinned header shows in its place (`PinnedMessageHeader`).
    var isPinned: Bool = false

    /// Title block and actions, 16 apart, with 16 below.
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                MatchedText(
                    text: translatedSubject ?? MessageFormatting.subject(of: row),
                    place: row.subject.isEmpty || translatedSubject != nil ? nil : .subject, font: Typography.title
                )
                    .tracking(Typography.titleTracking)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                if let fileName = model.messageFileNames[row.id] {
                    Text(AppModel.messageFileCaption(fileName: fileName))
                        .font(Typography.caption)
                        .tracking(Typography.captionTracking)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                } else if let meta {
                    HStack(spacing: 4) {
                        if let index = accountIndex {
                            AccountIconView(index: index)
                        }
                        Text(meta)
                            .font(Typography.caption)
                            .tracking(Typography.captionTracking)
                            .foregroundStyle(Palette.textTertiary)
                        ForEach(model.labelChips(for: row), id: \.self) { label in
                            LabelChip(title: label)
                        }
                    }
                    .frame(height: Metrics.scaled(16))
                }
            }
            Spacer(minLength: 0)
            if !model.isMessageFile(row) {
                MessageActionsBar(model: model, row: row, placesSnoozeMenu: !isPinned)
            }
        }
        .padding(.bottom, 16)
        .task(id: LabelsKey(threadID: row.threadId, revision: model.labelRevision)) {
            if !model.isMessageFile(row) {
                await model.loadLabels(for: row)
            }
        }
    }

    /// When to load the conversation's labels again: another conversation, or labels changed.
    private struct LabelsKey: Equatable {
        /// The conversation.
        let threadID: Int64
        /// The model's label revision.
        let revision: Int
    }

    /// "Account · Mailbox" for the row's mailbox, if known.
    private var meta: String? {
        guard let mailboxID = row.mailboxId, let mailbox = model.sidebar.mailbox(id: mailboxID) else {
            return nil
        }
        let name: String = MailboxOrdering.displayName(of: mailbox)
        let count: String = ThreadHeader.countText(shown: messageCount)
        guard let account = model.sidebar.account(owning: mailboxID) else {
            return name + count
        }
        let accountName: String = AccountText.name(of: account)
        return "\(accountName) · \(name)\(count)"
    }

    /// The meta line's count: the conversation's messages ("3 messages").
    /// A list row's count is the whole thread (every mailbox), the same
    /// number, so no "in <mailbox>" part is needed.
    ///
    /// - Parameter shown: Messages the thread view shows.
    /// - Returns: The text with a leading " · ", or empty for a single message.
    static func countText(shown: Int) -> String {
        shown > 1 ? " · \(shown) messages" : ""
    }

    /// The account's sidebar position for the icon.
    private var accountIndex: Int? {
        guard let mailboxID = row.mailboxId else {
            return nil
        }
        return model.sidebar.sections.firstIndex { $0.mailboxes.contains { $0.id == mailboxID } }
    }
}
