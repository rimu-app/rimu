import Foundation
import ShideCore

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
}

/// Turns what the app observes into log entries, in the design's wording:
/// what happened, then a count and/or duration. Only events with a real
/// source in the app are here.
public enum ActivityEvents {
    /// The entries of one account's sync call, in the order the round does
    /// the work: sends, the sync itself, then indexing; or the failure.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - outcome: How the call ended.
    ///   - duration: How long the call took.
    ///   - sendErrors: The outbox's error texts for refused sends.
    ///   - now: The time to log.
    ///   - locale: The locale for the counts.
    /// - Returns: The entries, oldest first.
    public static func syncRound(
        accountID: Int64, accountName: String, outcome: SyncRoundOutcome, duration: Duration, sendErrors: [String],
        now: Date, locale: Locale = .current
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
            var entries: [ActivityEntry] = []
            if summary.sent > 0 {
                entries.append(make(.done, "Sent \(ActivityFormat.messages(UInt64(summary.sent), locale: locale))"))
            }
            if summary.sendFailures > 0 {
                let detail: ActivityErrorDetail? =
                    sendErrors.isEmpty ? nil : ActivityErrorDetail(message: sendErrors.joined(separator: "\n"), fixable: false)
                entries.append(
                    make(
                        .error, "Couldn't send \(ActivityFormat.messages(UInt64(summary.sendFailures), locale: locale))",
                        detail: detail))
            }
            let new: String = ActivityFormat.count(UInt64(summary.newMessages), locale: locale)
            entries.append(make(.done, "Synced", result: "\(new) new · \(ActivityFormat.duration(duration))"))
            if summary.indexed > 0 {
                entries.append(make(.done, "Indexed \(ActivityFormat.messages(UInt64(summary.indexed), locale: locale))"))
            }
            return entries
        case .failed(let failure, let message):
            let detail: ActivityErrorDetail? = message.map { ActivityErrorDetail(message: $0, fixable: failure == .signIn) }
            return [make(.error, failure.text, detail: detail)]
        }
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

    /// The live connection dropped (it is retried): the status line's offline wording.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - error: The core's reason.
    ///   - now: The time to log.
    /// - Returns: The entry.
    public static func pushDropped(accountID: Int64, accountName: String, error: String, now: Date) -> ActivityEntry {
        ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .error, text: SyncFailure.offline.text,
            result: nil, detail: ActivityErrorDetail(message: error, fixable: false))
    }

    /// The server refused the sign-in of the live connection.
    ///
    /// - Parameters:
    ///   - accountID: The account.
    ///   - accountName: Its name.
    ///   - error: The server's reason.
    ///   - now: The time to log.
    /// - Returns: The entry, with "Fix" offered.
    public static func pushSignInFailed(accountID: Int64, accountName: String, error: String, now: Date) -> ActivityEntry {
        ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .error, text: SyncFailure.signIn.text,
            result: nil, detail: ActivityErrorDetail(message: error, fixable: true))
    }

    /// "Archived 1 conversation" · "0.3 s", "Moved 1 message to Trash" · "0.1 s".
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
        }
        return ActivityEntry(
            time: now, accountID: accountID, accountName: accountName, status: .done, text: text,
            result: ActivityFormat.duration(duration), detail: nil)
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
}
