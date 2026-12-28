import Foundation
import RimuCore

/// Text formatting for message rows and headers.
public enum MessageFormatting {
    /// The sender as shown: display name, else address, else a placeholder.
    ///
    /// - Parameter row: The message.
    /// - Returns: The sender text.
    public static func sender(of row: MessageRow) -> String {
        if let name = row.fromName, !name.isEmpty {
            return name
        }
        if let email = row.fromEmail, !email.isEmpty {
            return email
        }
        return "(no sender)"
    }

    /// The sender as shown in a conversation: "You" for the user's own
    /// messages (sent from one of their addresses), else `sender(of:)`.
    ///
    /// - Parameters:
    ///   - row: The message.
    ///   - ownAddresses: The user's addresses, lower-cased.
    /// - Returns: The sender text.
    public static func sender(of row: MessageRow, ownAddresses: Set<String>) -> String {
        if let email = row.fromEmail?.lowercased(), ownAddresses.contains(email) {
            return "You"
        }
        return sender(of: row)
    }

    /// The subject, or a placeholder when empty.
    ///
    /// - Parameter row: The message.
    /// - Returns: The subject text.
    public static func subject(of row: MessageRow) -> String {
        row.subject.isEmpty ? "(no subject)" : row.subject
    }

    /// A compact list date: time today, "Yesterday", day and month this year,
    /// otherwise the short date.
    ///
    /// - Parameters:
    ///   - unixSeconds: The `Date` header as Unix seconds, if any.
    ///   - now: The current time.
    ///   - calendar: The calendar to compare days in.
    /// - Returns: The text, empty without a date.
    public static func listDate(_ unixSeconds: Int64?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let unixSeconds else {
            return ""
        }
        let date: Date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return "Yesterday"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    /// When a person's last message was: "Today, 09:42", else as in the list.
    ///
    /// - Parameters:
    ///   - unixSeconds: The date as Unix seconds, if any.
    ///   - now: The current time.
    ///   - calendar: The calendar to compare days in.
    /// - Returns: The text, empty without a date.
    static func contactDate(_ unixSeconds: Int64?, now: Date = Date(), calendar: Calendar = .current) -> String {
        let text: String = listDate(unixSeconds, now: now, calendar: calendar)
        guard let unixSeconds,
            calendar.isDate(Date(timeIntervalSince1970: TimeInterval(unixSeconds)), inSameDayAs: now)
        else {
            return text
        }
        return "Today, \(text)"
    }

    /// A full date for the reading pane header.
    ///
    /// - Parameter unixSeconds: The `Date` header as Unix seconds, if any.
    /// - Returns: The text, empty without a date.
    public static func fullDate(_ unixSeconds: Int64?) -> String {
        guard let unixSeconds else {
            return ""
        }
        return Date(timeIntervalSince1970: TimeInterval(unixSeconds)).formatted(date: .abbreviated, time: .shortened)
    }

    /// A day and time for a caption: "Nov 30, 07:30" (the abbreviated month
    /// and day, then the time as the system shows short times).
    ///
    /// - Parameter unixSeconds: The date as Unix seconds, if any.
    /// - Returns: The text, empty without a date.
    public static func dayAndTime(_ unixSeconds: Int64?) -> String {
        guard let unixSeconds else {
            return ""
        }
        let date: Date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        return "\(date.formatted(.dateTime.month(.abbreviated).day())), \(date.formatted(date: .omitted, time: .shortened))"
    }

    /// The list group a message falls in: "Today", "Yesterday", else month and
    /// year ("November 2026"); "No date" without a date.
    ///
    /// - Parameters:
    ///   - unixSeconds: The `Date` header as Unix seconds, if any.
    ///   - now: The current time.
    ///   - calendar: The calendar to compare days in.
    /// - Returns: The group label.
    public static func groupLabel(_ unixSeconds: Int64?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let unixSeconds else {
            return "No date"
        }
        let date: Date = Date(timeIntervalSince1970: TimeInterval(unixSeconds))
        if calendar.isDate(date, inSameDayAs: now) {
            return "Today"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return date.formatted(.dateTime.month(.wide).year())
    }
}
