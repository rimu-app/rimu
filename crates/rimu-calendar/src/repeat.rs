//! One English phrase for an event's `RRULE`, such as "Repeats weekly on
//! Monday and Wednesday, until 31 Dec 2026". Rules that do not fit one of
//! the phrases below are [`Repeat::Complex`]; occurrences are never
//! expanded.
//!
//! - `DAILY`: "Repeats daily", "Repeats every 2 days"; with exactly
//!   `BYDAY=MO,TU,WE,TH,FR` "Repeats every weekday".
//! - `WEEKLY`: "Repeats weekly on Monday", "… on Monday and Wednesday",
//!   "… on Monday, Wednesday and Friday", "Repeats every 2 weeks on
//!   Tuesday", and "Repeats every weekday" for Monday to Friday; with no
//!   `BYDAY`, the weekday of `DTSTART`.
//! - `MONTHLY`: "Repeats monthly", "Repeats every 3 months", "… on the
//!   15th", "… on the last day", "… on the first Monday" (first to fifth,
//!   or last for -1).
//! - `YEARLY`: "Repeats yearly", "Repeats every 4 years", with no `BY…`
//!   parts.
//!
//! ", until 31 Dec 2026" or ", 10 times" is added for `UNTIL` or `COUNT`.

use chrono::{Datelike, NaiveDate, Weekday};

use crate::model::Repeat;
use crate::rrule::{Freq, RRule, WeekdayNum};

/// Monday to Friday, in week order.
const WEEKDAYS: [Weekday; 5] = [Weekday::Mon, Weekday::Tue, Weekday::Wed, Weekday::Thu, Weekday::Fri];

/// Describe a rule.
///
/// `rule` is the parsed `RRULE`; `start_weekday` is the weekday of
/// `DTSTART` in its own zone (used by a weekly rule without `BYDAY`);
/// `until` is the `UNTIL` date in the event's zone, which the caller must
/// supply whenever `rule.until` is set. Returns the phrase, or
/// [`Repeat::Complex`].
pub(crate) fn describe(rule: &RRule, start_weekday: Weekday, until: Option<NaiveDate>) -> Repeat {
    if rule.other_parts || (rule.count.is_some() && rule.until.is_some()) || (rule.until.is_some() && until.is_none()) {
        return Repeat::Complex;
    }
    let Some(base) = base_phrase(rule, start_weekday) else {
        return Repeat::Complex;
    };
    let tail = match (until, rule.count) {
        (Some(date), _) => format!(", until {} {} {}", date.day(), month_abbreviation(date.month()), date.year()),
        (None, Some(1)) => ", 1 time".to_string(),
        (None, Some(count)) => format!(", {count} times"),
        (None, None) => String::new(),
    };
    Repeat::Phrase(format!("{base}{tail}"))
}

/// The phrase without the until/count tail, or `None` for a complex rule.
fn base_phrase(rule: &RRule, start_weekday: Weekday) -> Option<String> {
    match rule.freq {
        Freq::Secondly | Freq::Minutely | Freq::Hourly => None,
        Freq::Daily => {
            if !rule.by_month.is_empty() || !rule.by_month_day.is_empty() {
                return None;
            }
            if rule.by_day.is_empty() {
                Some(every(rule.interval, "daily", "days"))
            } else if rule.interval == 1 && plain_days(&rule.by_day)? == WEEKDAYS {
                Some("Repeats every weekday".to_string())
            } else {
                None
            }
        }
        Freq::Weekly => {
            if !rule.by_month.is_empty() || !rule.by_month_day.is_empty() {
                return None;
            }
            let days = if rule.by_day.is_empty() { vec![start_weekday] } else { plain_days(&rule.by_day)? };
            if rule.interval == 1 && days == WEEKDAYS {
                return Some("Repeats every weekday".to_string());
            }
            let names: Vec<&str> = days.iter().map(|day| weekday_name(*day)).collect();
            Some(format!("{} on {}", every(rule.interval, "weekly", "weeks"), join_list(&names)))
        }
        Freq::Monthly => {
            if !rule.by_month.is_empty() {
                return None;
            }
            let base = every(rule.interval, "monthly", "months");
            match (rule.by_day.as_slice(), rule.by_month_day.as_slice()) {
                ([], []) => Some(base),
                ([], [-1]) => Some(format!("{base} on the last day")),
                ([], [day]) if *day > 0 => Some(format!("{base} on the {}", ordinal_suffix(*day))),
                ([WeekdayNum { ordinal: Some(ordinal), weekday }], []) => {
                    Some(format!("{base} on the {} {}", ordinal_word(*ordinal)?, weekday_name(*weekday)))
                }
                // Deliberate: every other combination of parts is complex.
                _ => None,
            }
        }
        Freq::Yearly => {
            if rule.by_day.is_empty() && rule.by_month_day.is_empty() && rule.by_month.is_empty() {
                Some(every(rule.interval, "yearly", "years"))
            } else {
                None
            }
        }
    }
}

/// "Repeats daily" for interval 1, else "Repeats every 2 days".
fn every(interval: u32, once: &str, unit: &str) -> String {
    if interval == 1 {
        format!("Repeats {once}")
    } else {
        format!("Repeats every {interval} {unit}")
    }
}

/// The weekdays of a `BYDAY` without ordinals, in week order (Monday
/// first) and without duplicates; `None` when any entry has an ordinal.
fn plain_days(by_day: &[WeekdayNum]) -> Option<Vec<Weekday>> {
    if by_day.iter().any(|day| day.ordinal.is_some()) {
        return None;
    }
    let mut days: Vec<Weekday> = by_day.iter().map(|day| day.weekday).collect();
    days.sort_by_key(|day| day.num_days_from_monday());
    days.dedup();
    Some(days)
}

/// "A", "A and B", "A, B and C".
fn join_list(items: &[&str]) -> String {
    match items {
        [] => String::new(),
        [only] => (*only).to_string(),
        [init @ .., last] => format!("{} and {last}", init.join(", ")),
    }
}

/// The English name of a weekday.
fn weekday_name(day: Weekday) -> &'static str {
    match day {
        Weekday::Mon => "Monday",
        Weekday::Tue => "Tuesday",
        Weekday::Wed => "Wednesday",
        Weekday::Thu => "Thursday",
        Weekday::Fri => "Friday",
        Weekday::Sat => "Saturday",
        Weekday::Sun => "Sunday",
    }
}

/// "first" … "fifth" and "last" for -1; `None` for other ordinals.
fn ordinal_word(ordinal: i8) -> Option<&'static str> {
    match ordinal {
        1 => Some("first"),
        2 => Some("second"),
        3 => Some("third"),
        4 => Some("fourth"),
        5 => Some("fifth"),
        -1 => Some("last"),
        // Deliberate: every other ordinal (-2, 6, …) has no phrase.
        _ => None,
    }
}

/// "1st", "2nd", "3rd", "4th", "11th", "21st", …
fn ordinal_suffix(day: i8) -> String {
    let suffix = match (day % 10, day % 100) {
        (_, 11..=13) => "th",
        (1, _) => "st",
        (2, _) => "nd",
        (3, _) => "rd",
        // Deliberate: every other ending takes "th".
        _ => "th",
    };
    format!("{day}{suffix}")
}

/// "Jan" … "Dec" for months 1 to 12.
fn month_abbreviation(month: u32) -> &'static str {
    const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    month.checked_sub(1).and_then(|index| MONTHS.get(index as usize)).copied().unwrap_or("")
}
