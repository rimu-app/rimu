import Foundation
import RimuCore

/// The dock badge and new-mail notifications: the main window model's side.
extension AppModel {
    /// Update the dock badge from the smart mailboxes' counts.
    ///
    /// - Parameter smart: The smart mailboxes; defaults to the sidebar's.
    public func refreshBadge(smart: [SmartMailboxInfo]? = nil) {
        badge.update(smart: smart ?? sidebar.smart, enabled: notificationSettings.showsDockBadge)
    }

    /// Notify an account's new mail, unless its conversation is open in the
    /// frontmost app.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - newMessages: How many new messages the core reported.
    func notifyNewMail(accountID: Int64, newMessages: UInt32) async {
        guard newMessages > 0 else {
            return
        }
        if sidebar.sections.first(where: { $0.id == accountID })?.inbox == nil {
            // A brand-new account: its mailboxes may not be listed yet; read them once.
            await sidebar.load()
        }
        guard let section = sidebar.sections.first(where: { $0.id == accountID }), let inbox = section.inbox else {
            return
        }
        let openThread: Int64? = environment.isAppActive() ? activeReader.state.row?.threadId : nil
        await notifier.newMail(account: section.account, inboxID: inbox.id, newMessages: newMessages, suppressedThread: openThread)
    }

    /// After one account's sync call: log it in Activity, and notify the new
    /// mail of a successful ordinary round (a first or large sync is an
    /// import: its mark moves to the latest message instead, see
    /// `settleNotificationMarks`).
    ///
    /// - Parameter report: What the call did.
    func accountSynced(_ report: SyncReport) async {
        await logSync(report)
        switch report.outcome {
        case .synced(let summary):
            if !report.isLarge {
                await notifyNewMail(accountID: report.accountID, newMessages: summary.newMessages)
            }
        case .failed:
            break
        }
        // This account's round is over: refresh what shows it, without waiting for other accounts.
        await refreshAfterChange()
        await settleNotificationMark(report.accountID)
        await outbox.refresh()
        if sync.succeededAccounts.contains(report.accountID),
            let account = sidebar.accounts.first(where: { $0.id == report.accountID })
        {
            await push.startIfNeeded(account)
        }
    }

    /// Before the first sync: ask for notification permission when an
    /// account exists that notifies, and start live updates for every
    /// account that can sync (without waiting for a successful round, which
    /// a large first download can delay for long).
    func prepareLiveMail() async {
        let accounts: [AccountInfo] = sidebar.accounts
        if accounts.contains(where: { notificationSettings.notifies($0.id) }) {
            await notifier.requestAuthorizationIfNeeded()
        }
        for account in accounts {
            await push.startIfNeeded(account)
        }
    }

    /// React to a click or action on a notification.
    ///
    /// Open: bring the app forward, show All inboxes and open the
    /// conversation (a summary just shows All inboxes). Archive and Mark as
    /// Read act on the conversation in its inbox with the thread calls,
    /// without opening anything.
    ///
    /// - Parameters:
    ///   - action: What the user chose.
    ///   - target: The message, or `nil` for a summary.
    public func handleNotification(_ action: NotificationAction, target: NotificationTarget?) async {
        switch action {
        case .open:
            environment.activateApp()
            // An open palette is about the message that was in front.
            palette.close()
            let showing: Task<Void, Never> = startSelecting(.smart(.allInboxes))
            let choice: Int = choices.inList
            await showing.value
            guard let target, choice == choices.inList else {
                // Another row or mailbox was chosen meanwhile.
                return
            }
            if let row = list.rows.first(where: { $0.threadId == target.threadID }) {
                await show(row.id, markRead: true, isChoice: false)
            } else {
                notice = "That message is no longer in All inboxes."
            }
        case .archive:
            await actOnThread(target) { service, target in
                _ = try service.archiveThread(mailboxId: target.mailboxID, threadId: target.threadID)
            }
        case .markRead:
            await actOnThread(target) { service, target in
                _ = try service.setThreadRead(mailboxId: target.mailboxID, threadId: target.threadID, read: true)
            }
        }
    }

    /// Run a thread action from a notification off the main thread, then refresh.
    ///
    /// - Parameters:
    ///   - target: The message (ignored when `nil`).
    ///   - action: The bridge call.
    private func actOnThread(
        _ target: NotificationTarget?,
        action: @escaping @Sendable (MailService, NotificationTarget) throws -> Void
    ) async {
        guard let target else {
            return
        }
        let service: MailService = self.service
        do {
            try await Background.run { try action(service, target) }
            await refreshLive()
        } catch {
            notice = "Could not change the message: \(ErrorText.describe(error))"
        }
    }
}
