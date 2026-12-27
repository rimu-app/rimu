import Foundation
import RimuCore

/// What VoiceOver reads for a list row, and which of the row menu's items
/// a row offers as named accessibility actions. Pure: nothing here is drawn.
public enum RowAccessibility {
    /// The list container's label.
    public static let listLabel: String = "Messages"
    /// The Outbox list container's label.
    public static let outboxLabel: String = "Outbox"

    /// The row menu's items offered as named actions on a row, in the order
    /// VoiceOver lists them: Archive, Move to Trash or Delete for Good, Move to Spam or Not
    /// Spam, Star or Unstar, Snooze or Unsnooze, Mark as Read or Unread, and
    /// an Outbox row's Cancel send.
    public static let actionOrder: [RowMenuItem] = [
        .archive, .trash, .deleteForGood, .spam, .notSpam, .star, .unstar, .snooze, .unsnooze, .markRead, .markUnread, .cancelSend,
    ]

    /// The spoken label of a conversation row (or a search result): "Unread"
    /// when unread, the sender, the subject, "3 messages" for a conversation
    /// of several, the preview (or the search snippet) when the row shows
    /// it, the time as the row shows it ("Until …" or "Returned …" around a
    /// snooze), the folder and labels of a search result, "Starred",
    /// "Answered", "Forwarded", "Has attachments", and the account's name when
    /// the row shows the account's icon. Comma-separated; empty parts are left out.
    ///
    /// - Parameters:
    ///   - row: The row.
    ///   - account: The account's name where the row shows its icon, else `nil`.
    ///   - folder: Where the message is, in full, where the row shows it, else `nil`.
    ///   - showsPreview: Whether the row shows its preview line (Settings › Appearance).
    ///   - now: The current time, for the date.
    /// - Returns: The label.
    public static func label(
        for row: MessageRow, account: String?, folder: String? = nil, showsPreview: Bool = true, now: Date = Date()
    ) -> String {
        let preview: String = row.snippet.isEmpty ? row.preview : row.snippet.map(\.text).joined()
        return joined([
            row.isRead ? nil : "Unread",
            MessageFormatting.sender(of: row),
            MessageFormatting.subject(of: row),
            row.threadCount > 1 ? "\(row.threadCount) messages" : nil,
            showsPreview ? preview : nil,
            SnoozeText.rowTime(of: row, now: now) ?? MessageFormatting.listDate(row.date, now: now),
            folder,
            row.isStarred ? "Starred" : nil,
            row.isAnswered ? "Answered" : nil,
            row.isForwarded ? "Forwarded" : nil,
            row.hasAttachments ? "Has attachments" : nil,
            account,
        ])
    }

    /// The spoken label of a message under an expanded conversation:
    /// "Unread" when unread, "Draft" or the sender ("You" for the user), the
    /// preview and the time.
    ///
    /// - Parameters:
    ///   - message: The message.
    ///   - sender: What the row's sender position shows.
    ///   - now: The current time, for the date.
    /// - Returns: The label.
    static func childLabel(for message: MessageRow, sender: ThreadChildRow.SenderLabel, now: Date = Date()) -> String {
        let name: String
        switch sender {
        case .draft:
            name = "Draft"
        case .sender(let text):
            name = text
        }
        return joined([
            message.isRead ? nil : "Unread",
            name,
            message.preview,
            MessageFormatting.listDate(message.date, now: now),
        ])
    }

    /// The spoken label of an Outbox row: the recipient line ("To: Ann +2"),
    /// the subject, the status line, "Has attachments", the account's name
    /// when the row shows its icon, and the time it was queued.
    ///
    /// - Parameters:
    ///   - entry: The waiting message.
    ///   - summary: Its names and attachments, once read.
    ///   - phase: Where it stands.
    ///   - account: The account's name where the row shows its icon, else `nil`.
    ///   - now: The current time, for the date.
    /// - Returns: The label.
    public static func outboxLabel(
        for entry: OutboxEntry, summary: OutgoingSummary?, phase: OutboxPhase, account: String?, now: Date = Date()
    ) -> String {
        joined([
            OutboxPresentation.senderLine(recipients: entry.recipients, people: summary?.people),
            entry.subject.isEmpty ? "(no subject)" : entry.subject,
            OutboxPresentation.snippet(phase),
            (summary?.attachments.isEmpty ?? true) ? nil : "Has attachments",
            account,
            MessageFormatting.listDate(entry.queuedAt == 0 ? nil : entry.queuedAt, now: now),
        ])
    }

    /// The expanded state of a conversation row, for its accessibility value.
    ///
    /// - Parameter isExpanded: Whether it is expanded, or `nil` for a row without children.
    /// - Returns: "Expanded", "Collapsed", or `nil` for no value.
    public static func expansionValue(_ isExpanded: Bool?) -> String? {
        isExpanded.map { $0 ? "Expanded" : "Collapsed" }
    }

    /// The items of a row's menu that become named actions: those in
    /// `actionOrder` that the menu shows enabled, in that order.
    ///
    /// - Parameter entries: The row's menu lines.
    /// - Returns: The items.
    public static func actions(from entries: [RowMenuEntry]) -> [RowMenuItem] {
        actionOrder.filter { entries.contains(.item($0, enabled: true)) }
    }

    /// Every enabled item of a menu, in the menu's order (a sidebar folder row's actions).
    ///
    /// - Parameter entries: The menu's lines.
    /// - Returns: The items.
    public static func enabledItems(of entries: [RowMenuEntry]) -> [RowMenuItem] {
        entries.compactMap { entry in
            switch entry {
            case .item(let item, let enabled):
                return enabled ? item : nil
            case .separator, .reason:
                return nil
            }
        }
    }

    /// Join the non-empty parts with ", ".
    ///
    /// - Parameter parts: The parts; `nil` and blank ones are left out.
    /// - Returns: The label.
    private static func joined(_ parts: [String?]) -> String {
        parts.compactMap { part in
            guard let trimmed = part?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
        .joined(separator: ", ")
    }
}
