//! Reading the dates of `after:`, `before:` and `date:`.

/// What "today" means for relative dates (`after:today`, `before:7d`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DayClock {
    /// The current time, Unix seconds.
    pub now: i64,
    /// The user's offset from UTC in seconds (east is positive), so that
    /// "today" starts at their local midnight.
    pub utc_offset: i32,
}

impl DayClock {
    /// The system clock, with days starting at UTC midnight.
    pub fn utc_now() -> Self {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |elapsed| elapsed.as_secs() as i64);
        Self { now, utc_offset: 0 }
    }

    /// Unix seconds at which the user's current day started.
    fn start_of_today(&self) -> i64 {
        let offset = i64::from(self.utc_offset);
        (self.now + offset).div_euclid(86_400) * 86_400 - offset
    }
}

/// Parse a date operator's value: a relative day or an absolute date.
///
/// Relative forms, resolved in the user's time zone: `today`, `yesterday`,
/// and `Nd` for the day N days ago (`7d`, `30d`). Otherwise as
/// [`parse_date_range`]. Returns the half-open interval `[start, end)` of
/// that day (or month, or year) in Unix seconds, or `None`.
pub fn parse_date_value(value: &str, clock: DayClock) -> Option<(i64, i64)> {
    let lower = value.trim().to_lowercase();
    let days_ago = match lower.as_str() {
        "today" => Some(0),
        "yesterday" => Some(1),
        other => other.strip_suffix('d').and_then(|n| n.parse::<i64>().ok()).filter(|n| (0..=36_500).contains(n)),
    };
    match days_ago {
        Some(days) => {
            let start = clock.start_of_today() - days * 86_400;
            Some((start, start + 86_400))
        }
        None => parse_date_range(value),
    }
}

/// Parse an absolute date: `YYYY`, `YYYY-MM` or `YYYY-MM-DD` (also with `/`
/// or `.`), `D.M.YYYY`, `M/D/YYYY` or `D/M/YYYY`.
///
/// With the year last, dots mean day before month (20.11.2023). Slashes mean
/// month before day (11/20/2023), unless the first number is above 12 and can
/// only be the day (20/11/2023); so 3/4/2023, which could be either, is
/// March 4.
///
/// Returns the half-open UTC interval `[start, end)` in Unix seconds, or
/// `None` if `value` is not such a date.
pub fn parse_date_range(value: &str) -> Option<(i64, i64)> {
    let parts: Vec<&str> = value.split(['-', '/', '.']).collect();
    let num = |s: &str| s.parse::<i64>().ok();
    match parts.as_slice() {
        [y] if y.len() == 4 => {
            let y = num(y)?;
            Some((ymd_to_unix(y, 1, 1), ymd_to_unix(y + 1, 1, 1)))
        }
        [y, m] if y.len() == 4 => {
            let (y, m) = (num(y)?, num(m)?);
            if !(1..=12).contains(&m) {
                return None;
            }
            let (ny, nm) = if m == 12 { (y + 1, 1) } else { (y, m + 1) };
            Some((ymd_to_unix(y, m, 1), ymd_to_unix(ny, nm, 1)))
        }
        [y, m, d] if y.len() == 4 => day_range(num(y)?, num(m)?, num(d)?),
        [first, second, y] if y.len() == 4 => {
            let (first, second, y) = (num(first)?, num(second)?, num(y)?);
            let separators: Vec<char> = value.chars().filter(|c| matches!(c, '-' | '/' | '.')).collect();
            match separators.as_slice() {
                ['.', '.'] => day_range(y, second, first),
                ['/', '/'] if first > 12 => day_range(y, second, first),
                ['/', '/'] => day_range(y, first, second),
                // Typed text can mix or use other separators; those are no date.
                _ => None,
            }
        }
        // Typed text can have any number of parts of any length.
        _ => None,
    }
}

/// One day.
///
/// Inputs: the year, the month and the day of the month. Returns its
/// half-open UTC interval in Unix seconds, or `None` when the month or the
/// day is out of range.
fn day_range(y: i64, m: i64, d: i64) -> Option<(i64, i64)> {
    if !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    let start = ymd_to_unix(y, m, d);
    Some((start, start + 86_400))
}

/// Days-from-civil (Howard Hinnant).
///
/// Returns Unix seconds at 00:00 UTC of `y-m-d`.
fn ymd_to_unix(y: i64, m: i64, d: i64) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = (m + 9) % 12;
    let doy = (153 * mp + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    (era * 146_097 + doe - 719_468) * 86_400
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A date with the year last is read by its separator, and a slash date
    /// with a first number above 12 as day before month.
    #[test]
    fn dates_with_the_year_last() {
        let nov_20 = parse_date_range("2023-11-20");
        assert_eq!(nov_20, Some((1_700_438_400, 1_700_524_800)));
        for value in ["20.11.2023", "11/20/2023", "20/11/2023", "2023/11/20", "2023.11.20"] {
            assert_eq!(parse_date_range(value), nov_20, "{value}");
        }
        // Could be either: slashes are month first, dots day first.
        assert_eq!(parse_date_range("3/4/2023"), parse_date_range("2023-03-04"));
        assert_eq!(parse_date_range("03/04/2023"), parse_date_range("2023-03-04"));
        assert_eq!(parse_date_range("3.4.2023"), parse_date_range("2023-04-03"));
        for value in [
            "20/20/2023",
            "11.20.2023",
            "0/5/2023",
            "32.1.2023",
            "20-11-2023",
            "11/20.2023",
            "11/20/23",
            "1/2/3/2023",
            "//2023",
        ] {
            assert_eq!(parse_date_range(value), None, "{value}");
        }
    }
}
