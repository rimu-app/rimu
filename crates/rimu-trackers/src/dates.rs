//! The list header's `YYYY-MM-DD` date as Unix time.

/// Midnight UTC of a `YYYY-MM-DD` date, in Unix seconds.
///
/// Input: the date text (already checked by the list parser). Returns the
/// time, or `None` when the text is not such a date.
pub fn date_to_unix(date: &str) -> Option<i64> {
    let mut parts = date.split('-');
    let year: i64 = parts.next()?.parse().ok()?;
    let month: i64 = parts.next()?.parse().ok()?;
    let day: i64 = parts.next()?.parse().ok()?;
    if parts.next().is_some() || !(1..=12).contains(&month) || !(1..=31).contains(&day) {
        return None;
    }
    // Days from 1970-01-01 to the date (Howard Hinnant's days_from_civil).
    let y = if month <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (month + 9) % 12;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    Some((era * 146_097 + doe - 719_468) * 86_400)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates_convert_to_midnight_utc() {
        assert_eq!(date_to_unix("1970-01-01"), Some(0));
        assert_eq!(date_to_unix("2000-03-01"), Some(951_868_800));
        assert_eq!(date_to_unix("2026-12-01"), Some(1_796_083_200));
        assert_eq!(date_to_unix("2026-13-01"), None);
        assert_eq!(date_to_unix("soon"), None);
    }
}
