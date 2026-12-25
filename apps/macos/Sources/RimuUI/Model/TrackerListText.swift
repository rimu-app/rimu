import Foundation
import RimuCore

/// The caption of the tracker list's row in Settings › Remote content
/// (Figma 121:9449, 201:24170 and "Settings · Remote content, built-in list").
public struct TrackerListCaption: Equatable, Sendable {
    /// The caption's text.
    public let text: String
    /// Whether it reports a failed update (status/danger instead of text/tertiary).
    public let isFailure: Bool
}

/// The wording of the tracker list's state in Settings.
public enum TrackerListText {
    /// The caption: "Updated <date>", or after a failed check (while
    /// automatic updates are on) "Couldn't update · last updated <date>"
    /// until the next success. With updates off it stays "Updated <date>".
    /// The date reads like the Accounts pane's sync status: "just now",
    /// "5 min ago", "3 h ago", "yesterday", else "Nov 30".
    ///
    /// - Parameters:
    ///   - info: The core's tracker list facts.
    ///   - updatesAutomatically: Whether automatic updates are on.
    ///   - now: The current time.
    ///   - calendar: The calendar days are counted in.
    ///   - locale: The locale dates are written in.
    /// - Returns: The caption.
    public static func caption(
        _ info: TrackerListInfo, updatesAutomatically: Bool, now: Date = Date(), calendar: Calendar = .current,
        locale: Locale = .current
    ) -> TrackerListCaption {
        let updated: String = when(
            Date(timeIntervalSince1970: TimeInterval(info.updatedAt)), now: now, calendar: calendar, locale: locale)
        if updatesAutomatically && info.lastFailure != nil {
            return TrackerListCaption(text: "Couldn't update · last updated \(updated)", isFailure: true)
        }
        return TrackerListCaption(text: "Updated \(updated)", isFailure: false)
    }

    /// The caption while the list has no address to be updated from: "Built
    /// in · <date>" for the app's own list, with the list's own date (kept as
    /// midnight UTC, so it is written in UTC); "Updated <date>" for a list
    /// downloaded earlier.
    ///
    /// - Parameters:
    ///   - info: The core's tracker list facts.
    ///   - now: The current time.
    ///   - calendar: The calendar days are counted in.
    ///   - locale: The locale dates are written in.
    /// - Returns: The caption's text.
    public static func fixedCaption(
        _ info: TrackerListInfo, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        switch info.source {
        case .bundled:
            let style: Date.FormatStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt)
                .month(.abbreviated).day()
            return "Built in · \(Date(timeIntervalSince1970: TimeInterval(info.updatedAt)).formatted(style))"
        case .downloaded:
            return caption(info, updatesAutomatically: false, now: now, calendar: calendar, locale: locale).text
        }
    }

    /// When the list was updated, in the Accounts pane's sync wording
    /// (`AccountText.status`) without its "Synced".
    ///
    /// - Parameters:
    ///   - date: The update time.
    ///   - now: The current time.
    ///   - calendar: The calendar days are counted in.
    ///   - locale: The locale dates are written in.
    /// - Returns: "just now", "5 min ago", "3 h ago", "yesterday" or "Nov 30".
    static func when(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let status: AccountStatus = AccountText.status(
            AccountSyncFacts(lastSynced: date), now: now, calendar: calendar, locale: locale)
        switch status {
        case .syncedJustNow:
            return "just now"
        case .syncedMinutes(let minutes):
            return "\(minutes) min ago"
        case .syncedHours(let hours):
            return "\(hours) h ago"
        case .syncedYesterday:
            return "yesterday"
        case .syncedOn(let day):
            return day
        case .syncing, .notSyncedYet, .offline, .signInExpired, .syncFailed:
            // Facts holding only a date never give these; write the date.
            let style: Date.FormatStyle = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated).day()
            return date.formatted(style)
        }
    }
}
