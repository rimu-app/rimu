//! Dates, times, durations and zones of an event.
//!
//! A `DTSTART` or `DTEND` is read into a [`Moment`]: a date, or a local
//! date-time with the [`Zone`] it is in. The zone of a `TZID` is found in
//! this order: an IANA name (via `chrono-tz`); a Windows zone name as
//! Outlook writes it (see `windows_zones.rs`); an IANA name behind a path
//! prefix such as `/freeassociation.sourceforge.net/Tzfile/Europe/Berlin`;
//! the calendar's own `VTIMEZONE` with that `TZID`; and when none of these
//! works, the time is floating.
//!
//! A local time that falls in a gap (the hour skipped when clocks go
//! forward) is read with the offset in effect before the gap, as RFC 5545
//! (3.3.5) asks, so 02:30 on a spring-forward night in Berlin is 01:30 UTC.
//! A local time that happens twice (when clocks go back) is the earlier of
//! the two instants.

use chrono::{DateTime, MappedLocalTime, NaiveDate, NaiveDateTime, NaiveTime, Offset, TimeDelta, TimeZone};
use chrono_tz::Tz;

use crate::lines::{Component, Property};
use crate::model::EventTime;
use crate::vtimezone::VTimezone;
use crate::windows_zones::windows_zone_to_iana;

/// One day in seconds.
const DAY_SECONDS: i64 = 86_400;

/// A DATE or DATE-TIME value as written.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum DateValue {
    /// `YYYYMMDD`.
    Date(NaiveDate),
    /// `YYYYMMDDTHHMMSS`, local or floating.
    Local(NaiveDateTime),
    /// `YYYYMMDDTHHMMSSZ`, UTC.
    Utc(NaiveDateTime),
}

/// Read a DATE or DATE-TIME value.
///
/// `value` is e.g. `20261215`, `20261215T090000` or `20261215T090000Z`
/// (seconds may be left out; a leap second 60 is read as 59). The shape of
/// the value decides, whatever `VALUE=` says. Returns `None` for anything
/// else, including impossible dates and times.
pub(crate) fn parse_date_value(value: &str) -> Option<DateValue> {
    let value = value.trim();
    let (body, utc) = match value.strip_suffix(['Z', 'z']) {
        Some(body) => (body, true),
        None => (value, false),
    };
    if !body.is_ascii() {
        return None;
    }
    let date = parse_date(body.get(..8)?)?;
    let Some(time) = body.get(8..).filter(|rest| !rest.is_empty()) else {
        return (!utc).then_some(DateValue::Date(date));
    };
    let time = time.strip_prefix(['T', 't'])?;
    if !(time.len() == 4 || time.len() == 6) || !time.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let hour: u32 = time[..2].parse().ok()?;
    let minute: u32 = time[2..4].parse().ok()?;
    let second: u32 = time.get(4..6).map_or(Some(0), |s| s.parse().ok())?;
    let time = NaiveTime::from_hms_opt(hour, minute, second.min(59))?;
    let naive = date.and_time(time);
    Some(if utc { DateValue::Utc(naive) } else { DateValue::Local(naive) })
}

/// Read eight digits `YYYYMMDD` as a date. Returns `None` when they are not
/// digits or not a real date.
fn parse_date(text: &str) -> Option<NaiveDate> {
    if text.len() != 8 || !text.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    NaiveDate::from_ymd_opt(text[..4].parse().ok()?, text[4..6].parse().ok()?, text[6..].parse().ok()?)
}

/// The zone of a local date-time.
#[derive(Debug, Clone)]
pub(crate) enum Zone {
    /// UTC (`Z`).
    Utc,
    /// A zone of the IANA database.
    Iana(Tz),
    /// A zone known only from the calendar's `VTIMEZONE`.
    Custom(VTimezone),
    /// No zone: the same wall-clock time everywhere.
    Floating,
}

impl Zone {
    /// Convert a local time in this zone to seconds since the epoch.
    ///
    /// Gaps use the offset before the gap; repeated times give the earlier
    /// instant. Returns `None` for [`Zone::Floating`], which has no instant.
    pub(crate) fn local_to_utc(&self, local: NaiveDateTime) -> Option<i64> {
        match self {
            Zone::Utc => Some(local.and_utc().timestamp()),
            Zone::Iana(tz) => Some(iana_local_to_utc(*tz, local)),
            Zone::Custom(vtimezone) => Some(vtimezone.local_to_utc(local)),
            Zone::Floating => None,
        }
    }

    /// Convert seconds since the epoch to the local time of this zone.
    ///
    /// Returns `None` for [`Zone::Floating`] or a time out of range.
    pub(crate) fn utc_to_local(&self, utc_seconds: i64) -> Option<NaiveDateTime> {
        let utc = DateTime::from_timestamp(utc_seconds, 0)?;
        match self {
            Zone::Utc => Some(utc.naive_utc()),
            Zone::Iana(tz) => Some(utc.with_timezone(tz).naive_local()),
            Zone::Custom(vtimezone) => {
                utc.naive_utc().checked_add_signed(TimeDelta::seconds(vtimezone.offset_at(utc_seconds).into()))
            }
            Zone::Floating => None,
        }
    }

    /// The IANA name shown with an instant in this zone, when there is one.
    fn iana_name(&self) -> Option<String> {
        match self {
            Zone::Iana(tz) => Some(tz.name().to_string()),
            Zone::Utc | Zone::Custom(_) | Zone::Floating => None,
        }
    }
}

/// Convert a local time in an IANA zone to seconds since the epoch, with
/// the gap and overlap rules of the module documentation.
fn iana_local_to_utc(tz: Tz, local: NaiveDateTime) -> i64 {
    match tz.from_local_datetime(&local) {
        MappedLocalTime::Single(at) => at.timestamp(),
        MappedLocalTime::Ambiguous(first, second) => first.timestamp().min(second.timestamp()),
        MappedLocalTime::None => {
            // In a gap: take the offset a day earlier, before the change.
            let before = local.and_utc().timestamp() - DAY_SECONDS;
            let offset = DateTime::from_timestamp(before, 0)
                .map_or(0, |at| tz.offset_from_utc_datetime(&at.naive_utc()).fix().local_minus_utc());
            local.and_utc().timestamp() - i64::from(offset)
        }
    }
}

/// Find the zone a `TZID` names.
///
/// `tzid` is the parameter value; `calendar` is the `VCALENDAR` whose
/// `VTIMEZONE`s are searched. Returns the zone, [`Zone::Floating`] when
/// nothing resolves it (see the module documentation for the order).
pub(crate) fn resolve_zone(tzid: &str, calendar: &Component) -> Zone {
    let tzid = tzid.trim();
    if let Some(tz) = iana(tzid) {
        return Zone::Iana(tz);
    }
    if let Some(tz) = windows_zone_to_iana(tzid).and_then(iana) {
        return Zone::Iana(tz);
    }
    if tzid.starts_with('/') {
        let mut rest = tzid;
        while let Some((_, tail)) = rest.split_once('/') {
            if let Some(tz) = iana(tail) {
                return Zone::Iana(tz);
            }
            rest = tail;
        }
    }
    let own = calendar
        .children_named("VTIMEZONE")
        .find(|zone| zone.property("TZID").is_some_and(|property| property.value.trim() == tzid));
    match own.and_then(VTimezone::from_component) {
        Some(vtimezone) => Zone::Custom(vtimezone),
        None => Zone::Floating,
    }
}

/// Look up an IANA zone name (exact spelling). Returns `None` when unknown.
fn iana(name: &str) -> Option<Tz> {
    if name.is_empty() {
        return None;
    }
    name.parse().ok()
}

/// A start or end as written: a date, or a local time with its zone.
#[derive(Debug, Clone)]
pub(crate) enum Moment {
    /// An all-day date.
    Date(NaiveDate),
    /// A local date-time in a zone (possibly floating).
    Timed {
        /// The date-time as written.
        local: NaiveDateTime,
        /// Its zone.
        zone: Zone,
    },
}

impl Moment {
    /// Read a `DTSTART`, `DTEND` or similar property.
    ///
    /// `property` is the line; its `TZID` is resolved against `calendar`.
    /// Returns `None` when the value is not a readable date or date-time.
    pub(crate) fn read(property: &Property, calendar: &Component) -> Option<Moment> {
        match parse_date_value(&property.value)? {
            DateValue::Date(date) => Some(Moment::Date(date)),
            DateValue::Utc(local) => Some(Moment::Timed { local, zone: Zone::Utc }),
            DateValue::Local(local) => {
                let zone = property.param("TZID").map_or(Zone::Floating, |tzid| resolve_zone(tzid, calendar));
                Some(Moment::Timed { local, zone })
            }
        }
    }

    /// The date as written (in the moment's own zone).
    pub(crate) fn local_date(&self) -> NaiveDate {
        match self {
            Moment::Date(date) => *date,
            Moment::Timed { local, .. } => local.date(),
        }
    }

    /// The zone of the moment; `None` for a date.
    pub(crate) fn zone(&self) -> Option<&Zone> {
        match self {
            Moment::Date(_) => None,
            Moment::Timed { zone, .. } => Some(zone),
        }
    }

    /// The moment as the public model shows it.
    pub(crate) fn to_event_time(&self) -> EventTime {
        match self {
            Moment::Date(date) => all_day(*date),
            Moment::Timed { local, zone } => match zone.local_to_utc(*local) {
                Some(utc_seconds) => EventTime::Instant { utc_seconds, tzid: zone.iana_name() },
                None => floating(*local),
            },
        }
    }

    /// The end of a timed event that lasts `duration` from this moment.
    ///
    /// Whole days are added to the local time (so a day stays a day over a
    /// clock change), then the hours, minutes and seconds as elapsed time.
    /// Returns `None` for a date, a negative duration or an overflow.
    pub(crate) fn timed_end_after(&self, duration: &Duration) -> Option<EventTime> {
        let Moment::Timed { local, zone } = self else {
            return None;
        };
        if duration.negative {
            return None;
        }
        let shifted = local.checked_add_signed(TimeDelta::try_days(duration.days)?)?;
        let seconds = TimeDelta::try_seconds(duration.seconds)?;
        match zone.local_to_utc(shifted) {
            Some(utc_seconds) => Some(EventTime::Instant {
                utc_seconds: utc_seconds.checked_add(duration.seconds)?,
                tzid: zone.iana_name(),
            }),
            None => Some(floating(shifted.checked_add_signed(seconds)?)),
        }
    }
}

/// An all-day [`EventTime`] for `date`.
pub(crate) fn all_day(date: NaiveDate) -> EventTime {
    use chrono::Datelike;
    EventTime::AllDay { year: date.year(), month: date.month(), day: date.day() }
}

/// A floating [`EventTime`] for `local` (seconds dropped).
fn floating(local: NaiveDateTime) -> EventTime {
    use chrono::{Datelike, Timelike};
    EventTime::Floating {
        year: local.year(),
        month: local.month(),
        day: local.day(),
        hour: local.hour(),
        minute: local.minute(),
    }
}

/// A `DURATION` value.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Duration {
    /// Written with a leading `-`.
    pub negative: bool,
    /// Whole days (weeks count as seven).
    pub days: i64,
    /// Hours, minutes and seconds, in seconds.
    pub seconds: i64,
}

/// Read a `DURATION` value such as `PT1H30M`, `P1D`, `P2W` or `-PT15M`.
///
/// Lenient: weeks may be combined with other parts. Each number is capped
/// at 100,000 so the sums cannot overflow. Returns `None` for anything
/// else, including a bare `P`.
pub(crate) fn parse_duration(value: &str) -> Option<Duration> {
    let value = value.trim();
    let (negative, rest) = match value.as_bytes().first()? {
        b'-' => (true, &value[1..]),
        b'+' => (false, &value[1..]),
        // Deliberate: no sign means positive.
        _ => (false, value),
    };
    let rest = rest.strip_prefix(['P', 'p'])?;
    let mut duration = Duration { negative, days: 0, seconds: 0 };
    let mut in_time = false;
    let mut number = String::new();
    let mut any = false;
    for c in rest.chars() {
        if c.is_ascii_digit() {
            number.push(c);
            continue;
        }
        if c.eq_ignore_ascii_case(&'T') {
            if in_time || !number.is_empty() {
                return None;
            }
            in_time = true;
            continue;
        }
        let amount: i64 = number.parse().ok().filter(|n| *n <= 100_000)?;
        number.clear();
        any = true;
        match (in_time, c.to_ascii_uppercase()) {
            (false, 'W') => duration.days += amount * 7,
            (false, 'D') => duration.days += amount,
            (true, 'H') => duration.seconds += amount * 3600,
            (true, 'M') => duration.seconds += amount * 60,
            (true, 'S') => duration.seconds += amount,
            // Deliberate: any other designator, or one on the wrong side
            // of `T`, makes the value unreadable.
            _ => return None,
        }
    }
    (any && number.is_empty()).then_some(duration)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_values() {
        let date = NaiveDate::from_ymd_opt(2026, 12, 15).expect("date");
        assert_eq!(parse_date_value("20261215"), Some(DateValue::Date(date)));
        assert_eq!(
            parse_date_value("20261215T0930"),
            Some(DateValue::Local(date.and_hms_opt(9, 30, 0).expect("time")))
        );
        assert_eq!(
            parse_date_value("20261215T235960Z"),
            Some(DateValue::Utc(date.and_hms_opt(23, 59, 59).expect("time")))
        );
        assert_eq!(parse_date_value("20261215Z"), None);
        assert_eq!(parse_date_value("2026121"), None);
        assert_eq!(parse_date_value("20261215T09300"), None);
        assert_eq!(parse_date_value("20261215X093000"), None);
        assert_eq!(parse_date_value("２０２６1215"), None);
    }

    #[test]
    fn reads_durations() {
        assert_eq!(parse_duration("PT1H30M"), Some(Duration { negative: false, days: 0, seconds: 5400 }));
        assert_eq!(parse_duration("P2W"), Some(Duration { negative: false, days: 14, seconds: 0 }));
        assert_eq!(parse_duration("P1DT12H"), Some(Duration { negative: false, days: 1, seconds: 43_200 }));
        assert_eq!(parse_duration("-PT15M"), Some(Duration { negative: true, days: 0, seconds: 900 }));
        assert_eq!(parse_duration("P"), None);
        assert_eq!(parse_duration("PT"), None);
        assert_eq!(parse_duration("P1H"), None);
        assert_eq!(parse_duration("PT1D"), None);
        assert_eq!(parse_duration("P1"), None);
        assert_eq!(parse_duration("P99999999999D"), None);
    }
}
