//! Reading the sizes of `larger:`, `smaller:` and `size:`.

/// Parse a size: a whole number of bytes, or of thousands (`k`, `kb`) or
/// millions (`m`, `mb`) of them.
///
/// A megabyte is 1,000,000 bytes, as in the sizes macOS and the app show.
/// Input: the value as typed, in any case. Returns the bytes, or `None` when
/// it is no such size.
pub fn parse_size(value: &str) -> Option<u64> {
    let lower = value.trim().to_lowercase();
    let digits = lower.trim_end_matches(|c: char| !c.is_ascii_digit());
    if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let unit: u64 = match &lower[digits.len()..] {
        "" => 1,
        "k" | "kb" => 1_000,
        "m" | "mb" => 1_000_000,
        // The value is arbitrary user text; anything else is no unit.
        _ => return None,
    };
    digits.parse::<u64>().ok()?.checked_mul(unit)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sizes_have_a_number_and_a_unit() {
        let cases = [
            ("5m", Some(5_000_000)),
            ("5MB", Some(5_000_000)),
            ("200k", Some(200_000)),
            ("200kb", Some(200_000)),
            ("1234", Some(1234)),
            ("0", Some(0)),
            ("", None),
            ("m", None),
            ("-5m", None),
            ("+5m", None),
            ("1.5m", None),
            ("5 m", None),
            ("5x", None),
            ("5mbm", None),
            ("5m5", None),
            ("99999999999999999999", None),
            ("99999999999999999m", None),
        ];
        for (value, expected) in cases {
            assert_eq!(parse_size(value), expected, "{value}");
        }
    }
}
