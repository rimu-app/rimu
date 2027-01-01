import Foundation
import RimuCore

/// Which header a day of the log gets: "LOG · TODAY" or, under the Errors
/// filter, "ERRORS · TODAY".
public enum ActivityLogKind: Sendable {
    /// The whole log.
    case log
    /// Only errors.
    case errors

    /// The header's first word.
    var prefix: String {
        switch self {
        case .log:
            return "LOG"
        case .errors:
            return "ERRORS"
        }
    }
}

/// One day of the log under its header.
public struct ActivitySection: Equatable, Identifiable, Sendable {
    /// The start of the day.
    public let day: Date
    /// "LOG · TODAY", "LOG · YESTERDAY", "LOG · NOV 27".
    public let title: String
    /// The day's entries, newest first.
    public let entries: [ActivityEntry]

    /// Identifies the section by its day.
    public var id: Date {
        day
    }
}

/// The Activity window's wording and number formats, as small pure functions.
public enum ActivityFormat {
    /// "09:42:10": 24-hour time with seconds, in the calendar's time zone.
    ///
    /// - Parameters:
    ///   - date: The time.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The text.
    public static func time(_ date: Date, calendar: Calendar = .current) -> String {
        let style: Date.VerbatimFormatStyle = Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
            timeZone: calendar.timeZone, calendar: calendar)
        return date.formatted(style)
    }

    /// A count with grouped digits ("1,204,388").
    ///
    /// - Parameters:
    ///   - value: The count.
    ///   - locale: The locale for the separators.
    /// - Returns: The text.
    public static func count(_ value: UInt64, locale: Locale = .current) -> String {
        value.formatted(.number.grouping(.automatic).locale(locale))
    }

    /// "3 messages", "1 message".
    ///
    /// - Parameters:
    ///   - value: The count.
    ///   - locale: The locale for the separators.
    /// - Returns: The text.
    public static func messages(_ value: UInt64, locale: Locale = .current) -> String {
        value == 1 ? "1 message" : "\(count(value, locale: locale)) messages"
    }

    /// "0.6 s": seconds with one decimal.
    ///
    /// - Parameter duration: The time taken.
    /// - Returns: The text.
    public static func duration(_ duration: Duration) -> String {
        let parts: (seconds: Int64, attoseconds: Int64) = duration.components
        let seconds: Double = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        return String(format: "%.1f s", seconds)
    }

    /// The duration on an action's row: "0.3 s", or `nil` when it would read
    /// "0.0 s" (under 0.05 s), so the row shows no result.
    ///
    /// - Parameter duration: The time the action took.
    /// - Returns: The text, or `nil` for a duration that rounds to zero.
    public static func actionDuration(_ duration: Duration) -> String? {
        duration < .milliseconds(50) ? nil : self.duration(duration)
    }

    /// "6.2 GB": a size on disk in decimal units.
    ///
    /// - Parameters:
    ///   - bytes: The size.
    ///   - locale: The locale for the number.
    /// - Returns: The text.
    public static func bytes(_ bytes: UInt64, locale: Locale = .current) -> String {
        Int64(clamping: bytes).formatted(.byteCount(style: .file).locale(locale))
    }

    /// The footer: "1,204,388 messages · 6.2 GB on this Mac".
    ///
    /// - Parameters:
    ///   - stats: The store's statistics.
    ///   - locale: The locale for the numbers.
    /// - Returns: The text.
    public static func storageLine(_ stats: StorageStats, locale: Locale = .current) -> String {
        "\(messages(stats.messages, locale: locale)) · \(bytes(stats.bytes, locale: locale)) on this Mac"
    }

    /// The footer's text: the whole line once there are statistics, the
    /// message count alone ("237,276 messages") while only that is known,
    /// and nothing before either is read.
    ///
    /// - Parameters:
    ///   - storage: The store's statistics, remembered or measured.
    ///   - messageCount: The message count, read before the size is measured.
    ///   - locale: The locale for the numbers.
    /// - Returns: The text, empty when nothing is known yet.
    public static func footerLine(storage: StorageStats?, messageCount: UInt64?, locale: Locale = .current) -> String {
        if let storage {
            return storageLine(storage, locale: locale)
        }
        if let messageCount {
            return messages(messageCount, locale: locale)
        }
        return ""
    }

    /// A day's header: "LOG · TODAY", "LOG · YESTERDAY", then "LOG · NOV 27"
    /// (with the year for days outside the current year).
    ///
    /// - Parameters:
    ///   - kind: Log or errors.
    ///   - day: Any time on the day.
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale for the month name.
    /// - Returns: The header.
    public static func dayTitle(
        _ kind: ActivityLogKind, day: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let name: String
        if calendar.isDate(day, inSameDayAs: now) {
            name = "TODAY"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(day, inSameDayAs: yesterday)
        {
            name = "YESTERDAY"
        } else {
            var style: Date.FormatStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated).day()
            if calendar.component(.year, from: day) != calendar.component(.year, from: now) {
                style = style.year()
            }
            name = day.formatted(style).uppercased(with: locale)
        }
        return "\(kind.prefix) · \(name)"
    }

    /// Group entries by day, newest day first, each under its header.
    ///
    /// - Parameters:
    ///   - entries: The entries, newest first.
    ///   - kind: Log or errors (the header word).
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale for the month names.
    /// - Returns: The sections.
    public static func sections(
        _ entries: [ActivityEntry], kind: ActivityLogKind, now: Date, calendar: Calendar = .current,
        locale: Locale = .current
    ) -> [ActivitySection] {
        var sections: [ActivitySection] = []
        var day: Date?
        var current: [ActivityEntry] = []
        for entry in entries {
            let start: Date = calendar.startOfDay(for: entry.time)
            if start != day {
                if let day, !current.isEmpty {
                    sections.append(
                        ActivitySection(
                            day: day, title: dayTitle(kind, day: day, now: now, calendar: calendar, locale: locale),
                            entries: current))
                }
                day = start
                current = []
            }
            current.append(entry)
        }
        if let day, !current.isEmpty {
            sections.append(
                ActivitySection(
                    day: day, title: dayTitle(kind, day: day, now: now, calendar: calendar, locale: locale), entries: current))
        }
        return sections
    }

    /// The details block's text: the account and host on the first line, the
    /// raw message below ("Rimu OSS · accounts.google.com\ninvalid_grant…");
    /// for a lost Undo where the messages are, and their subjects
    /// ("Rimu OSS · still in Archive\nHello"), if they are still kept.
    ///
    /// - Parameter entry: An entry with details.
    /// - Returns: The text, or the empty string without details.
    public static func detailText(_ entry: ActivityEntry) -> String {
        guard let detail = entry.detail else {
            return ""
        }
        let source: String = [entry.accountName, detail.host].compactMap { $0 }.joined(separator: " · ")
        return [source, detail.message].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Plain text of what the window shows, for Copy log and Export log…:
    /// the RUNNING section (when given), then each day's rows, errors with
    /// their details indented below.
    ///
    /// - Parameters:
    ///   - operations: The running operations, or `nil` to leave the section out.
    ///   - sections: The days of the log.
    ///   - calendar: The calendar and time zone for the times.
    ///   - locale: The locale for the counts.
    /// - Returns: The text, each line ending in a newline, blocks a blank line apart.
    public static func plainText(
        operations: [ActivityOperation]?, sections: [ActivitySection], calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        var blocks: [String] = []
        if let operations {
            var lines: [String] = ["RUNNING"]
            if operations.isEmpty {
                lines.append("Nothing running")
            }
            for operation in operations {
                let parts: [String?] = [operation.accountName, operation.task.title, operation.counts(locale: locale)]
                lines.append(parts.compactMap { $0 }.joined(separator: "  "))
            }
            blocks.append(lines.map { "\($0)\n" }.joined())
        }
        for section in sections {
            var lines: [String] = [section.title]
            for entry in section.entries {
                lines.append(contentsOf: plainLines(entry, calendar: calendar))
            }
            blocks.append(lines.map { "\($0)\n" }.joined())
        }
        return blocks.joined(separator: "\n")
    }

    /// One entry's plain-text lines.
    ///
    /// - Parameters:
    ///   - entry: The entry.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The row line, then any detail lines indented under the text.
    static func plainLines(_ entry: ActivityEntry, calendar: Calendar) -> [String] {
        let time: String = self.time(entry.time, calendar: calendar)
        var parts: [String] = [time]
        if let name = entry.accountName {
            parts.append(name)
        }
        switch entry.status {
        case .error:
            parts.append("Error: \(entry.text)")
        case .done, .running:
            parts.append(entry.text)
        }
        if let result = entry.result {
            parts.append(result)
        }
        var lines: [String] = [parts.joined(separator: "  ")]
        let indent: String = String(repeating: " ", count: time.count + 2)
        if entry.detail != nil {
            lines.append(contentsOf: detailText(entry).split(separator: "\n", omittingEmptySubsequences: false).map { indent + $0 })
        }
        return lines
    }
}
