//! Small text helpers shared by the parser.

/// Truncate `s` to at most `max` characters, on a char boundary.
///
/// Inputs: the string to shorten in place and the character budget. Returns
/// nothing.
pub(crate) fn truncate_chars(s: &mut String, max: usize) {
    if let Some((idx, _)) = s.char_indices().nth(max) {
        s.truncate(idx);
    }
}

/// Build a one-line preview of a body.
///
/// Inputs: the plain-text body and the maximum number of characters.
/// Whitespace runs collapse to single spaces and quoted reply lines (starting
/// with `>`) are skipped. Returns the preview, possibly empty.
pub(crate) fn preview_of(body: &str, max: usize) -> String {
    let mut out = String::new();
    let mut count = 0;
    'lines: for line in body.lines() {
        if line.trim_start().starts_with('>') {
            continue;
        }
        for word in line.split_whitespace() {
            if count > 0 {
                out.push(' ');
                count += 1;
            }
            for ch in word.chars() {
                if count >= max {
                    break 'lines;
                }
                out.push(ch);
                count += 1;
            }
            if count >= max {
                break 'lines;
            }
        }
    }
    out.truncate(out.trim_end().len());
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn truncates_on_char_boundary() {
        let mut s = "ёжик".to_string();
        truncate_chars(&mut s, 2);
        assert_eq!(s, "ёж");
    }

    #[test]
    fn preview_collapses_whitespace_and_skips_quotes() {
        let body = "Hello   there,\r\n\r\n> old text\n  second\tline";
        assert_eq!(preview_of(body, 100), "Hello there, second line");
    }

    #[test]
    fn preview_respects_the_budget() {
        assert_eq!(preview_of("привет мир и все", 10), "привет мир");
        assert_eq!(preview_of("abcdefgh", 3), "abc");
        assert_eq!(preview_of("", 10), "");
    }
}
