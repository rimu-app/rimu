import Foundation
import RimuCore

/// What the Snooze command does to a set of conversations: hide them until
/// a chosen time, or, for conversations that are snoozed (the Snoozed
/// mailbox), bring them back at once.
public enum SnoozeAction: Equatable, Sendable {
    /// Hide until a time.
    case snooze
    /// Bring back to the Inbox now.
    case unsnooze

    /// The command's title in menus, the palette and tooltips.
    public var title: String {
        switch self {
        case .snooze: return "Snooze"
        case .unsnooze: return "Unsnooze"
        }
    }

    /// Why Snooze is unavailable outside an Inbox.
    public static let onlyInInbox: String = "Only conversations in an Inbox can be snoozed"

    /// What the command does to some conversations and whether it can run.
    ///
    /// Conversations that are all snoozed are unsnoozed. Otherwise they are
    /// snoozed, which needs every one of them to be in an Inbox and none
    /// to be snoozed already: a selection that mixes the two, or mail in
    /// Spam, Trash, Sent or Drafts, has the command disabled.
    ///
    /// - Parameters:
    ///   - rows: The conversations acted on.
    ///   - sections: The sidebar's accounts with their mailboxes.
    /// - Returns: The action, and whether it can run.
    public static func resolve(rows: [MessageRow], in sections: [AccountSection]) -> (action: SnoozeAction, enabled: Bool) {
        guard !rows.isEmpty else {
            return (.snooze, false)
        }
        let snoozed: Int = rows.filter { $0.snoozedUntil != nil }.count
        if snoozed == rows.count {
            return (.unsnooze, true)
        }
        let inboxes: Set<Int64> = Set(sections.flatMap(\.mailboxes).filter { $0.kind == .inbox }.map(\.id))
        let allInInbox: Bool = rows.allSatisfy { row in row.mailboxId.map(inboxes.contains) ?? false }
        return (.snooze, snoozed == 0 && allInInbox)
    }
}

/// A conversation's snooze, kept so that "Unsnooze" can be undone.
public struct SnoozeRecord: Equatable, Sendable {
    /// The conversation.
    public let threadID: Int64
    /// When it was to return (Unix seconds).
    public let until: Int64

    /// Create a record.
    ///
    /// - Parameters:
    ///   - threadID: The conversation.
    ///   - until: When it was to return (Unix seconds).
    public init(threadID: Int64, until: Int64) {
        self.threadID = threadID
        self.until = until
    }
}

/// The wording of Snooze: the bars, and the time in a list row.
public enum SnoozeText {
    /// The bar after snoozing: "Snoozed until Wed 08:00", or "Snoozed 3
    /// conversations until Wed 08:00" for several.
    ///
    /// - Parameters:
    ///   - count: Conversations snoozed.
    ///   - until: When they return.
    ///   - now: The current time.
    /// - Returns: The text.
    public static func snoozed(count: Int, until: Date, now: Date = Date()) -> String {
        let time: String = LaterTimes.label(until, now: now)
        return count == 1 ? "Snoozed until \(time)" : "Snoozed \(count) conversations until \(time)"
    }

    /// The bar after "Unsnooze": "Moved back to Inbox", or "Moved 3
    /// conversations back to Inbox" for several.
    ///
    /// - Parameter count: Conversations brought back.
    /// - Returns: The text.
    public static func unsnoozed(count: Int) -> String {
        count == 1 ? "Moved back to Inbox" : "Moved \(count) conversations back to Inbox"
    }

    /// What a list row shows where its time normally is: "Until Wed
    /// 08:00" while snoozed, "Returned 08:00" once back, else `nil`.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - now: The current time.
    /// - Returns: The text, or `nil` for the row's own date.
    public static func rowTime(of row: MessageRow, now: Date = Date()) -> String? {
        if let until = row.snoozedUntil {
            return "Until \(LaterTimes.label(Date(timeIntervalSince1970: TimeInterval(until)), now: now))"
        }
        if let returned = row.returnedAt {
            return "Returned \(LaterTimes.label(Date(timeIntervalSince1970: TimeInterval(returned)), now: now))"
        }
        return nil
    }
}
