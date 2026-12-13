import Foundation
import Observation
import RimuCore

/// Decides and posts new-mail notifications.
///
/// Each account has a mark: the highest message id already considered, kept
/// in `NotificationSettings` (so a restart never repeats a notification).
/// Message ids follow storage order, so everything stored after the mark has
/// a higher id whatever its date. For a `mailChanged` event with new messages
/// the notifier asks the core for the account's inbox messages stored after
/// the mark (`inboxMessagesAfter`), notifies them, and moves the mark to the
/// highest id returned (or to `latestMessageId()` when none). The mark only
/// moves forward. An account without a mark gets one (the latest id) and no
/// notifications for that event; marks are also set after a first or large
/// sync, so an import never notifies. It skips messages already read, mail
/// sent from the account's own address, and the conversation open while the
/// app is frontmost. At most three notifications per event; beyond
/// that a summary "N new messages in <account>" follows. Accounts turned off
/// get none. Mail dated more than `recentWindow` before now is not notified
/// (a long download stores old mail after the mark); the mark still moves
/// over it. Permission is asked at launch (`requestAuthorizationIfNeeded`)
/// and checked again each time something would be posted (a prompt left
/// unanswered at launch may be allowed later); a refusal posts nothing.
@MainActor
@Observable
public final class NewMailNotifier {
    /// The most message notifications per event.
    public static let perEventCap: Int = 3
    /// The most messages read per event (only the count beyond the cap matters).
    static let readLimit: UInt32 = 500
    /// Mail dated longer ago than this is never notified, in seconds (24 hours).
    public static let recentWindow: TimeInterval = 86_400

    /// Whether notifications may be shown.
    public enum Authorization: Equatable, Sendable {
        /// Not asked yet in this run.
        case unknown
        /// Allowed when last asked.
        case granted
        /// Refused when last asked (or no bundle).
        case denied
    }

    /// The permission state in this run.
    public private(set) var authorization: Authorization = .unknown

    /// The mail core.
    @ObservationIgnored private let service: MailService
    /// Preferences and the last notified message per account.
    @ObservationIgnored private let settings: NotificationSettings
    /// The system (or a stand-in).
    @ObservationIgnored private let poster: NotificationPoster
    /// The clock.
    @ObservationIgnored private let now: @MainActor () -> Date

    /// Create a notifier.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - settings: The preferences.
    ///   - poster: Where notifications go.
    ///   - now: The clock.
    public init(
        service: MailService, settings: NotificationSettings, poster: NotificationPoster,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.service = service
        self.settings = settings
        self.poster = poster
        self.now = now
    }

    /// Ask for permission now (at launch with an account, and after the
    /// first account is added). Only the system prompt shows, and only the
    /// first time ever.
    public func requestAuthorizationIfNeeded() async {
        _ = await isAuthorized()
    }

    /// Notify the new mail of an account.
    ///
    /// - Parameters:
    ///   - account: The account.
    ///   - inboxID: Its inbox (where actions apply when a row names none).
    ///   - newMessages: How many new messages the core reported.
    ///   - suppressedThread: The conversation open while the app is frontmost, if any.
    /// - Returns: The notifications posted.
    @discardableResult
    public func newMail(
        account: AccountInfo,
        inboxID: Int64,
        newMessages: UInt32,
        suppressedThread: Int64?
    ) async -> [MailNotification] {
        guard newMessages > 0 else {
            return []
        }
        guard let mark = settings.lastNotified(account.id) else {
            await markAllSeen(accountID: account.id)
            return []
        }
        let service: MailService = self.service
        let accountID: Int64 = account.id
        let limit: UInt32 = Self.readLimit
        guard
            let (rows, latest) = try? await Background.run({ () throws -> ([MessageRow], UInt64) in
                let rows: [MessageRow] = try service.inboxMessagesAfter(accountId: accountID, afterMessageId: mark, limit: limit)
                return (rows, rows.isEmpty ? try service.latestMessageId() : 0)
            })
        else {
            return []
        }
        advanceMark(to: rows.map(\.id).max() ?? latest, for: account.id)
        let current: Date = now()
        let fresh: [MessageRow] = rows.filter {
            Self.shouldNotify($0, account: account, suppressedThread: suppressedThread, now: current)
        }
        guard settings.notifies(account.id), !fresh.isEmpty, await isAuthorized() else {
            return []
        }
        let notifications: [MailNotification] = Self.notifications(
            for: fresh, account: account, inboxID: inboxID, showsPreview: settings.showsPreview)
        for notification in notifications {
            await poster.post(notification)
        }
        return notifications
    }

    /// Notify conversations that came back from Snoozed, in the style of
    /// new mail: whatever their age or read state, for accounts that
    /// notify, when the system allows it.
    ///
    /// - Parameters:
    ///   - rows: The returned conversations (their newest message).
    ///   - account: Finds the account and Inbox of a row's mailbox.
    /// - Returns: The notifications posted.
    @discardableResult
    public func returned(
        _ rows: [MessageRow], account: @MainActor (Int64) -> (account: AccountInfo, inboxID: Int64)?
    ) async -> [MailNotification] {
        var posted: [MailNotification] = []
        for row in rows {
            guard let mailbox = row.mailboxId, let owner = account(mailbox), settings.notifies(owner.account.id) else {
                continue
            }
            guard await isAuthorized() else {
                return posted
            }
            let notifications: [MailNotification] = Self.notifications(
                for: [row], account: owner.account, inboxID: owner.inboxID, showsPreview: settings.showsPreview)
            for notification in notifications {
                await poster.post(notification)
            }
            posted += notifications
        }
        return posted
    }

    /// Consider everything stored so far as seen: move the account's mark to
    /// `latestMessageId()` (after a first or large sync, so the import never
    /// notifies, and when an account without a mark turns notifications on).
    ///
    /// - Parameter accountID: The account.
    public func markAllSeen(accountID: Int64) async {
        let service: MailService = self.service
        guard let latest = try? await Background.run({ try service.latestMessageId() }) else {
            return
        }
        advanceMark(to: latest, for: accountID)
    }

    /// Move an account's mark forward (never back).
    ///
    /// - Parameters:
    ///   - id: The candidate mark.
    ///   - accountID: The account.
    private func advanceMark(to id: UInt64, for accountID: Int64) {
        if let current = settings.lastNotified(accountID), current >= id {
            return
        }
        settings.setLastNotified(id, for: accountID)
    }

    /// Whether a new row deserves a notification.
    ///
    /// - Parameters:
    ///   - row: The message.
    ///   - account: Its account.
    ///   - suppressedThread: The conversation open in the frontmost app, if any.
    ///   - now: The current time.
    /// - Returns: `false` for read mail, mail dated more than a day ago, own
    ///   mail and the open conversation. Mail without a date counts as recent.
    static func shouldNotify(_ row: MessageRow, account: AccountInfo, suppressedThread: Int64?, now: Date) -> Bool {
        if row.isRead {
            return false
        }
        if let date = row.date, TimeInterval(date) < now.timeIntervalSince1970 - recentWindow {
            return false
        }
        if let from = row.fromEmail, SenderAddresses.own([account]).contains(from.lowercased()) {
            return false
        }
        return row.threadId != suppressedThread
    }

    /// Build the notifications: up to `perEventCap` messages, then a summary.
    ///
    /// - Parameters:
    ///   - rows: The new rows to notify, newest first.
    ///   - account: The account.
    ///   - inboxID: Its inbox (where actions apply).
    ///   - showsPreview: Whether to show subject and preview.
    /// - Returns: The notifications in posting order.
    static func notifications(
        for rows: [MessageRow],
        account: AccountInfo,
        inboxID: Int64,
        showsPreview: Bool
    ) -> [MailNotification] {
        var result: [MailNotification] = rows.prefix(perEventCap).map { row in
            let sender: String = MessageFormatting.sender(of: row)
            return MailNotification(
                identifier: "message-\(row.id)",
                title: showsPreview ? sender : "New message from \(sender)",
                subtitle: showsPreview ? MessageFormatting.subject(of: row) : "",
                body: showsPreview ? row.preview : "",
                threadIdentifier: "thread-\(row.threadId)",
                target: NotificationTarget(
                    messageID: row.id, threadID: row.threadId, mailboxID: row.mailboxId ?? inboxID, accountID: account.id)
            )
        }
        if rows.count > perEventCap {
            let name: String = AccountText.name(of: account)
            result.append(
                MailNotification(
                    identifier: "summary-\(account.id)-\(rows[0].id)",
                    title: "\(rows.count) new messages in \(name)",
                    subtitle: "",
                    body: "",
                    threadIdentifier: "account-\(account.id)",
                    target: nil
                ))
        }
        return result
    }

    /// Ask the system whether notifications may be posted.
    ///
    /// A refusal is never taken as final for the run: the system's prompt can
    /// go unanswered at launch and be allowed later (from the prompt left in
    /// Notification Center or in System Settings), so the system is asked
    /// again each time; it shows its prompt only the first time ever. The
    /// latest answer is kept in `authorization` for the Settings pane.
    ///
    /// - Returns: Whether notifications may be posted now.
    private func isAuthorized() async -> Bool {
        let granted: Bool = await poster.requestAuthorization()
        authorization = granted ? .granted : .denied
        return granted
    }
}
