//! Offsets from a calendar's own `VTIMEZONE`, for a `TZID` that is neither
//! an IANA nor a Windows zone name (Outlook's "Customized Time Zone", its
//! display names such as "(UTC+01:00) Amsterdam, Berlin, …", or names a
//! server made up).
//!
//! Each `STANDARD` or `DAYLIGHT` observance contributes changes of offset
//! ("onsets") at:
//! - its `DTSTART`, always;
//! - each `RDATE` date-time;
//! - with an `RRULE`: one onset a year, in the year of the time asked about
//!   and the years either side (and the last years of a rule that ended
//!   with `UNTIL` before that). Only yearly rules are read: `FREQ=YEARLY`,
//!   `INTERVAL=1`, at most one `BYMONTH` (the `DTSTART` month when absent),
//!   and one of: nothing (the `DTSTART` day), one `BYMONTHDAY`, one `BYDAY`
//!   with an ordinal (`-1SU`, `2SU`), or one `BYDAY` without an ordinal
//!   together with `BYMONTHDAY` days (the old `BYDAY=SU;BYMONTHDAY=8,…,14`
//!   form). `UNTIL` and `COUNT` end a rule.
//!
//! The offset at an instant is the `TZOFFSETTO` of the latest onset at or
//! before it, or the `TZOFFSETFROM` of the earliest onset when the instant
//! comes first. A `VTIMEZONE` with any observance outside this shape (or
//! without `TZOFFSETFROM`/`TZOFFSETTO`, or with `RDATE` periods) is not
//! used at all, so the time is shown floating rather than wrong; so is one
//! with more than 64 observances.

use chrono::{Datelike, NaiveDate, NaiveDateTime, NaiveTime, Weekday};

use crate::lines::{Component, Property};
use crate::rrule::{parse_rrule, Freq, RRule};
use crate::time::{parse_date_value, DateValue};

/// Most observances read from one `VTIMEZONE`.
const MAX_OBSERVANCES: usize = 64;

/// Most `RDATE` values read from one observance.
const MAX_RDATES: usize = 256;

/// A time zone described by a `VTIMEZONE`.
#[derive(Debug, Clone)]
pub(crate) struct VTimezone {
    /// The `STANDARD` and `DAYLIGHT` observances, in file order.
    observances: Vec<Observance>,
}

/// One `STANDARD` or `DAYLIGHT` sub-component.
#[derive(Debug, Clone)]
struct Observance {
    /// `DTSTART`: local time, in the `from` offset.
    start: NaiveDateTime,
    /// `TZOFFSETFROM`, seconds east of UTC.
    from: i32,
    /// `TZOFFSETTO`, seconds east of UTC.
    to: i32,
    /// The yearly rule, when there is one.
    rule: Option<YearlyRule>,
    /// `RDATE` onsets, local time in the `from` offset.
    rdates: Vec<NaiveDateTime>,
}

/// A yearly onset rule.
#[derive(Debug, Clone)]
struct YearlyRule {
    /// The month, 1 to 12.
    month: u32,
    /// Which day of that month.
    day: DayRule,
    /// No onset after this instant (seconds since the epoch, UTC).
    until: Option<i64>,
    /// No onset after this year (from `COUNT`).
    last_year: Option<i32>,
}

/// Which day of the month a yearly rule falls on.
#[derive(Debug, Clone)]
enum DayRule {
    /// A day of the month; negative counts from the end (-1 is the last).
    MonthDay(i8),
    /// The n-th given weekday; negative counts from the end.
    Nth(i8, Weekday),
    /// The first given weekday among these days of the month.
    WeekdayAmong(Weekday, Vec<i8>),
}

/// One change of offset.
#[derive(Debug, Clone, Copy)]
struct Onset {
    /// When, in seconds since the epoch (UTC).
    at: i64,
    /// The offset before.
    from: i32,
    /// The offset after.
    to: i32,
}

impl VTimezone {
    /// Read a `VTIMEZONE` component.
    ///
    /// Returns `None` when it has no observance, too many, or any
    /// observance this module does not read (see the module
    /// documentation).
    pub(crate) fn from_component(component: &Component) -> Option<VTimezone> {
        let observances: Vec<&Component> =
            component.children.iter().filter(|child| child.name == "STANDARD" || child.name == "DAYLIGHT").collect();
        if observances.is_empty() || observances.len() > MAX_OBSERVANCES {
            return None;
        }
        let observances = observances.into_iter().map(Observance::read).collect::<Option<Vec<_>>>()?;
        Some(VTimezone { observances })
    }

    /// The offset in effect at an instant, in seconds east of UTC.
    ///
    /// `utc_seconds` is the instant. Returns the offset.
    pub(crate) fn offset_at(&self, utc_seconds: i64) -> i32 {
        let year = chrono::DateTime::from_timestamp(utc_seconds, 0).map_or(1970, |at| at.year());
        offset_in(&self.onsets_near(year), utc_seconds)
    }

    /// Convert a local time in this zone to seconds since the epoch.
    ///
    /// `local` is the wall-clock time. A time in a gap uses the offset
    /// before the gap; a time that happens twice gives the earlier instant.
    /// Returns the instant.
    pub(crate) fn local_to_utc(&self, local: NaiveDateTime) -> i64 {
        let onsets = self.onsets_near(local.year());
        let wall = local.and_utc().timestamp();
        let mut offsets: Vec<i32> = onsets.iter().flat_map(|onset| [onset.from, onset.to]).collect();
        offsets.sort_unstable();
        offsets.dedup();
        // A reading is valid when the offset it assumes is the one in
        // effect at the instant it gives.
        let valid = offsets
            .iter()
            .filter(|&&offset| offset_in(&onsets, wall - i64::from(offset)) == offset)
            .map(|&offset| wall - i64::from(offset))
            .min();
        match valid {
            Some(at) => at,
            None => {
                // In a gap: the offset just before it applies. Reading the
                // wall time with the largest offset lands before the change.
                let largest = offsets.last().copied().unwrap_or(0);
                wall - i64::from(offset_in(&onsets, wall - i64::from(largest)))
            }
        }
    }

    /// Every onset that matters around `year`, sorted by time.
    fn onsets_near(&self, year: i32) -> Vec<Onset> {
        let mut onsets = Vec::new();
        for observance in &self.observances {
            observance.onsets_near(year, &mut onsets);
        }
        onsets.sort_by_key(|onset| onset.at);
        onsets
    }
}

/// The offset at `at` given sorted `onsets`: the `to` of the last onset at
/// or before it, else the `from` of the first, else 0 (no onsets).
fn offset_in(onsets: &[Onset], at: i64) -> i32 {
    match onsets.iter().rev().find(|onset| onset.at <= at) {
        Some(onset) => onset.to,
        None => onsets.first().map_or(0, |onset| onset.from),
    }
}

impl Observance {
    /// Read a `STANDARD` or `DAYLIGHT` component. Returns `None` when it is
    /// outside the shape this module reads.
    fn read(component: &Component) -> Option<Observance> {
        let start = match parse_date_value(&component.property("DTSTART")?.value)? {
            DateValue::Date(date) => date.and_time(NaiveTime::MIN),
            DateValue::Local(local) | DateValue::Utc(local) => local,
        };
        let from = parse_offset(&component.property("TZOFFSETFROM")?.value)?;
        let to = parse_offset(&component.property("TZOFFSETTO")?.value)?;
        let mut rules = component.properties_named("RRULE");
        let rule = match (rules.next(), rules.next()) {
            (None, _) => None,
            (Some(rule), None) => Some(YearlyRule::read(rule, start, from)?),
            (Some(_), Some(_)) => return None,
        };
        let mut rdates = Vec::new();
        for property in component.properties_named("RDATE") {
            if property.param("VALUE").is_some_and(|kind| kind.eq_ignore_ascii_case("PERIOD")) {
                return None;
            }
            for value in property.value.split(',') {
                let onset = match parse_date_value(value)? {
                    DateValue::Date(date) => date.and_time(start.time()),
                    DateValue::Local(local) | DateValue::Utc(local) => local,
                };
                rdates.push(onset);
                if rdates.len() > MAX_RDATES {
                    return None;
                }
            }
        }
        Some(Observance { start, from, to, rule, rdates })
    }

    /// Add this observance's onsets around `year` to `onsets`.
    fn onsets_near(&self, year: i32, onsets: &mut Vec<Onset>) {
        let onset = |local: NaiveDateTime| Onset {
            at: local.and_utc().timestamp() - i64::from(self.from),
            from: self.from,
            to: self.to,
        };
        onsets.push(onset(self.start));
        onsets.extend(self.rdates.iter().map(|&local| onset(local)));
        let Some(rule) = &self.rule else {
            return;
        };
        let mut years = vec![year - 1, year, year + 1];
        let ended = rule.last_year.into_iter().chain(rule.until.and_then(year_of)).min();
        if let Some(ended) = ended.filter(|ended| *ended < year - 1) {
            years.extend([ended - 1, ended]);
        }
        for candidate in years {
            if candidate < self.start.year() || rule.last_year.is_some_and(|last| candidate > last) {
                continue;
            }
            let Some(date) = rule.date_in(candidate) else {
                continue;
            };
            let local = date.and_time(self.start.time());
            if local < self.start {
                continue;
            }
            let at = onset(local);
            if rule.until.is_some_and(|until| at.at > until) {
                continue;
            }
            onsets.push(at);
        }
    }
}

/// The UTC year of an instant, if it is in range.
fn year_of(utc_seconds: i64) -> Option<i32> {
    chrono::DateTime::from_timestamp(utc_seconds, 0).map(|at| at.year())
}

impl YearlyRule {
    /// Read an observance's `RRULE`.
    ///
    /// `start` and `from` are the observance's `DTSTART` and
    /// `TZOFFSETFROM` (for a local `UNTIL` and the defaults). Returns
    /// `None` when the rule is outside the shape this module reads.
    fn read(property: &Property, start: NaiveDateTime, from: i32) -> Option<YearlyRule> {
        let rule: RRule = parse_rrule(&property.value)?;
        if rule.freq != Freq::Yearly || rule.interval != 1 || rule.other_parts || rule.by_month.len() > 1 {
            return None;
        }
        let month = rule.by_month.first().copied().unwrap_or(start.month());
        let day = match (rule.by_day.as_slice(), rule.by_month_day.as_slice()) {
            ([], []) => DayRule::MonthDay(i8::try_from(start.day()).ok()?),
            ([], [day]) => DayRule::MonthDay(*day),
            ([weekday], []) => DayRule::Nth(weekday.ordinal?, weekday.weekday),
            ([weekday], days) if weekday.ordinal.is_none() => DayRule::WeekdayAmong(weekday.weekday, days.to_vec()),
            // Deliberate: every other combination is a shape not read.
            _ => return None,
        };
        let until = match rule.until.as_deref().map(parse_date_value) {
            None => None,
            Some(None) => return None,
            Some(Some(DateValue::Utc(at))) => Some(at.and_utc().timestamp()),
            Some(Some(DateValue::Local(at))) => Some(at.and_utc().timestamp() - i64::from(from)),
            Some(Some(DateValue::Date(date))) => Some(date.and_time(NaiveTime::MIN).and_utc().timestamp() + 86_399),
        };
        let last_year = match rule.count {
            Some(0) => return None,
            Some(count) => Some(start.year().checked_add(i32::try_from(count - 1).ok()?)?),
            None => None,
        };
        Some(YearlyRule { month, day, until, last_year })
    }

    /// The date of the onset in `year`, or `None` when that year has no
    /// such day (a fifth Sunday, the 31st of a short month).
    fn date_in(&self, year: i32) -> Option<NaiveDate> {
        match &self.day {
            DayRule::MonthDay(day) => month_day(year, self.month, *day),
            DayRule::Nth(ordinal, weekday) => nth_weekday(year, self.month, *ordinal, *weekday),
            DayRule::WeekdayAmong(weekday, days) => {
                let mut dates: Vec<NaiveDate> =
                    days.iter().filter_map(|day| month_day(year, self.month, *day)).collect();
                dates.sort();
                dates.into_iter().find(|date| date.weekday() == *weekday)
            }
        }
    }
}

/// The date of day `day` (negative from the end) of a month.
fn month_day(year: i32, month: u32, day: i8) -> Option<NaiveDate> {
    if day > 0 {
        NaiveDate::from_ymd_opt(year, month, u32::from(day.unsigned_abs()))
    } else {
        let last = last_day_of_month(year, month)?;
        last.checked_sub_days(chrono::Days::new(u64::from(day.unsigned_abs()) - 1)).filter(|date| date.month() == month)
    }
}

/// The last day of a month.
fn last_day_of_month(year: i32, month: u32) -> Option<NaiveDate> {
    let (next_year, next_month) = if month == 12 { (year + 1, 1) } else { (year, month + 1) };
    NaiveDate::from_ymd_opt(next_year, next_month, 1)?.pred_opt()
}

/// The `ordinal`-th `weekday` of a month (negative counts from the end).
fn nth_weekday(year: i32, month: u32, ordinal: i8, weekday: Weekday) -> Option<NaiveDate> {
    if ordinal > 0 {
        NaiveDate::from_weekday_of_month_opt(year, month, weekday, ordinal.unsigned_abs())
    } else {
        let last = last_day_of_month(year, month)?;
        let back = (7 + last.weekday().num_days_from_monday() - weekday.num_days_from_monday()) % 7;
        let weeks = u64::from(ordinal.unsigned_abs()) - 1;
        last.checked_sub_days(chrono::Days::new(u64::from(back) + weeks * 7)).filter(|date| date.month() == month)
    }
}

/// Read a UTC offset such as `+0100`, `-0800`, `+053000`, `+01:00` or
/// `+01`. Returns seconds east of UTC, or `None` when malformed or not
/// below 24 hours.
fn parse_offset(value: &str) -> Option<i32> {
    let value = value.trim();
    let (sign, digits) = match value.as_bytes().first()? {
        b'+' => (1, &value[1..]),
        b'-' => (-1, &value[1..]),
        // Deliberate: an offset must start with a sign.
        _ => return None,
    };
    let digits: String = digits.chars().filter(|c| *c != ':').collect();
    if !matches!(digits.len(), 2 | 4 | 6) || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let hours: i32 = digits[..2].parse().ok()?;
    let minutes: i32 = digits.get(2..4).map_or(Some(0), |m| m.parse().ok())?;
    let seconds: i32 = digits.get(4..6).map_or(Some(0), |s| s.parse().ok())?;
    if hours >= 24 || minutes >= 60 || seconds >= 60 {
        return None;
    }
    Some(sign * (hours * 3600 + minutes * 60 + seconds))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn offsets() {
        assert_eq!(parse_offset("+0100"), Some(3600));
        assert_eq!(parse_offset("-0800"), Some(-28_800));
        assert_eq!(parse_offset("+0530"), Some(19_800));
        assert_eq!(parse_offset("+053010"), Some(19_810));
        assert_eq!(parse_offset("+05:30"), Some(19_800));
        assert_eq!(parse_offset("0100"), None);
        assert_eq!(parse_offset("+2500"), None);
        assert_eq!(parse_offset("+1"), None);
    }

    #[test]
    fn nth_weekdays() {
        let date = |y, m, d| NaiveDate::from_ymd_opt(y, m, d);
        assert_eq!(nth_weekday(2026, 3, -1, Weekday::Sun), date(2026, 3, 29));
        assert_eq!(nth_weekday(2026, 10, -1, Weekday::Sun), date(2026, 10, 25));
        assert_eq!(nth_weekday(2026, 3, 2, Weekday::Sun), date(2026, 3, 8));
        assert_eq!(nth_weekday(2026, 11, 1, Weekday::Sun), date(2026, 11, 1));
        assert_eq!(nth_weekday(2026, 2, 5, Weekday::Sun), None);
        assert_eq!(nth_weekday(2026, 2, -5, Weekday::Sun), None);
        assert_eq!(month_day(2026, 2, -1), date(2026, 2, 28));
        assert_eq!(month_day(2026, 2, 31), None);
    }
}
