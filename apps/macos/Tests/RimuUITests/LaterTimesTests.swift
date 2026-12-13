import XCTest

@testable import RimuUI

/// The preset times of the Snooze and Send Later menus and how a chosen time is written.
final class LaterTimesTests: XCTestCase {
    /// A calendar in a time zone, weeks as in the UK.
    ///
    /// - Parameter zone: The time zone's identifier.
    /// - Returns: The calendar.
    private func calendar(_ zone: String = "Europe/London") -> Calendar {
        var calendar: Calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }

    /// A local time in a calendar.
    ///
    /// - Parameters:
    ///   - text: "2026-12-01 09:30".
    ///   - calendar: The calendar and time zone.
    /// - Returns: The instant.
    private func at(_ text: String, _ calendar: Calendar) -> Date {
        let formatter: DateFormatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text) ?? Date(timeIntervalSince1970: 0)
    }

    /// The rows as "Title=yyyy-MM-dd HH:mm".
    ///
    /// - Parameters:
    ///   - choices: The rows.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The rows as text.
    private func text(_ choices: [LaterChoice], _ calendar: Calendar) -> [String] {
        let formatter: DateFormatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return choices.map { "\($0.title)=\(formatter.string(from: $0.date))" }
    }

    // MARK: Snooze

    /// A Tuesday morning has all four rows (1 December 2026 is a Tuesday).
    func testSnoozeOnAWeekdayMorning() {
        let calendar: Calendar = calendar()
        XCTAssertEqual(
            text(LaterTimes.snoozeChoices(now: at("2026-12-01 09:30", calendar), calendar: calendar), calendar),
            [
                "Later Today=2026-12-01 18:00", "Tomorrow=2026-12-02 08:00", "This Weekend=2026-12-05 08:00",
                "Next Week=2026-12-07 08:00",
            ])
    }

    /// At 15:00 "Later Today" is still 18:00; after it, three hours from now to the minute; gone once that is tomorrow.
    func testLaterTodayAroundTheAfternoon() {
        let calendar: Calendar = calendar()
        func later(_ time: String) -> String? {
            text(LaterTimes.snoozeChoices(now: at("2026-12-01 \(time)", calendar), calendar: calendar), calendar)
                .first { $0.hasPrefix("Later Today") }
        }
        XCTAssertEqual(later("15:00"), "Later Today=2026-12-01 18:00")
        XCTAssertEqual(later("15:01"), "Later Today=2026-12-01 18:01")
        XCTAssertEqual(later("20:59"), "Later Today=2026-12-01 23:59")
        XCTAssertNil(later("21:00"), "three hours on is tomorrow")
        XCTAssertNil(later("23:30"))
        let seconds: Date = at("2026-12-01 16:10", calendar).addingTimeInterval(42)
        XCTAssertEqual(
            LaterTimes.snoozeChoices(now: seconds, calendar: calendar).first?.date, at("2026-12-01 19:10", calendar),
            "seconds are dropped")
    }

    /// "This Weekend" is hidden on Saturday and Sunday; "Next Week" is always the coming Monday.
    func testWeekendAndWeekBoundaries() {
        let calendar: Calendar = calendar()
        func titles(_ day: String) -> [String] {
            text(LaterTimes.snoozeChoices(now: at("\(day) 09:00", calendar), calendar: calendar), calendar)
        }
        XCTAssertEqual(
            titles("2026-12-04"),
            [
                "Later Today=2026-12-04 18:00", "Tomorrow=2026-12-05 08:00", "This Weekend=2026-12-05 08:00",
                "Next Week=2026-12-07 08:00",
            ], "Friday")
        XCTAssertEqual(
            titles("2026-12-05"), ["Later Today=2026-12-05 18:00", "Tomorrow=2026-12-06 08:00", "Next Week=2026-12-07 08:00"],
            "Saturday")
        XCTAssertEqual(
            titles("2026-12-06"), ["Later Today=2026-12-06 18:00", "Tomorrow=2026-12-07 08:00", "Next Week=2026-12-07 08:00"],
            "Sunday")
        XCTAssertEqual(titles("2026-12-07").last, "Next Week=2026-12-14 08:00", "on a Monday it is a week ahead")
        XCTAssertEqual(titles("2026-12-31")[1], "Tomorrow=2027-01-01 08:00", "over the year's end")
    }

    /// Over a clock change the presets keep their local hour.
    func testPresetsKeepTheirHourOverAClockChange() {
        // Clocks go forward in London on Sunday 29 March 2026 and back on Sunday 25 October 2026.
        let calendar: Calendar = calendar()
        let spring: [LaterChoice] = LaterTimes.snoozeChoices(now: at("2026-03-28 22:00", calendar), calendar: calendar)
        XCTAssertEqual(text(spring, calendar), ["Tomorrow=2026-03-29 08:00", "Next Week=2026-03-30 08:00"])
        XCTAssertEqual(
            spring[0].date.timeIntervalSince(at("2026-03-28 22:00", calendar)), 9 * 3600, "an hour of the night is skipped")
        let autumn: [LaterChoice] = LaterTimes.snoozeChoices(now: at("2026-10-24 22:00", calendar), calendar: calendar)
        XCTAssertEqual(autumn[0].date.timeIntervalSince(at("2026-10-24 22:00", calendar)), 11 * 3600)
        XCTAssertEqual(text(autumn, calendar)[0], "Tomorrow=2026-10-25 08:00")
    }

    /// The same instant gives other rows in another time zone.
    func testTheCalendarsTimeZoneDecidesTheDay() {
        let london: Calendar = calendar()
        let singapore: Calendar = calendar("Asia/Singapore")
        let now: Date = at("2026-12-01 20:00", london)  // 04:00 on Wednesday in Singapore
        XCTAssertEqual(text(LaterTimes.snoozeChoices(now: now, calendar: singapore), singapore)[0], "Later Today=2026-12-02 18:00")
        XCTAssertEqual(text(LaterTimes.snoozeChoices(now: now, calendar: london), london)[0], "Later Today=2026-12-01 23:00")
    }

    // MARK: Send later

    /// Tomorrow morning and afternoon, and Monday morning unless tomorrow is that Monday.
    func testSendLaterChoices() {
        let calendar: Calendar = calendar()
        XCTAssertEqual(
            text(LaterTimes.sendLaterChoices(now: at("2026-12-01 09:30", calendar), calendar: calendar), calendar),
            ["Tomorrow Morning=2026-12-02 08:00", "Tomorrow Afternoon=2026-12-02 13:00", "Monday Morning=2026-12-07 08:00"])
        XCTAssertEqual(
            text(LaterTimes.sendLaterChoices(now: at("2026-12-06 23:59", calendar), calendar: calendar), calendar),
            ["Tomorrow Morning=2026-12-07 08:00", "Tomorrow Afternoon=2026-12-07 13:00"], "Sunday: tomorrow is Monday")
        XCTAssertEqual(
            text(LaterTimes.sendLaterChoices(now: at("2026-12-07 00:00", calendar), calendar: calendar), calendar).last,
            "Monday Morning=2026-12-14 08:00")
        XCTAssertEqual(LaterTimes.defaultPick(now: at("2026-12-01 09:30", calendar), calendar: calendar), at("2026-12-02 08:00", calendar))
    }

    // MARK: Wording

    /// The time alone today, with the weekday within a week, with the date after that.
    func testLabels() {
        let calendar: Calendar = calendar()
        let locale: Locale = Locale(identifier: "en_GB")
        let now: Date = at("2026-12-01 09:30", calendar)
        func label(_ time: String) -> String {
            LaterTimes.label(at(time, calendar), now: now, calendar: calendar, locale: locale)
        }
        XCTAssertEqual(label("2026-12-01 18:00"), "18:00")
        XCTAssertEqual(label("2026-12-02 08:00"), "Wed 08:00")
        XCTAssertEqual(label("2026-12-08 08:00"), "Tue 08:00", "a week ahead still by weekday")
        XCTAssertEqual(label("2026-12-09 08:00"), "Wed 9 Dec, 08:00")
        XCTAssertEqual(label("2026-11-30 08:00"), "Mon 30 Nov, 08:00", "a past day by date")
        XCTAssertEqual(LaterTimes.full(at("2026-12-02 08:00", calendar), calendar: calendar, locale: locale), "Wed 2 Dec, 08:00")
        let american: Locale = Locale(identifier: "en_US")
        XCTAssertEqual(
            LaterTimes.label(at("2026-12-02 08:00", calendar), now: now, calendar: calendar, locale: american), "Wed 8:00\u{202F}AM",
            "the Mac's clock format")
    }

    /// Only a time in the future can be picked.
    @MainActor
    func testOnlyTheFutureCanBePicked() {
        let now: Date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(DateTimePopover.canChoose(now.addingTimeInterval(60), now: now))
        XCTAssertFalse(DateTimePopover.canChoose(now, now: now))
        XCTAssertFalse(DateTimePopover.canChoose(now.addingTimeInterval(-60), now: now))
    }

    // MARK: Timer

    /// The timer waits until its time, fires once, and a new arming replaces the old.
    @MainActor
    func testTheDueTimerFiresAtItsTime() async {
        let now: Date = Date(timeIntervalSince1970: 1_800_000_000)
        let waits: WaitLog = WaitLog()
        let timer: DueTimer = DueTimer(now: { now }, sleep: { duration in await waits.add(duration) })
        var fired: Int = 0
        timer.arm(at: now.addingTimeInterval(90)) { fired += 1 }
        XCTAssertEqual(timer.armedFor, now.addingTimeInterval(90))
        for _ in 0..<20 where fired == 0 { await Task.yield() }
        XCTAssertEqual(fired, 1)
        XCTAssertNil(timer.armedFor)
        timer.arm(at: now.addingTimeInterval(-5)) { fired += 1 }
        for _ in 0..<20 where fired == 1 { await Task.yield() }
        XCTAssertEqual(fired, 2, "a time already past fires at once")
        let asked: [Duration] = await waits.durations
        XCTAssertEqual(asked, [.seconds(90), .zero])
        timer.arm(at: nil) { fired += 1 }
        XCTAssertNil(timer.armedFor)
    }

    /// The waits a timer asked for.
    actor WaitLog {
        /// The waits, in order.
        var durations: [Duration] = []

        /// Record a wait.
        ///
        /// - Parameter duration: The wait.
        func add(_ duration: Duration) {
            durations.append(duration)
        }
    }
}
