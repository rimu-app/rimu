import Foundation

/// The message a notification is about; travels in its user info.
public struct NotificationTarget: Equatable, Sendable {
    /// The message.
    public let messageID: UInt64
    /// Its conversation.
    public let threadID: Int64
    /// The mailbox to act in (the account's inbox).
    public let mailboxID: Int64
    /// The account.
    public let accountID: Int64

    /// Create a target.
    ///
    /// - Parameters:
    ///   - messageID: The message.
    ///   - threadID: Its conversation.
    ///   - mailboxID: The mailbox to act in.
    ///   - accountID: The account.
    public init(messageID: UInt64, threadID: Int64, mailboxID: Int64, accountID: Int64) {
        self.messageID = messageID
        self.threadID = threadID
        self.mailboxID = mailboxID
        self.accountID = accountID
    }

    /// The target as notification user info (strings and numbers only).
    public var userInfo: [String: Any] {
        ["messageID": NSNumber(value: messageID), "threadID": NSNumber(value: threadID),
         "mailboxID": NSNumber(value: mailboxID), "accountID": NSNumber(value: accountID)]
    }

    /// Read a target back from user info.
    ///
    /// - Parameter userInfo: The notification's user info.
    /// - Returns: The target, or `nil` for a summary or foreign notification.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let message = userInfo["messageID"] as? NSNumber, let thread = userInfo["threadID"] as? NSNumber,
            let mailbox = userInfo["mailboxID"] as? NSNumber, let account = userInfo["accountID"] as? NSNumber
        else {
            return nil
        }
        self.init(messageID: message.uint64Value, threadID: thread.int64Value, mailboxID: mailbox.int64Value, accountID: account.int64Value)
    }
}

/// A notification to post.
public struct MailNotification: Equatable, Sendable {
    /// Unique id ("message-<id>" or "summary-<account>-<id>").
    public let identifier: String
    /// The title (sender, or "New message from <sender>" without previews).
    public let title: String
    /// The subtitle (subject; empty without previews).
    public let subtitle: String
    /// The body (preview; empty without previews).
    public let body: String
    /// Groups notifications of one conversation (or one account's summary).
    public let threadIdentifier: String
    /// The message, for clicks and actions; `nil` for a summary.
    public let target: NotificationTarget?
}

/// What the user did with a notification.
public enum NotificationAction: String, Equatable, Sendable {
    /// Clicked it: open the conversation.
    case open
    /// Chose "Archive".
    case archive
    /// Chose "Mark as Read".
    case markRead
}

/// Posts notifications; the system implementation exists only in a bundled
/// app (`UNUserNotificationCenter` traps without a bundle identifier).
@MainActor
public protocol NotificationPoster: AnyObject {
    /// Ask for permission (the system asks the user only the first time).
    ///
    /// - Returns: Whether notifications may be shown.
    func requestAuthorization() async -> Bool

    /// Post a notification.
    ///
    /// - Parameter notification: The notification.
    func post(_ notification: MailNotification) async

    /// Receive clicks and actions.
    ///
    /// - Parameter handler: Called on the main actor with the action and the
    ///   message (`nil` for a summary notification).
    func setResponseHandler(_ handler: @escaping @MainActor (NotificationAction, NotificationTarget?) -> Void)
}

/// A poster that shows nothing (no bundle, tests, previews).
@MainActor
public final class NoNotifications: NotificationPoster {
    /// Create the poster.
    public init() {}

    /// Never authorised.
    ///
    /// - Returns: `false`.
    public func requestAuthorization() async -> Bool {
        false
    }

    /// Ignore the notification.
    ///
    /// - Parameter notification: Unused.
    public func post(_ notification: MailNotification) async {}

    /// Ignore the handler.
    ///
    /// - Parameter handler: Unused.
    public func setResponseHandler(_ handler: @escaping @MainActor (NotificationAction, NotificationTarget?) -> Void) {}
}
