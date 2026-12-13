import Foundation

/// One time a menu offers: its title and the instant it stands for.
public struct LaterChoice: Equatable, Sendable {
    /// The row's title ("Tomorrow").
    public let title: String
    /// The instant it stands for.
    public let date: Date

    /// Create a choice.
    ///
    /// - Parameters:
    ///   - title: The row's title.
    ///   - date: The instant it stands for.
    public init(title: String, date: Date) {
        self.title = title
        self.date = date
    }
}

/// The preset times of the Snooze and Send Later menus (Figma "32 · Snooze
/// and send later") and how a chosen time is written, as pure functions of
/// the current time and the calendar (its time zone decides what "08:00"
/// is; a time that a clock change skips moves to the next one that exists).
public enum LaterTimes {
    /// The morning hour of the presets.
    static let morningHour: Int = 8
    /// The afternoon hour of "Tomorrow Afternoon".
    static let afternoonHour: Int = 13
    /// The hour of "Later Today".
    static let eveningHour: Int = 18

    /// The Snooze menu's presets, in order.
    ///
    /// - "Later Today": 18:00 today, or three hours from now (to the
    ///   minute) once it is past 15:00; left out when that is tomorrow.
    /// - "Tomorrow": 08:00 tomorrow.
    /// - "This Weekend": the coming Saturday 08:00; left out on Saturday
    ///   and Sunday.
    /// - "Next Week": the coming Monday 08:00 (a week ahead on a Monday).
    ///
    /// - Parameters:
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The rows to show.
    public static func snoozeChoices(now: Date, calendar: Calendar = .current) -> [LaterChoice] {
        var choices: [LaterChoice] = []
        if let later = laterToday(now: now, calendar: calendar) {
            choices.append(LaterChoice(title: "Later Today", date: later))
        }
        choices.append(LaterChoice(title: "Tomorrow", date: tomorrow(at: morningHour, now: now, calendar: calendar)))
        let weekday: Int = calendar.component(.weekday, from: now)
        if weekday != 7 && weekday != 1 {
            choices.append(
                LaterChoice(title: "This Weekend", date: coming(weekday: 7, at: morningHour, now: now, calendar: calendar)))
        }
        choices.append(LaterChoice(title: "Next Week", date: coming(weekday: 2, at: morningHour, now: now, calendar: calendar)))
        return choices
    }

    /// The Send Later menu's presets, in order: "Tomorrow Morning" (08:00),
    /// "Tomorrow Afternoon" (13:00) and "Monday Morning" (the coming Monday
    /// 08:00), the last left out when tomorrow is that Monday.
    ///
    /// - Parameters:
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The rows to show.
    public static func sendLaterChoices(now: Date, calendar: Calendar = .current) -> [LaterChoice] {
        let morning: Date = tomorrow(at: morningHour, now: now, calendar: calendar)
        var choices: [LaterChoice] = [
            LaterChoice(title: "Tomorrow Morning", date: morning),
            LaterChoice(title: "Tomorrow Afternoon", date: tomorrow(at: afternoonHour, now: now, calendar: calendar)),
        ]
        let monday: Date = coming(weekday: 2, at: morningHour, now: now, calendar: calendar)
        if monday != morning {
            choices.append(LaterChoice(title: "Monday Morning", date: monday))
        }
        return choices
    }

    /// What "Pick Date and Time…" starts with: tomorrow 08:00.
    ///
    /// - Parameters:
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The instant.
    public static func defaultPick(now: Date, calendar: Calendar = .current) -> Date {
        tomorrow(at: morningHour, now: now, calendar: calendar)
    }

    /// "Later Today": 18:00 today, or three hours from now once it is past
    /// 15:00; `nil` when that is no longer today.
    ///
    /// - Parameters:
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The instant, if it is still today.
    static func laterToday(now: Date, calendar: Calendar) -> Date? {
        let start: Date = calendar.startOfDay(for: now)
        let evening: Date = time(hour: eveningHour, onDayStarting: start, calendar: calendar)
        let cutoff: Date = time(hour: eveningHour - 3, onDayStarting: start, calendar: calendar)
        guard now > cutoff else {
            return evening
        }
        let minute: Date = calendar.dateInterval(of: .minute, for: now)?.start ?? now
        let later: Date = minute.addingTimeInterval(3 * 3600)
        return calendar.isDate(later, inSameDayAs: now) ? later : nil
    }

    /// An hour of the day after `now`.
    ///
    /// - Parameters:
    ///   - hour: The hour (0 to 23).
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The instant.
    static func tomorrow(at hour: Int, now: Date, calendar: Calendar) -> Date {
        let start: Date = calendar.startOfDay(for: now)
        let next: Date = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return time(hour: hour, onDayStarting: calendar.startOfDay(for: next), calendar: calendar)
    }

    /// An hour of the first day after today that is a given weekday.
    ///
    /// - Parameters:
    ///   - weekday: The weekday (1 Sunday to 7 Saturday).
    ///   - hour: The hour (0 to 23).
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The instant.
    static func coming(weekday: Int, at hour: Int, now: Date, calendar: Calendar) -> Date {
        let today: Int = calendar.component(.weekday, from: now)
        let ahead: Int = (weekday - today + 7) % 7
        let start: Date = calendar.startOfDay(for: now)
        let day: Date =
            calendar.date(byAdding: .day, value: ahead == 0 ? 7 : ahead, to: start)
            ?? start.addingTimeInterval(Double(ahead == 0 ? 7 : ahead) * 86_400)
        return time(hour: hour, onDayStarting: calendar.startOfDay(for: day), calendar: calendar)
    }

    /// An hour of a day; an hour the day does not have (a clock change)
    /// becomes the next time that exists.
    ///
    /// - Parameters:
    ///   - hour: The hour (0 to 23).
    ///   - start: The day's start.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The instant.
    static func time(hour: Int, onDayStarting start: Date, calendar: Calendar) -> Date {
        calendar.date(
            bySettingHour: hour, minute: 0, second: 0, of: start, matchingPolicy: .nextTime, repeatedTimePolicy: .first,
            direction: .forward) ?? start.addingTimeInterval(Double(hour) * 3600)
    }

    /// A chosen time as the menus, bars and rows write it, in the Mac's
    /// formats: the time alone today ("18:00"), with the weekday within
    /// the next week ("Wed 08:00"), and with the date after that ("Wed 2
    /// Dec, 08:00").
    ///
    /// - Parameters:
    ///   - date: The time.
    ///   - now: The current time.
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale for names and the clock.
    /// - Returns: The text.
    public static func label(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let clock: String = date.formatted(style(.dateTime.hour().minute(), calendar: calendar, locale: locale))
        if calendar.isDate(date, inSameDayAs: now) {
            return clock
        }
        let days: Int = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if days > 0 && days <= 7 {
            let weekday: String = date.formatted(style(.dateTime.weekday(.abbreviated), calendar: calendar, locale: locale))
            return "\(weekday) \(clock)"
        }
        return full(date, calendar: calendar, locale: locale)
    }

    /// A time with its date, whatever the day: "Wed 2 Dec, 08:00".
    ///
    /// - Parameters:
    ///   - date: The time.
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale for names and the clock.
    /// - Returns: The text.
    public static func full(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let clock: String = date.formatted(style(.dateTime.hour().minute(), calendar: calendar, locale: locale))
        let day: String = date.formatted(
            style(.dateTime.weekday(.abbreviated).day().month(.abbreviated), calendar: calendar, locale: locale))
        return "\(day.replacingOccurrences(of: ",", with: "")), \(clock)"
    }

    /// A format style in a calendar, time zone and locale.
    ///
    /// - Parameters:
    ///   - style: The fields.
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale.
    /// - Returns: The style.
    private static func style(_ style: Date.FormatStyle, calendar: Calendar, locale: Locale) -> Date.FormatStyle {
        var style: Date.FormatStyle = style
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        style.locale = locale
        return style
    }
}
