import Foundation
import Observation
import ShideCore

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
/// get none. Permission is asked the first time something would be posted;
/// a refusal is remembered and nothing is posted (the badge still works).
@MainActor
@Observable
public final class NewMailNotifier {
    /// The most message notifications per event.
    public static let perEventCap: Int = 3
    /// The most messages read per event (only the count beyond the cap matters).
    static let readLimit: UInt32 = 500

    /// Whether notifications may be shown.
    public enum Authorization: Equatable, Sendable {
        /// Not asked yet in this run.
        case unknown
        /// Allowed.
        case granted
        /// Refused (or no bundle).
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

    /// Create a notifier.
    ///
    /// - Parameters:
    ///   - service: The mail core.
    ///   - settings: The preferences.
    ///   - poster: Where notifications go.
    public init(service: MailService, settings: NotificationSettings, poster: NotificationPoster) {
        self.service = service
        self.settings = settings
        self.poster = poster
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
        let fresh: [MessageRow] = rows.filter { Self.shouldNotify($0, account: account, suppressedThread: suppressedThread) }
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
    /// - Returns: `false` for read mail, own mail and the open conversation.
    static func shouldNotify(_ row: MessageRow, account: AccountInfo, suppressedThread: Int64?) -> Bool {
        if row.isRead {
            return false
        }
        if let from = row.fromEmail, from.caseInsensitiveCompare(account.email) == .orderedSame {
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
            let name: String = account.displayName.isEmpty ? account.email : account.displayName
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

    /// Ask for permission the first time; remember the answer for this run.
    ///
    /// - Returns: Whether notifications may be posted.
    private func isAuthorized() async -> Bool {
        switch authorization {
        case .granted:
            return true
        case .denied:
            return false
        case .unknown:
            authorization = await poster.requestAuthorization() ? .granted : .denied
            return authorization == .granted
        }
    }
}
