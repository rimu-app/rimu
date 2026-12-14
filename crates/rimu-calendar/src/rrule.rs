//! Reading an `RRULE` value into its parts. Used both for the event's
//! repeat phrase and for the yearly rules of a `VTIMEZONE`. Nothing here
//! expands occurrences.

use chrono::Weekday;

/// The `FREQ` of a rule.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Freq {
    /// Every second.
    Secondly,
    /// Every minute.
    Minutely,
    /// Every hour.
    Hourly,
    /// Every day.
    Daily,
    /// Every week.
    Weekly,
    /// Every month.
    Monthly,
    /// Every year.
    Yearly,
}

/// One `BYDAY` entry, such as `MO`, `2TU` or `-1FR`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct WeekdayNum {
    /// The ordinal within the month or year (`2` in `2TU`), if any.
    pub ordinal: Option<i8>,
    /// The day of the week.
    pub weekday: Weekday,
}

/// The parts of an `RRULE` that Rimu reads.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RRule {
    /// `FREQ`.
    pub freq: Freq,
    /// `INTERVAL`, 1 when absent.
    pub interval: u32,
    /// `BYDAY`, in rule order.
    pub by_day: Vec<WeekdayNum>,
    /// `BYMONTHDAY`, in rule order.
    pub by_month_day: Vec<i8>,
    /// `BYMONTH`, in rule order.
    pub by_month: Vec<u32>,
    /// `COUNT`.
    pub count: Option<u32>,
    /// `UNTIL`, as written.
    pub until: Option<String>,
    /// The rule has a part Rimu does not describe (`BYSETPOS`, `BYHOUR`,
    /// `BYWEEKNO`, `RSCALE`, extensions, …). `WKST` does not count.
    pub other_parts: bool,
}

/// Read an `RRULE` value.
///
/// `value` is the property value, e.g. `FREQ=WEEKLY;BYDAY=MO,WE`, with
/// part names in any case. Returns `None` when `FREQ` is missing or
/// unknown, a part has no `=`, or a known part's value is malformed
/// (`INTERVAL=0`, a bad weekday, `COUNT=lots`, …).
pub(crate) fn parse_rrule(value: &str) -> Option<RRule> {
    let mut freq = None;
    let mut rule = RRule {
        freq: Freq::Daily,
        interval: 1,
        by_day: Vec::new(),
        by_month_day: Vec::new(),
        by_month: Vec::new(),
        count: None,
        until: None,
        other_parts: false,
    };
    for part in value.trim().split(';').filter(|part| !part.is_empty()) {
        let (name, part_value) = part.split_once('=')?;
        match name.trim().to_ascii_uppercase().as_str() {
            "FREQ" => freq = Some(parse_freq(part_value)?),
            "INTERVAL" => {
                rule.interval = part_value.trim().parse().ok().filter(|interval: &u32| *interval > 0)?;
            }
            "BYDAY" => {
                rule.by_day = part_value.split(',').map(parse_weekday_num).collect::<Option<Vec<_>>>()?;
            }
            "BYMONTHDAY" => {
                rule.by_month_day = part_value
                    .split(',')
                    .map(|day| day.trim().parse::<i8>().ok().filter(|day| (1..=31).contains(&day.abs())))
                    .collect::<Option<Vec<_>>>()?;
            }
            "BYMONTH" => {
                rule.by_month = part_value
                    .split(',')
                    .map(|month| month.trim().parse::<u32>().ok().filter(|month| (1..=12).contains(month)))
                    .collect::<Option<Vec<_>>>()?;
            }
            "COUNT" => rule.count = Some(part_value.trim().parse().ok()?),
            "UNTIL" => rule.until = Some(part_value.trim().to_string()),
            "WKST" => {}
            // Deliberate catch-all: every other part (standard or not) is
            // one Rimu does not describe.
            _ => rule.other_parts = true,
        }
    }
    rule.freq = freq?;
    Some(rule)
}

/// Read a `FREQ` value (case-insensitive). Returns `None` when unknown.
fn parse_freq(value: &str) -> Option<Freq> {
    match value.trim().to_ascii_uppercase().as_str() {
        "SECONDLY" => Some(Freq::Secondly),
        "MINUTELY" => Some(Freq::Minutely),
        "HOURLY" => Some(Freq::Hourly),
        "DAILY" => Some(Freq::Daily),
        "WEEKLY" => Some(Freq::Weekly),
        "MONTHLY" => Some(Freq::Monthly),
        "YEARLY" => Some(Freq::Yearly),
        // Deliberate catch-all: FREQ is read from untrusted text.
        _ => None,
    }
}

/// Read one `BYDAY` entry such as `MO`, `+2TU` or `-1FR`.
///
/// Returns `None` for an unknown day or an ordinal outside ±1..=53.
fn parse_weekday_num(text: &str) -> Option<WeekdayNum> {
    let text = text.trim();
    let split = text.len().checked_sub(2)?;
    let (number, day) = (text.get(..split)?, text.get(split..)?);
    let weekday = parse_weekday(day)?;
    let ordinal = if number.is_empty() {
        None
    } else {
        let ordinal: i8 = number.strip_prefix('+').unwrap_or(number).parse().ok()?;
        if ordinal == 0 || ordinal.unsigned_abs() > 53 {
            return None;
        }
        Some(ordinal)
    };
    Some(WeekdayNum { ordinal, weekday })
}

/// Read a two-letter day code (`MO` … `SU`, any case). Returns `None` when
/// unknown.
fn parse_weekday(code: &str) -> Option<Weekday> {
    match code.to_ascii_uppercase().as_str() {
        "MO" => Some(Weekday::Mon),
        "TU" => Some(Weekday::Tue),
        "WE" => Some(Weekday::Wed),
        "TH" => Some(Weekday::Thu),
        "FR" => Some(Weekday::Fri),
        "SA" => Some(Weekday::Sat),
        "SU" => Some(Weekday::Sun),
        // Deliberate catch-all: day codes are read from untrusted text.
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_parts() {
        let rule = parse_rrule("freq=monthly;interval=2;byday=-1fr;count=4;wkst=su").expect("parses");
        assert_eq!(rule.freq, Freq::Monthly);
        assert_eq!(rule.interval, 2);
        assert_eq!(rule.by_day, [WeekdayNum { ordinal: Some(-1), weekday: Weekday::Fri }]);
        assert_eq!(rule.count, Some(4));
        assert!(!rule.other_parts);
    }

    #[test]
    fn rejects_malformed() {
        assert!(parse_rrule("BYDAY=MO").is_none());
        assert!(parse_rrule("FREQ=DAILY;BYDAY=XX").is_none());
        assert!(parse_rrule("FREQ=DAILY;BYDAY=0MO").is_none());
        assert!(parse_rrule("FREQ=DAILY;BYMONTHDAY=32").is_none());
        assert!(parse_rrule("FREQ=DAILY;BYMONTH=13").is_none());
        assert!(parse_rrule("FREQ=DAILY;JUNK").is_none());
    }
}
