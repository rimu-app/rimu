import Foundation
import RimuCore

/// How one account's sync call ended.
public enum SyncRoundOutcome: Equatable, Sendable {
    /// It finished with the core's summary.
    case synced(SyncSummary)
    /// It failed: the group and the raw message, when there is one.
    case failed(SyncFailure, message: String?)
}

/// A move the user made that the log records.
public enum ActivityMove: Sendable {
    /// Archive (`e`).
    case archive
    /// Move to Trash (`#`).
    case trash
    /// To the Spam folder.
    case spam
    /// From the Spam folder to the Inbox.
    case notSpam
}

/// Turns what the app observes into log entries, in the design's wording:
/// what happened, then a count and/or duration. Only events with a real
/// source in the app are here.
public enum ActivityEvents {
    /// The entries of one account's sync call, in the order the round does
    /// the work: sends, the sync itself, then indexing; or the failure. A
    /// round that changed nothing (every summary count zero) logs nothing.
    /// An unreachable server is named by its IMAP host when known; error
    /// details carry the host the error came from (SMTP for refused sends).
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - outcome: How the call ended.
    ///   - duration: How long the call took.
    ///   - servers: The account's configured servers, if known.
    ///   - sendErrors: The outbox's error texts for refused sends.
    ///   - now: The time to log.
    ///   - locale: The locale for the counts.
    /// - Returns: The entries, oldest first.
    public static func syncRound(
        accountID: Int64, accountName: String, outcome: SyncRoundOutcome, duration: Duration, servers: ServerInfo?,
        sendErrors: [String], now: Date, locale: Locale = .current
    ) -> [ActivityEntry] {
        /// An entry for this account at `now`.
        func make(_ status: ActivityStatus, _ text: String, result: String? = nil, detail: ActivityErrorDetail? = nil)
            -> ActivityEntry
        {
            ActivityEntry(
                time: now, accountID: accountID, accountName: accountName, status: status, text: text, result: result,
                detail: detail)
        }
        switch outcome {
        case .synced(let summary):
            guard !isQuiet(summary) else {
                return []
            }
            var entries: [ActivityEntry] = []
            if summary.sent > 0 {
                entries.append(make(.done, "Sent \(ActivityFormat.messages(UInt64(summary.sent), locale: locale))"))
            }
            if summary.sendFailures > 0 {
                let detail: ActivityErrorDetail? =
                    sendErrors.isEmpty
                    ? nil
                    : ActivityErrorDetail(
                        host: servers.flatMap { host($0.smtpHost) }, message: sendErrors.joined(separator: "\n"),
                        fixable: false)
                entries.append(
                    make(
                        .error, "Couldn't send \(ActivityFormat.messages(UInt64(summary.sendFailures), locale: locale))",
                        detail: detail))
            }
            if let sendError = summary.sendError {
                entries.append(
                    make(.error, "Couldn't send", detail: sendDetail(sendError, servers: servers)))
            }
            let new: String = ActivityFormat.count(UInt64(summary.newMessages), locale: locale)
            entries.append(make(.done, "Synced", result: "\(new) new · \(ActivityFormat.duration(duration))"))
            if summary.indexed > 0 {
                entries.append(make(.done, "Indexed \(ActivityFormat.messages(UInt64(summary.indexed), locale: locale))"))
            }
            return entries
        case .failed(let failure, let message):
            let imap: String? = servers.flatMap { host($0.imapHost) }
            let detail: ActivityErrorDetail? = message.map {
                ActivityErrorDetail(host: imap, message: $0, fixable: failure == .signIn)
            }
            return [make(.error, failureText(failure, host: imap), detail: detail)]
        }
    }

    /// The entries of a delivery pass (mail and actions sent between sync
    /// rounds), in the sync's wording: "Sent N message(s)" with the pass's
    /// duration, refused sends, or the failure. A pass that did nothing
    /// visible (no mail sent or refused) logs nothing.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - outcome: How the pass ended.
    ///   - duration: How long the pass took.
    ///   - servers: The account's configured servers, if known.
    ///   - sendErrors: The outbox's error texts for refused sends.
    ///   - now: The time to log.
    ///   - locale: The locale for the counts.
    /// - Returns: The entries, oldest first.
    public static func delivery(
        accountID: Int64, accountName: String, outcome: DeliveryOutcome, duration: Duration, servers: ServerInfo?,
        sendErrors: [String], now: Date, locale: Locale = .current
    ) -> [ActivityEntry] {
        switch outcome {
        case .delivered(let summary):
            var entries: [ActivityEntry] = []
            if summary.sent > 0 {
                entries.append(
                    ActivityEntry(
                        time: now, accountID: accountID, accountName: accountName, status: .done,
                        text: "Sent \(ActivityFormat.messages(UInt64(summary.sent), locale: locale))",
                        result: ActivityFormat.actionDuration(duration), detail: nil))
            }
            if summary.sendFailures > 0 {
                let detail: ActivityErrorDetail? =
                    sendErrors.isEmpty
                    ? nil
                    : ActivityErrorDetail(
                        host: servers.flatMap { host($0.smtpHost) }, message: sendErrors.joined(separator: "\n"),
                        fixable: false)
                entries.append(
                    ActivityEntry(
                        time: now, accountID: accountID, accountName: accountName, status: .error,
                        text: "Couldn't send \(ActivityFormat.messages(UInt64(summary.sendFailures), locale: locale))",
                        result: nil, detail: detail))
            }
            if let sendError = summary.sendError {
                entries.append(
                    ActivityEntry(
                        time: now, accountID: accountID, accountName: accountName, status: .error,
                        text: "Couldn't send", result: nil, detail: sendDetail(sendError, servers: servers)))
            }
            return entries
        case .failed(let failure, let message):
            return syncRound(
                accountID: accountID, accountName: accountName, outcome: .failed(failure, message: message),
                duration: duration, servers: servers, sendErrors: [], now: now, locale: locale)
        }
    }

    /// The entry for sent messages whose copy cannot go to the Sent mailbox,
    /// since their stored file cannot be read. Every round names them again,
    /// so only the ones not logged yet are counted.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - unreadable: The outbox ids of the messages now.
    ///   - logged: The ids that were logged before.
    ///   - now: The time to log.
    ///   - locale: The locale for the count.
    /// - Returns: The entry, or `nil` when there is none to add.
    public static func sentCopiesUnreadable(
        accountID: Int64, accountName: String, unreadable: Set<Int64>, logged: Set<Int64>, now: Date,
        locale: Locale = .current
    ) -> ActivityEntry? {
        let new: Int = unreadable.subtracting(logged).count
        guard new > 0 else {
            return nil
        }
        let number: String = ActivityFormat.count(UInt64(new), locale: locale)
        return ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .error,
            text: "Couldn't save \(number) sent \(new == 1 ? "message" : "messages") to Sent", result: nil,
            detail: nil)
    }

    /// The entry for a folder in which moves left second copies of messages,
    /// because the connection broke before the server confirmed them.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - folder: The folder's name.
    ///   - count: How many copies, at least one.
    ///   - now: The time to log.
    ///   - locale: The locale for the count.
    /// - Returns: The entry.
    public static func copiesLeft(
        accountID: Int64, accountName: String, folder: String, count: Int, now: Date, locale: Locale = .current
    ) -> ActivityEntry {
        let copies: String = count == 1 ? "a copy" : "\(ActivityFormat.count(UInt64(count), locale: locale)) copies"
        return ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .error, text: "Left \(copies) in \(folder)",
            result: nil, detail: nil)
    }

    /// Whether a successful round changed nothing: no mail in or out, no
    /// queued action replayed or refused, nothing indexed, and no failure
    /// to reach the outgoing server.
    ///
    /// - Parameter summary: The round's summary.
    /// - Returns: `true` when every count is zero and sending did not fail.
    public static func isQuiet(_ summary: SyncSummary) -> Bool {
        summary.sent == 0 && summary.sendFailures == 0 && summary.newMessages == 0 && summary.actionsApplied == 0
            && summary.actionsRejected == 0 && summary.indexed == 0 && summary.sendError == nil
    }

    /// The details of a round's failure to send: the waiting mail could not
    /// be handed over at all (no outgoing server, no connection, sign-in
    /// refused), while the rest of the round went on.
    ///
    /// - Parameters:
    ///   - message: The core's error text.
    ///   - servers: The account's configured servers, if known.
    /// - Returns: The detail, from the SMTP host when known.
    static func sendDetail(_ message: String, servers: ServerInfo?) -> ActivityErrorDetail {
        ActivityErrorDetail(host: servers.flatMap { host($0.smtpHost) }, message: message, fixable: false)
    }

    /// The text of a failure: "Couldn't reach <host>" for an unreachable
    /// server whose host is known, else the status line's wording.
    ///
    /// - Parameters:
    ///   - failure: The failure.
    ///   - host: The server's host, if known.
    /// - Returns: The text.
    static func failureText(_ failure: SyncFailure, host: String?) -> String {
        switch failure {
        case .offline:
            guard let host else {
                return failure.text
            }
            return "Couldn't reach \(host)"
        case .signIn, .missingSecret, .other:
            return failure.text
        }
    }

    /// A host name, or `nil` when blank.
    ///
    /// - Parameter name: The configured host.
    /// - Returns: The trimmed host, if any.
    static func host(_ name: String) -> String? {
        let trimmed: String = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// "New mail in Inbox" · "3 messages" from live updates (which watch the inbox).
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - count: New messages.
    ///   - now: The time to log.
    ///   - locale: The locale for the count.
    /// - Returns: The entry, or `nil` when nothing new arrived.
    public static func newMail(accountID: Int64, accountName: String, count: UInt32, now: Date, locale: Locale = .current)
        -> ActivityEntry?
    {
        guard count > 0 else {
            return nil
        }
        return ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .done, text: "New mail in Inbox",
            result: ActivityFormat.messages(UInt64(count), locale: locale), detail: nil)
    }

    /// The live connection dropped (it is retried): "Couldn't reach <host>",
    /// or the status line's offline wording when the host is not known.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - host: The IMAP host, if known.
    ///   - error: The core's reason.
    ///   - now: The time to log.
    /// - Returns: The entry.
    public static func pushDropped(accountID: Int64, accountName: String, host: String?, error: String, now: Date)
        -> ActivityEntry
    {
        ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .error,
            text: failureText(.offline, host: host), result: nil,
            detail: ActivityErrorDetail(host: host, message: error, fixable: false))
    }

    /// The server refused the sign-in of the live connection.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - host: The IMAP host, if known.
    ///   - error: The server's reason.
    ///   - now: The time to log.
    /// - Returns: The entry, with "Fix" offered.
    public static func pushSignInFailed(accountID: Int64, accountName: String, host: String?, error: String, now: Date)
        -> ActivityEntry
    {
        ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .error, text: SyncFailure.signIn.text,
            result: nil, detail: ActivityErrorDetail(host: host, message: error, fixable: true))
    }

    /// "Archived 1 conversation" · "0.3 s", "Moved 1 message to Trash" · "0.1 s";
    /// no result when the call took under 0.05 s.
    ///
    /// - Parameters:
    ///   - move: Archive or trash.
    ///   - conversation: Whether a whole conversation moved (else one message).
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - duration: How long the call took.
    ///   - now: The time to log.
    /// - Returns: The entry.
    public static func moved(
        _ move: ActivityMove, conversation: Bool, accountID: Int64?, accountName: String?, duration: Duration, now: Date
    ) -> ActivityEntry {
        let what: String = conversation ? "1 conversation" : "1 message"
        let text: String
        switch move {
        case .archive:
            text = "Archived \(what)"
        case .trash:
            text = "Moved \(what) to Trash"
        case .spam:
            text = "Moved \(what) to Spam"
        case .notSpam:
            text = "Moved \(what) to Inbox"
        }
        return ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .done, text: text,
            result: ActivityFormat.actionDuration(duration), detail: nil)
    }

    /// "Signed in" · "1.2 s" after the sign-in check of an added or fixed account.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - duration: How long the check took.
    ///   - now: The time to log.
    /// - Returns: The entry.
    public static func signedIn(accountID: Int64, accountName: String, duration: Duration, now: Date) -> ActivityEntry {
        ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .done, text: "Signed in",
            result: ActivityFormat.duration(duration), detail: nil)
    }

    /// "Couldn't send N messages" for mail of a removed account that the
    /// server may have, with the subjects and what is known as details.
    ///
    /// - Parameters:
    ///   - messages: The messages.
    ///   - accountName: The name the account had.
    ///   - now: The time to log.
    ///   - locale: The locale for the count.
    /// - Returns: The entry; it belongs to no account that is still there.
    static func undelivered(
        _ messages: [UndeliveredMessage], accountName: String, now: Date, locale: Locale = .current
    ) -> ActivityEntry {
        ActivityEntry(
            time: now, accountID: nil, accountName: accountName, status: .error,
            text: "Couldn't send \(ActivityFormat.messages(UInt64(messages.count), locale: locale))", result: nil,
            detail: ActivityErrorDetail(
                host: nil, message: messages.map { "\($0.subject): \($0.error)" }.joined(separator: "\n"), fixable: false))
    }

    /// "Couldn't delete the sign-in from the Keychain" of a removed account,
    /// with the items that are left as details.
    ///
    /// - Parameters:
    ///   - accountName: The name the account had.
    ///   - reason: Which items, and why.
    ///   - now: The time to log.
    /// - Returns: The entry; it belongs to no account that is still there.
    static func secretNotDeleted(accountName: String, reason: String, now: Date) -> ActivityEntry {
        ActivityEntry(
            time: now, accountID: nil, accountName: accountName, status: .error,
            text: "Couldn't delete the sign-in from the Keychain", result: nil,
            detail: ActivityErrorDetail(host: nil, message: reason, fixable: false))
    }
}
