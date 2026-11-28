import ShideCore
import SwiftUI

/// The Figma "Thread header": the subject (Title, tracking -0.2), a meta line
/// (account dot, account, mailbox and "N messages") and the thread actions at right.
struct ThreadHeader: View {
    /// The main window model.
    let model: AppModel
    /// The open list row.
    let row: MessageRow
    /// Messages in the conversation shown.
    var messageCount: Int = 1

    /// Title block and actions, 16 apart, with 16 below.
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(MessageFormatting.subject(of: row))
                    .font(Typography.title)
                    .tracking(Typography.titleTracking)
                    .foregroundStyle(Palette.textPrimary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                if let meta {
                    HStack(spacing: 4) {
                        if let index = accountIndex {
                            AccountDot(index: index)
                        }
                        Text(meta)
                            .font(Typography.caption)
                            .tracking(Typography.captionTracking)
                            .foregroundStyle(Palette.textTertiary)
                    }
                    .frame(height: 16)
                }
            }
            Spacer(minLength: 0)
            MessageActionsBar(model: model, row: row)
        }
        .padding(.bottom, 16)
    }

    /// "Account · Mailbox" for the row's mailbox, if known.
    private var meta: String? {
        guard let mailboxID = row.mailboxId, let mailbox = model.sidebar.mailbox(id: mailboxID) else {
            return nil
        }
        let name: String = MailboxOrdering.displayName(of: mailbox)
        let count: String = ThreadHeader.countText(shown: messageCount, inScope: Int(row.threadCount), mailbox: name)
        guard let account = model.sidebar.account(owning: mailboxID) else {
            return name + count
        }
        let accountName: String = account.displayName.isEmpty ? account.email : account.displayName
        return "\(accountName) · \(name)\(count)"
    }

    /// The meta line's count: what the view shows ("3 messages"), and, when
    /// the list row stands for fewer (the rest live in other mailboxes, such
    /// as Sent), how many are in the mailbox ("3 messages · 2 in Inbox").
    ///
    /// - Parameters:
    ///   - shown: Messages the thread view shows.
    ///   - inScope: Messages the list row stands for.
    ///   - mailbox: The mailbox name.
    /// - Returns: The text with a leading " · ", or empty for a single message.
    static func countText(shown: Int, inScope: Int, mailbox: String) -> String {
        guard shown > 1 else {
            return ""
        }
        guard inScope >= 1, inScope < shown else {
            return " · \(shown) messages"
        }
        return " · \(shown) messages · \(inScope) in \(mailbox)"
    }

    /// The account's sidebar position for the dot.
    private var accountIndex: Int? {
        guard let mailboxID = row.mailboxId else {
            return nil
        }
        return model.sidebar.sections.firstIndex { $0.mailboxes.contains { $0.id == mailboxID } }
    }
}
