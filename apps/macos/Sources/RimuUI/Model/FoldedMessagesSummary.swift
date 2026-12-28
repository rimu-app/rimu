import Foundation
import RimuCore

/// What the "Older messages" row (Figma 11:915) says about the folded
/// messages: "N earlier messages", their date range ("Nov 20 – 25",
/// "Nov 28 – Dec 2", one date when they share a day, the year outside the
/// current one) and the initials of up to three distinct senders, the most
/// recent first.
public struct FoldedMessagesSummary: Equatable, Sendable {
    /// Most avatars the row shows.
    public static let maxAvatars: Int = 3

    /// "N earlier messages" (at least four messages fold, so never singular).
    public let text: String
    /// The date range, or `nil` when no folded message has a date.
    public let dateRange: String?
    /// Initials of the most recent distinct senders, most recent first (the plain avatars).
    public let avatarInitials: [String]
    /// The same senders, for the coloured avatars.
    let avatarSenders: [AvatarSender]

    /// Summarise the folded messages.
    ///
    /// - Parameters:
    ///   - folded: The folded messages, in any order.
    ///   - now: The current time (dates outside its year get the year).
    ///   - calendar: The calendar and time zone dates are read in.
    ///   - locale: The locale dates are written in.
    public init(folded: [MessageRow], now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) {
        text = "\(folded.count) earlier messages"
        let oldestFirst: [MessageRow] = folded.sorted { ($0.date ?? .min, $0.id) < ($1.date ?? .min, $1.id) }
        let senders: [(initials: String, sender: AvatarSender)] = Self.senders(of: oldestFirst.reversed())
        avatarInitials = senders.map(\.initials)
        avatarSenders = senders.map(\.sender)
        let dates: [Date] = oldestFirst.compactMap { $0.date.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
        dateRange = Self.range(of: dates, now: now, calendar: calendar, locale: locale)
    }

    /// The first distinct senders (by mailbox, `SenderAddresses.same`, else by name) with their plain initials.
    ///
    /// - Parameter messages: The messages, most recent first.
    /// - Returns: Up to `maxAvatars` senders.
    private static func senders(of messages: [MessageRow]) -> [(initials: String, sender: AvatarSender)] {
        var seen: [String] = []
        var result: [(initials: String, sender: AvatarSender)] = []
        for message in messages where result.count < maxAvatars {
            let sender: String = MessageFormatting.sender(of: message)
            let key: String = message.fromEmail.flatMap { $0.isEmpty ? nil : $0 } ?? sender.lowercased()
            guard !seen.contains(where: { SenderAddresses.same($0, key) }) else {
                continue
            }
            seen.append(key)
            result.append((MessageFromRow.initials(of: sender), AvatarSender(name: message.fromName, email: message.fromEmail)))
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
