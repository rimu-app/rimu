import Foundation
import ShideCore
import XCTest

@testable import ShideUI

/// The "Older messages" row of a mail tab (Figma 93:8400): its count text,
/// date range and avatars.
final class OlderMessagesSummaryTests: XCTestCase {
    /// UTC, so dates do not move with the machine's time zone.
    private var calendar: Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    /// US English, the design's example format.
    private let locale: Locale = Locale(identifier: "en_US")

    /// "Now" for the tests: 1 Dec 2026, so 2026 dates are this year.
    private let now: Date = Date(timeIntervalSince1970: 1_796_083_200)

    /// A message row.
    ///
    /// - Parameters:
    ///   - id: Message id.
    ///   - day: An ISO day ("2026-11-20") at noon UTC.
    ///   - name: The sender's name.
    ///   - email: The sender's address.
    /// - Returns: The row.
    private func message(_ id: UInt64, _ day: String, name: String?, email: String?) -> MessageRow {
        var row: MessageRow = FakeMailService.row(id: id, read: true)
        let formatter: ISO8601DateFormatter = ISO8601DateFormatter()
        row.date = formatter.date(from: "\(day)T12:00:00Z").map { Int64($0.timeIntervalSince1970) }
        row.fromName = name
        row.fromEmail = email
        return row
    }

    /// The summary of some messages.
    ///
    /// - Parameter others: The hidden messages.
    /// - Returns: The summary.
    private func summary(_ others: [MessageRow]) -> OlderMessagesSummary {
        OlderMessagesSummary(others: others, now: now, calendar: calendar, locale: locale)
    }

    /// The same spaces whatever kind ICU puts around the dash.
    ///
    /// - Parameter text: Formatted text.
    /// - Returns: The text with thin and narrow spaces as plain spaces.
    private func plain(_ text: String?) -> String? {
        text.map { $0.replacingOccurrences(of: "\u{2009}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ") }
    }

    /// One message: singular; four: plural.
    func testCountText() {
        XCTAssertEqual(summary([message(1, "2026-11-20", name: "Anna", email: "anna@x.org")]).text, "1 more message in this thread")
        let four: [MessageRow] = (1...4).map { message(UInt64($0), "2026-11-2\($0)", name: "Anna", email: "anna@x.org") }
        XCTAssertEqual(summary(four).text, "4 more messages in this thread")
    }

    /// One day; days of one month; days across months; another year.
    func testDateRanges() {
        XCTAssertEqual(
            plain(summary([message(1, "2026-11-20", name: "A", email: nil), message(2, "2026-11-20", name: "B", email: nil)]).dateRange),
            "Nov 20")
        XCTAssertEqual(
            plain(summary([message(1, "2026-11-20", name: "A", email: nil), message(2, "2026-11-26", name: "B", email: nil)]).dateRange),
            "Nov 20 – 26")
        XCTAssertEqual(
            plain(summary([message(1, "2026-11-28", name: "A", email: nil), message(2, "2026-12-02", name: "B", email: nil)]).dateRange),
            "Nov 28 – Dec 2")
        XCTAssertEqual(
            plain(summary([message(2, "2026-12-02", name: "B", email: nil), message(1, "2026-11-28", name: "A", email: nil)]).dateRange),
            "Nov 28 – Dec 2", "order does not matter")
        let lastYear: String? = plain(summary([message(1, "2025-03-04", name: "A", email: nil)]).dateRange)
        XCTAssertEqual(lastYear, "Mar 4, 2025")
        var undated: MessageRow = message(1, "2026-11-20", name: "A", email: nil)
        undated.date = nil
        XCTAssertNil(summary([undated]).dateRange)
    }

    /// Up to three distinct senders, oldest first, as initials.
    func testAvatars() {
        let others: [MessageRow] = [
            message(1, "2026-11-20", name: "Anna Petrova", email: "anna@x.org"),
            message(2, "2026-11-21", name: "Anna P", email: "ANNA@x.org"),
            message(3, "2026-11-22", name: "Boris", email: "boris@x.org"),
            message(4, "2026-11-23", name: nil, email: "carl.d@x.org"),
            message(5, "2026-11-24", name: "Dana", email: "dana@x.org"),
        ]
        XCTAssertEqual(summary(others).avatarInitials, ["AP", "B", "CD"])
        XCTAssertEqual(summary(others.reversed()).avatarInitials, ["AP", "B", "CD"], "oldest first by date")
        XCTAssertEqual(summary([]).avatarInitials, [])
    }
}
