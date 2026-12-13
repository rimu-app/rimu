import Foundation
import RimuCore

/// What happens at a wall-clock time: snoozed conversations return and
/// scheduled messages are sent. One timer (`DueTimer`) waits for the
/// earliest of those times; it is armed at launch, after a wake from sleep
/// and after each change, and a time that passed while Rimu was closed or
/// the Mac asleep is handled at the next arming.
extension AppModel {
    /// Bring back what is due now, then wait for the next time something is due.
    public func armDueTimer() async {
        await returnDueSnoozes()
        let service: MailService = self.service
        let next: Int64? = try? await Background.run { () throws -> Int64? in
            let times: [Int64] = [try service.nextSnoozeDue(), try service.nextOutgoingDue()].compactMap { $0 }
            return times.min()
        }
        // A little past the second, so the core's whole-second clock has reached it.
        let date: Date? = next.map { Date(timeIntervalSince1970: TimeInterval($0) + 0.2) }
        dueTimer.arm(at: date) { [weak self] in
            await self?.handleDue()
        }
    }

    /// The timer fired: return due conversations, send due mail, and wait for the next time.
    func handleDue() async {
        deliverAll()
        await armDueTimer()
    }

    /// Bring back the snoozed conversations whose time has come: they are
    /// in the Inbox again, at the top, marked "Returned", and each raises
    /// a notification in the style of new mail.
    func returnDueSnoozes() async {
        let service: MailService = self.service
        guard let rows = try? await Background.run({ try service.returnDueSnoozes() }), !rows.isEmpty else {
            return
        }
        await sidebar.load()
        await list.reload()
        await notifier.returned(rows) { [sidebar] mailboxID in
            guard let section = sidebar.sections.first(where: { $0.mailboxes.contains { $0.id == mailboxID } }),
                let inbox = section.mailboxes.first(where: { $0.kind == .inbox })
            else {
                return nil
            }
            return (section.account, inbox.id)
        }
    }

    /// A conversation was opened: its "Returned" mark, if it has one, goes.
    ///
    /// - Parameter row: The opened row.
    func clearReturned(_ row: MessageRow) async {
        guard row.returnedAt != nil else {
            return
        }
        let service: MailService = self.service
        let threadID: Int64 = row.threadId
        _ = try? await Background.run { try service.clearReturned(threadId: threadID) }
        list.update(row.id) { $0.returnedAt = nil }
    }
}
