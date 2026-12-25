import Foundation

/// The wording of the invitation card (Figma "33 · Calendar invites"), as
/// pure functions: the date line, the guests line, the first line of an
/// updated or cancelled event, the answered text, the buttons and the bar.
public enum InviteText {
    /// What VoiceOver calls the card.
    public static let cardLabel: String = "Invitation"
    /// The link that opens the event in the Mac's calendar app.
    public static let addToCalendar: String = "Add to Calendar"
    /// The link that opens the menu of answers on an answered card.
    public static let change: String = "Change"
    /// The file name used when the event has no title.
    public static let defaultFileName: String = "Invitation"
    /// The start of the notice when a reply could not be queued ("Reply failed: …").
    public static let replyFailure: String = "Reply"
    /// The start of the notice when the event could not be handed to the calendar app.
    public static let addFailure: String = "Add to Calendar"

    // MARK: Answers

    /// A button's or menu row's title.
    ///
    /// - Parameter answer: The answer.
    /// - Returns: "Accept", "Maybe" or "Decline".
    public static func button(_ answer: InviteAnswer) -> String {
        switch answer {
        case .accepted: return "Accept"
        case .maybe: return "Maybe"
        case .declined: return "Decline"
        }
    }

    /// What an answered card says before "Change".
    ///
    /// - Parameter answer: The answer.
    /// - Returns: "You accepted", "You answered maybe" or "You declined".
    public static func answered(_ answer: InviteAnswer) -> String {
        switch answer {
        case .accepted: return "You accepted"
        case .maybe: return "You answered maybe"
        case .declined: return "You declined"
        }
    }

    /// The bar after an answer was queued; nothing has been sent yet (Figma 680:98422).
    ///
    /// - Parameters:
    ///   - answer: The answer.
    ///   - organizer: The organizer the reply goes to.
    /// - Returns: "Accepted, reply to Anna Petrova queued" and so on.
    public static func toast(_ answer: InviteAnswer, organizer: String) -> String {
        switch answer {
        case .accepted: return "Accepted, reply to \(organizer) queued"
        case .maybe: return "Answered maybe, reply to \(organizer) queued"
        case .declined: return "Declined, reply to \(organizer) queued"
        }
    }

    /// The first line of an updated or cancelled event; the other states have none.
    ///
    /// - Parameters:
    ///   - state: The card's state.
    ///   - organizer: The organizer's name, if known.
    /// - Returns: "Updated. You accepted the earlier time.", "Cancelled by Anna Petrova", or `nil`.
    public static func firstLine(_ state: InviteState, organizer: String?) -> String? {
        switch state {
        case .updated(let answer):
            return updated(answer)
        case .cancelled:
            guard let organizer, !organizer.isEmpty else {
                return "Cancelled"
            }
            return "Cancelled by \(organizer)"
        case .readOnly, .unanswered, .answered:
            return nil
        }
    }

    /// The first line of an event that changed after it was answered.
    ///
    /// - Parameter answer: The earlier answer.
    /// - Returns: The line.
    private static func updated(_ answer: InviteAnswer) -> String {
        switch answer {
        case .accepted: return "Updated. You accepted the earlier time."
        case .maybe: return "Updated. You answered maybe to the earlier time."
        case .declined: return "Updated. You declined the earlier time."
        }
    }

    // MARK: Guests

    /// The most people named before "and N more".
    static let namedGuests: Int = 3

    /// The guests line: the organizer first as "<name> (organizer)", then
    /// the other guests, joined with ", ", then " and you" for a guest (as
    /// drawn: "Anna Petrova (organizer), Tomás Ruiz, Mira Chen" for one who
    /// is not). With more than three named people, the first three and "
    /// and N more", N counting everyone not named, the user included.
    ///
    /// - Parameters:
    ///   - organizer: The organizer's name, if known.
    ///   - guests: The other guests, without the organizer and the user.
    ///   - youAreGuest: Whether the user is a guest.
    /// - Returns: The line, or `nil` with no organizer and no other guests.
    public static func guests(organizer: String?, guests: [String], youAreGuest: Bool) -> String? {
        var named: [String] = []
        if let organizer, !organizer.isEmpty {
            named.append("\(organizer) (organizer)")
        }
        named.append(contentsOf: guests)
        guard !named.isEmpty else {
            return nil
        }
        if named.count > namedGuests {
            let more: Int = named.count - namedGuests + (youAreGuest ? 1 : 0)
            return "\(named.prefix(namedGuests).joined(separator: ", ")) and \(more) more"
        }
        let line: String = named.joined(separator: ", ")
        return youAreGuest ? "\(line) and you" : line
    }

    // MARK: Dates

    /// One end of the event, ready to be written.
    private struct Shown {
        /// The instant whose date and time are written.
        let date: Date
        /// The zone it is written in: the Mac's for a moment, UTC for a time written without one.
        let zone: TimeZone
        /// The day it falls on there.
        let day: DateComponents
    }

    /// The date line: "Wed 2 Dec 2026, 14:00 – 15:00"; across days "Wed 2
    /// Dec 2026, 22:00 – Thu 3 Dec 2026, 01:00"; without an end "Wed 2 Dec
    /// 2026, 14:00"; all day "Thu 10 Dec 2026, all day" or "Thu 10 Dec – Fri
    /// 11 Dec 2026, all day" (the year on both when they differ). Moments
    /// are shown in `timeZone`; floating times and days as written. The
    /// day and the clock follow the locale, as `LaterTimes` writes them.
    ///
    /// - Parameters:
    ///   - start: When it starts.
    ///   - end: When it ends (an all-day event's last day), if known.
    ///   - calendar: The calendar.
    ///   - locale: The locale for names and the clock (the Mac's 12/24-hour choice).
    ///   - timeZone: The Mac's time zone.
    /// - Returns: The line.
    public static func when(
        start: InviteTime, end: InviteTime?, calendar: Calendar = .current, locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let first: Shown = shown(start, calendar: calendar, timeZone: timeZone)
        switch start {
        case .allDay:
            let last: Shown? = allDayEnd(end).map { shown($0, calendar: calendar, timeZone: timeZone) }
            guard let last, last.day != first.day else {
                return "\(day(first, year: true, calendar: calendar, locale: locale)), all day"
            }
            let sameYear: Bool = last.day.year == first.day.year
            return "\(day(first, year: !sameYear, calendar: calendar, locale: locale)) – "
                + "\(day(last, year: true, calendar: calendar, locale: locale)), all day"
        case .instant, .floating:
            let opening: String =
                "\(day(first, year: true, calendar: calendar, locale: locale)), \(clock(first, calendar: calendar, locale: locale))"
            guard let end = timedEnd(end) else {
                return opening
            }
            let last: Shown = shown(end, calendar: calendar, timeZone: timeZone)
            if last.day == first.day {
                return "\(opening) – \(clock(last, calendar: calendar, locale: locale))"
            }
            return "\(opening) – \(day(last, year: true, calendar: calendar, locale: locale)), \(clock(last, calendar: calendar, locale: locale))"
        }
    }

    /// An all-day event's end; a timed end (not something the core sends) counts as none.
    ///
    /// - Parameter end: The end.
    /// - Returns: The last day, if any.
    private static func allDayEnd(_ end: InviteTime?) -> InviteTime? {
        switch end {
        case .allDay?:
            return end
        case .instant?, .floating?, nil:
            return nil
        }
    }

    /// A timed event's end; an all-day end (not something the core sends) counts as none.
    ///
    /// - Parameter end: The end.
    /// - Returns: The end moment, if any.
    private static func timedEnd(_ end: InviteTime?) -> InviteTime? {
        switch end {
        case .instant?, .floating?:
            return end
        case .allDay?, nil:
            return nil
        }
    }

    /// Where an end of the event falls, and the zone it is written in.
    ///
    /// - Parameters:
    ///   - time: The time.
    ///   - calendar: The calendar.
    ///   - timeZone: The Mac's time zone, for moments.
    /// - Returns: The instant, its zone and its day.
    private static func shown(_ time: InviteTime, calendar: Calendar, timeZone: TimeZone) -> Shown {
        var local: Calendar = calendar
        switch time {
        case .instant(let date, _):
            local.timeZone = timeZone
            return Shown(date: date, zone: timeZone, day: local.dateComponents([.year, .month, .day], from: date))
        case .floating(let year, let month, let day, let hour, let minute):
            // Written as given: built and written in UTC, so no clock change moves it.
            local.timeZone = .gmt
            let parts: DateComponents = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
            let date: Date = local.date(from: parts) ?? Date(timeIntervalSince1970: 0)
            return Shown(date: date, zone: .gmt, day: local.dateComponents([.year, .month, .day], from: date))
        case .allDay(let year, let month, let day):
            local.timeZone = .gmt
            let date: Date = local.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? Date(timeIntervalSince1970: 0)
            return Shown(date: date, zone: .gmt, day: local.dateComponents([.year, .month, .day], from: date))
        }
    }

    /// A day as the card writes it: "Wed 2 Dec 2026", or "Thu 10 Dec" without the year.
    ///
    /// - Parameters:
    ///   - shown: The end of the event.
    ///   - year: Whether the year is written.
    ///   - calendar: The calendar.
    ///   - locale: The locale.
    /// - Returns: The day, without commas (as `LaterTimes.full` writes it).
    private static func day(_ shown: Shown, year: Bool, calendar: Calendar, locale: Locale) -> String {
        let fields: Date.FormatStyle = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated)
        let text: String = shown.date.formatted(
            style(year ? fields.year() : fields, calendar: calendar, zone: shown.zone, locale: locale))
        return text.replacingOccurrences(of: ",", with: "")
    }

    /// A time of day in the locale's clock: "14:00", or "2:00 PM".
    ///
    /// - Parameters:
    ///   - shown: The end of the event.
    ///   - calendar: The calendar.
    ///   - locale: The locale.
    /// - Returns: The time.
    private static func clock(_ shown: Shown, calendar: Calendar, locale: Locale) -> String {
        shown.date.formatted(style(.dateTime.hour().minute(), calendar: calendar, zone: shown.zone, locale: locale))
    }

    /// A format style in a calendar, zone and locale.
    ///
    /// - Parameters:
    ///   - style: The fields.
    ///   - calendar: The calendar.
    ///   - zone: The time zone.
    ///   - locale: The locale.
    /// - Returns: The style.
    private static func style(_ style: Date.FormatStyle, calendar: Calendar, zone: TimeZone, locale: Locale) -> Date.FormatStyle {
        var style: Date.FormatStyle = style
        var calendar: Calendar = calendar
        calendar.timeZone = zone
        style.calendar = calendar
        style.timeZone = zone
        style.locale = locale
        return style
    }

    // MARK: Files

    /// The name of the file handed to the calendar app: the title, or
    /// "Invitation", with the characters a file name cannot hold replaced,
    /// at most 100 characters, and ".ics".
    ///
    /// - Parameter title: The event's title.
    /// - Returns: "Q1 roadmap review.ics".
    public static func fileName(title: String) -> String {
        let unsafe: CharacterSet = CharacterSet(charactersIn: "/\\:")
            .union(.controlCharacters).union(.newlines).union(.illegalCharacters)
        let cleaned: String = String(
            String.UnicodeScalarView(title.unicodeScalars.map { unsafe.contains($0) ? "-" : $0 }))
        var name: String = cleaned.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        if name.count > 100 {
            name = String(name.prefix(100)).trimmingCharacters(in: .whitespaces)
        }
        return "\(name.isEmpty ? defaultFileName : name).ics"
    }
}
