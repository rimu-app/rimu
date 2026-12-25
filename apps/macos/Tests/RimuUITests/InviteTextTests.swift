import XCTest

@testable import RimuUI

/// The wording of the invitation card: the date line, the guests line, the
/// first lines, the answers, the bar and the file name.
final class InviteTextTests: XCTestCase {
    /// A British English locale, as the Figma frames are written.
    private let british: Locale = Locale(identifier: "en_GB")
    /// The Mac's zone in the tests.
    private let london: TimeZone = TimeZone(identifier: "Europe/London") ?? .gmt

    /// A Gregorian calendar.
    private var gregorian: Calendar {
        Calendar(identifier: .gregorian)
    }

    /// A moment given as a wall-clock time in a zone.
    ///
    /// - Parameters:
    ///   - text: "2026-12-02 14:00".
    ///   - zone: The zone's identifier.
    /// - Returns: The moment.
    private func instant(_ text: String, in zone: String = "Europe/London") -> RimuUI.InviteTime {
        let formatter: DateFormatter = DateFormatter()
        formatter.calendar = gregorian
        formatter.timeZone = TimeZone(identifier: zone)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return .instant(formatter.date(from: text) ?? Date(timeIntervalSince1970: 0), tzid: zone)
    }

    /// The date line in the test locale and zone.
    ///
    /// - Parameters:
    ///   - start: When it starts.
    ///   - end: When it ends.
    ///   - locale: The locale.
    ///   - zone: The Mac's zone.
    /// - Returns: The line.
    private func when(_ start: RimuUI.InviteTime, _ end: RimuUI.InviteTime?, locale: Locale? = nil, zone: TimeZone? = nil) -> String {
        InviteText.when(start: start, end: end, calendar: gregorian, locale: locale ?? british, timeZone: zone ?? london)
    }

    // MARK: Dates

    /// A timed event on one day, across days, and without an end.
    func testTimedEvents() {
        XCTAssertEqual(when(instant("2026-12-02 14:00"), instant("2026-12-02 15:00")), "Wed 2 Dec 2026, 14:00 – 15:00")
        XCTAssertEqual(
            when(instant("2026-12-02 22:00"), instant("2026-12-03 01:00")), "Wed 2 Dec 2026, 22:00 – Thu 3 Dec 2026, 01:00")
        XCTAssertEqual(when(instant("2026-12-02 14:00"), nil), "Wed 2 Dec 2026, 14:00")
    }

    /// An all-day event on one day and over several, the year on both ends when they differ.
    func testAllDayEvents() {
        let start: RimuUI.InviteTime = .allDay(year: 2026, month: 12, day: 10)
        XCTAssertEqual(when(start, nil), "Thu 10 Dec 2026, all day")
        XCTAssertEqual(when(start, start), "Thu 10 Dec 2026, all day", "the last day is the first")
        XCTAssertEqual(when(start, .allDay(year: 2026, month: 12, day: 11)), "Thu 10 Dec – Fri 11 Dec 2026, all day")
        XCTAssertEqual(
            when(.allDay(year: 2026, month: 12, day: 31), .allDay(year: 2027, month: 1, day: 1)),
            "Thu 31 Dec 2026 – Fri 1 Jan 2027, all day")
        XCTAssertEqual(
            when(start, nil, zone: TimeZone(identifier: "Pacific/Auckland")), "Thu 10 Dec 2026, all day",
            "a day is the same day in every zone")
    }

    /// A moment is shown in the Mac's zone; across midnight there it gets both dates.
    func testMomentsAreShownInTheMacsZone() {
        let start: RimuUI.InviteTime = instant("2026-12-02 14:00", in: "America/New_York")
        let end: RimuUI.InviteTime = instant("2026-12-02 15:00", in: "America/New_York")
        XCTAssertEqual(when(start, end), "Wed 2 Dec 2026, 19:00 – 20:00")
        XCTAssertEqual(
            when(start, end, zone: TimeZone(identifier: "Pacific/Auckland")), "Thu 3 Dec 2026, 08:00 – 09:00",
            "the next day in New Zealand")
        XCTAssertEqual(
            when(instant("2026-12-02 22:00"), instant("2026-12-02 23:30"), zone: TimeZone(identifier: "Europe/Berlin")),
            "Wed 2 Dec 2026, 23:00 – Thu 3 Dec 2026, 00:30")
    }

    /// Around a clock change the moments keep their real times.
    func testAClockChange() {
        // London moves to summer time at 01:00 GMT on 29 March 2026.
        let start: RimuUI.InviteTime = instant("2026-03-29 00:30", in: "GMT")
        let end: RimuUI.InviteTime = instant("2026-03-29 01:30", in: "GMT")
        XCTAssertEqual(when(start, end), "Sun 29 Mar 2026, 00:30 – 02:30")
    }

    /// A floating time is written as given, in any zone, even one a clock change skips there.
    func testFloatingTimesAreWrittenAsGiven() {
        let start: RimuUI.InviteTime = .floating(year: 2026, month: 3, day: 29, hour: 1, minute: 30)
        let end: RimuUI.InviteTime = .floating(year: 2026, month: 3, day: 29, hour: 2, minute: 0)
        XCTAssertEqual(when(start, end), "Sun 29 Mar 2026, 01:30 – 02:00")
        XCTAssertEqual(when(start, end, zone: TimeZone(identifier: "Pacific/Auckland")), "Sun 29 Mar 2026, 01:30 – 02:00")
    }

    /// The clock follows the locale: 12-hour with American English.
    func testTwelveHourClock() {
        let american: Locale = Locale(identifier: "en_US")
        XCTAssertEqual(
            when(instant("2026-12-02 14:00"), instant("2026-12-02 15:00"), locale: american),
            "Wed Dec 2 2026, 2:00\u{202F}PM – 3:00\u{202F}PM")
    }

    // MARK: Guests

    /// Organizer first, then the others, then "you"; the last joined with "and".
    func testGuests() {
        XCTAssertEqual(
            InviteText.guests(organizer: "Anna Petrova", guests: ["Tomás Ruiz", "Mira Chen"], youAreGuest: true),
            "Anna Petrova (organizer), Tomás Ruiz, Mira Chen and you")
        XCTAssertEqual(
            InviteText.guests(organizer: "Olga Ivanova", guests: [], youAreGuest: true), "Olga Ivanova (organizer) and you")
        XCTAssertEqual(
            InviteText.guests(organizer: "Anna Petrova", guests: ["Tomás Ruiz", "Mira Chen"], youAreGuest: false),
            "Anna Petrova (organizer), Tomás Ruiz, Mira Chen")
        XCTAssertEqual(InviteText.guests(organizer: "Anna Petrova", guests: [], youAreGuest: false), "Anna Petrova (organizer)")
        XCTAssertEqual(
            InviteText.guests(organizer: "Anna Petrova", guests: ["Tomás Ruiz"], youAreGuest: false),
            "Anna Petrova (organizer), Tomás Ruiz", "\"and\" only before \"you\" or \"N more\", as drawn")
        XCTAssertEqual(InviteText.guests(organizer: nil, guests: ["Tomás Ruiz"], youAreGuest: true), "Tomás Ruiz and you")
        XCTAssertNil(InviteText.guests(organizer: nil, guests: [], youAreGuest: true))
        XCTAssertNil(InviteText.guests(organizer: nil, guests: [], youAreGuest: false))
    }

    /// Past three named people: the first three and "and N more", N counting the user.
    func testManyGuests() {
        let others: [String] = ["Tomás Ruiz", "Mira Chen"] + (1...8).map { "Guest \($0)" }
        XCTAssertEqual(
            InviteText.guests(organizer: "Anna Petrova", guests: others, youAreGuest: true),
            "Anna Petrova (organizer), Tomás Ruiz, Mira Chen and 9 more")
        XCTAssertEqual(
            InviteText.guests(organizer: "Anna Petrova", guests: others, youAreGuest: false),
            "Anna Petrova (organizer), Tomás Ruiz, Mira Chen and 8 more")
        XCTAssertEqual(
            InviteText.guests(organizer: "Anna Petrova", guests: ["Tomás Ruiz", "Mira Chen", "Leilani Kahale"], youAreGuest: false),
            "Anna Petrova (organizer), Tomás Ruiz, Mira Chen and 1 more")
    }

    // MARK: Lines and answers

    /// The first line of an updated or cancelled event; none otherwise.
    func testFirstLines() {
        XCTAssertEqual(InviteText.firstLine(.updated(.accepted), organizer: "Anna"), "Updated. You accepted the earlier time.")
        XCTAssertEqual(
            InviteText.firstLine(.updated(.maybe), organizer: "Anna"), "Updated. You answered maybe to the earlier time.")
        XCTAssertEqual(InviteText.firstLine(.updated(.declined), organizer: nil), "Updated. You declined the earlier time.")
        XCTAssertEqual(InviteText.firstLine(.cancelled, organizer: "Anna Petrova"), "Cancelled by Anna Petrova")
        XCTAssertEqual(InviteText.firstLine(.cancelled, organizer: nil), "Cancelled")
        XCTAssertNil(InviteText.firstLine(.unanswered, organizer: "Anna"))
        XCTAssertNil(InviteText.firstLine(.readOnly, organizer: "Anna"))
        for answer in RimuUI.InviteAnswer.allCases {
            XCTAssertNil(InviteText.firstLine(.answered(answer), organizer: "Anna"))
        }
    }

    /// Every answer has its button, answered text, first line and bar.
    func testEveryAnswerIsWorded() {
        let expected: [RimuUI.InviteAnswer: (button: String, answered: String, toast: String)] = [
            .accepted: ("Accept", "You accepted", "Accepted, reply to Anna Petrova queued"),
            .maybe: ("Maybe", "You answered maybe", "Answered maybe, reply to Anna Petrova queued"),
            .declined: ("Decline", "You declined", "Declined, reply to Anna Petrova queued"),
        ]
        for answer in RimuUI.InviteAnswer.allCases {
            XCTAssertEqual(InviteText.button(answer), expected[answer]?.button)
            XCTAssertEqual(InviteText.answered(answer), expected[answer]?.answered)
            XCTAssertEqual(InviteText.toast(answer, organizer: "Anna Petrova"), expected[answer]?.toast)
            XCTAssertNotNil(InviteText.firstLine(.updated(answer), organizer: nil))
        }
        XCTAssertEqual(RimuUI.InviteAnswer.allCases, [.accepted, .maybe, .declined], "the buttons' and the menu's order")
    }

    // MARK: Files

    /// The file is named after the title, cleaned, or "Invitation".
    func testFileNames() {
        XCTAssertEqual(InviteText.fileName(title: "Q1 roadmap review"), "Q1 roadmap review.ics")
        XCTAssertEqual(InviteText.fileName(title: ""), "Invitation.ics")
        XCTAssertEqual(InviteText.fileName(title: "  ..  "), "Invitation.ics")
        XCTAssertEqual(InviteText.fileName(title: "a/b:c\\d\ne"), "a-b-c-d-e.ics")
        XCTAssertEqual(InviteText.fileName(title: "../../etc"), "-..-etc.ics")
        XCTAssertEqual(InviteText.fileName(title: String(repeating: "x", count: 300)).count, 104)
    }
}
