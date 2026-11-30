import Foundation
import ShideCore

/// Development snapshots only: `SHIDE_SNAPSHOT_UNREAD=1` marks every message
/// of the list's first conversation unread in the data directory (use it on
/// a copy only), so a long thread opens with all of them expanded.
@MainActor
enum UnreadSnapshotSample {
    /// Mark the first listed conversation unread and reload the list.
    ///
    /// - Parameter model: The window model.
    static func markFirstConversationUnread(in model: AppModel) async {
        guard let row: MessageRow = model.list.rows.first, let mailbox: Int64 = row.mailboxId else {
            return
        }
        let service: MailService = model.service
        let thread: Int64 = row.threadId
        _ = try? await Background.run { try service.setThreadRead(mailboxId: mailbox, threadId: thread, read: false) }
        await model.refreshAfterChange()
    }
}
