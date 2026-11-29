import Foundation
import ShideCore

/// What the "Older messages" row of a mail tab (Figma 93:8400) says about the
/// messages of the thread that are not shown: "4 more messages in this
/// thread", their date range ("Nov 20 – 26", "Nov 28 – Dec 2", or one date
/// when they share a day) and the initials of up to three distinct senders,
/// oldest first.
public struct OlderMessagesSummary: Equatable, Sendable {
    /// Most avatars the row shows.
    public static let maxAvatars: Int = 3

    /// "1 more message in this thread" or "4 more messages in this thread".
    public let text: String
    /// The date range of the messages, or `nil` when none has a date.
    public let dateRange: String?
    /// Initials of up to three distinct senders, oldest first.
    public let avatarInitials: [String]

    /// Summarise the hidden messages of a thread.
    ///
    /// - Parameters:
    ///   - others: The messages not shown, in any order.
    ///   - now: The current time (dates outside its year get the year).
    ///   - calendar: The calendar and time zone dates are read in.
    ///   - locale: The locale dates are written in.
    public init(others: [MessageRow], now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) {
        let count: Int = others.count
        text = count == 1 ? "1 more message in this thread" : "\(count) more messages in this thread"
        let oldestFirst: [MessageRow] = others.sorted { ($0.date ?? .min, $0.id) < ($1.date ?? .min, $1.id) }
        avatarInitials = Self.initials(of: oldestFirst)
        let dates: [Date] = oldestFirst.compactMap { $0.date.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
        dateRange = Self.range(of: dates, now: now, calendar: calendar, locale: locale)
    }

    /// Initials of the first distinct senders (by address, else by name).
    ///
    /// - Parameter messages: The messages, oldest first.
    /// - Returns: Up to `maxAvatars` initials.
    private static func initials(of messages: [MessageRow]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for message in messages where result.count < maxAvatars {
            let sender: String = MessageFormatting.sender(of: message)
            let key: String = (message.fromEmail.flatMap { $0.isEmpty ? nil : $0 } ?? sender).lowercased()
            guard seen.insert(key).inserted else {
                continue
            }
            result.append(MessageFromRow.initials(of: sender))
        }
        return result
    }

    /// The range from the first to the last date, written compactly.
    ///
    /// - Parameters:
    ///   - dates: The dates, oldest first.
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale.
    /// - Returns: One date when all fall on one day, else an interval; `nil` without dates.
    private static func range(of dates: [Date], now: Date, calendar: Calendar, locale: Locale) -> String? {
        guard let first = dates.first, let last = dates.last else {
            return nil
        }
        let thisYear: Bool = calendar.isDate(first, equalTo: now, toGranularity: .year)
            && calendar.isDate(last, equalTo: now, toGranularity: .year)
        if calendar.isDate(first, inSameDayAs: last) {
            var style: Date.FormatStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated).day()
            if !thisYear {
                style = style.year()
            }
            return first.formatted(style)
        }
        var style: Date.IntervalFormatStyle = Date.IntervalFormatStyle(
            locale: locale, calendar: calendar, timeZone: calendar.timeZone
        ).month(.abbreviated).day()
        if !thisYear {
            style = style.year()
        }
        return (first..<last).formatted(style)
    }
}
