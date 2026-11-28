import Foundation
import Observation
import ShideCore

/// Decides and posts new-mail notifications.
///
/// For a `mailChanged` event with new messages it reads the account's inbox,
/// newest first, and notifies messages that are newer than the last one
/// already considered for that account (kept in `NotificationSettings`, so a
/// restart never repeats a notification; the first event for an account
/// takes the newest `newMessages` rows as new). It skips messages already
/// read, mail sent from the account's own address, and the conversation open
/// while the app is frontmost. At most three notifications per event; beyond
/// that a summary "N new messages in <account>" follows. Accounts turned off
/// get none. Permission is asked the first time something would be posted;
/// a refusal is remembered and nothing is posted (the badge still works).
@MainActor
@Observable
public final class NewMailNotifier {
    /// The most message notifications per event.
    public static let perEventCap: Int = 3
    /// Extra rows read beyond the reported count (flag changes and races).
    static let lookAhead: UInt32 = 20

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
    ///   - inboxID: Its inbox.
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
        let service: MailService = self.service
        let limit: UInt32 = newMessages + Self.lookAhead
        guard let rows = try? await Background.run({ try service.messages(mailboxId: inboxID, offset: 0, limit: limit) })
        else {
            return []
        }
        let last: UInt64? = settings.lastNotified(account.id)
        if let newest = rows.map(\.id).max() {
            settings.setLastNotified(max(newest, last ?? 0), for: account.id)
        }
        let fresh: [MessageRow] = Self.newRows(rows, after: last, reported: Int(newMessages))
            .filter { Self.shouldNotify($0, account: account, suppressedThread: suppressedThread) }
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

    /// The rows that are new: newer than the last considered message, or, the
    /// first time for an account, the newest `reported` rows.
    ///
    /// - Parameters:
    ///   - rows: Inbox rows, newest first.
    ///   - last: The last considered message id, if any.
    ///   - reported: The count the core reported.
    /// - Returns: The new rows, newest first.
    static func newRows(_ rows: [MessageRow], after last: UInt64?, reported: Int) -> [MessageRow] {
        guard let last else {
            return Array(rows.prefix(reported))
        }
        return rows.filter { $0.id > last }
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
                target: NotificationTarget(messageID: row.id, threadID: row.threadId, mailboxID: inboxID, accountID: account.id)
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
