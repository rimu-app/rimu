//! Plain-text helpers: charset decoding, whitespace normalization, truncation,
//! and the iCalendar extractor.

use encoding_rs::{Encoding, UTF_16BE, UTF_16LE, WINDOWS_1251, WINDOWS_1252};

/// Decode bytes of unknown charset into a `String`.
///
/// Behavior: honors UTF-8/UTF-16 byte-order marks, accepts valid UTF-8, and
/// otherwise decodes as windows-1251 when the result is mostly Cyrillic and as
/// windows-1252 when it is not.
/// Inputs: raw bytes. Returns the decoded text.
pub fn decode_bytes(bytes: &[u8]) -> String {
    if let Some(rest) = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
        return String::from_utf8_lossy(rest).into_owned();
    }
    if let Some(rest) = bytes.strip_prefix(&[0xFF, 0xFE]) {
        return decode_with(UTF_16LE, rest);
    }
    if let Some(rest) = bytes.strip_prefix(&[0xFE, 0xFF]) {
        return decode_with(UTF_16BE, rest);
    }
    if let Ok(s) = std::str::from_utf8(bytes) {
        return s.to_owned();
    }
    let cyr = decode_with(WINDOWS_1251, bytes);
    let (letters, cyrillic) = cyr
        .chars()
        .filter(|c| c.is_alphabetic())
        .fold((0usize, 0usize), |(l, c), ch| (l + 1, c + usize::from(('\u{400}'..='\u{4FF}').contains(&ch))));
    if letters > 0 && cyrillic * 2 > letters {
        cyr
    } else {
        decode_with(WINDOWS_1252, bytes)
    }
}

/// Decode `bytes` with a specific encoding, replacing malformed sequences.
///
/// Inputs: the encoding and the bytes. Returns the decoded text.
fn decode_with(enc: &'static Encoding, bytes: &[u8]) -> String {
    enc.decode_without_bom_handling(bytes).0.into_owned()
}

/// Normalize whitespace: runs of spaces/tabs collapse to one space, lines are
/// trimmed, and runs of blank lines collapse to a single blank line.
///
/// Inputs: arbitrary text. Returns the normalized text with no leading or
/// trailing whitespace (possibly empty).
pub fn normalize(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut blank_run = 0usize;
    for line in text.split(['\n', '\r', '\u{0B}', '\u{0C}', '\u{2028}', '\u{2029}']) {
        let mut cleaned = String::with_capacity(line.len());
        for word in line.split(|c: char| c.is_whitespace() || c == '\u{FEFF}' || c == '\0') {
            if word.is_empty() {
                continue;
            }
            if !cleaned.is_empty() {
                cleaned.push(' ');
            }
            cleaned.push_str(word);
        }
        if cleaned.is_empty() {
            blank_run += 1;
            continue;
        }
        if !out.is_empty() {
            out.push('\n');
            if blank_run > 0 {
                out.push('\n');
            }
        }
        blank_run = 0;
        out.push_str(&cleaned);
    }
    out
}

/// Truncate `text` to at most `max_chars` characters on a char boundary.
///
/// Inputs: the text and the character limit. Returns the (possibly shortened) text.
pub fn truncate_chars(mut text: String, max_chars: usize) -> String {
    if let Some((idx, _)) = text.char_indices().nth(max_chars) {
        text.truncate(idx);
    }
    text
}

/// Extract plain text from decoded bytes (txt, csv, markdown, json, ...).
///
/// Inputs: raw bytes of unknown charset. Returns the decoded text.
pub fn extract_plain(data: &[u8]) -> String {
    decode_bytes(data)
}

/// Extract the human-readable fields of an iCalendar file.
///
/// Behavior: unfolds continuation lines, keeps SUMMARY, DESCRIPTION, LOCATION,
/// COMMENT and ORGANIZER/ATTENDEE common names, and unescapes `\n`, `\,`, `\;`, `\\`.
/// Inputs: raw bytes. Returns one field value per line.
pub fn extract_ics(data: &[u8]) -> String {
    let text = decode_bytes(data).replace("\r\n", "\n");
    let mut lines: Vec<String> = Vec::new();
    for raw in text.split('\n') {
        match raw.strip_prefix([' ', '\t']) {
            Some(cont) if !lines.is_empty() => {
                if let Some(last) = lines.last_mut() {
                    last.push_str(cont);
                }
            }
            Some(_) | None => lines.push(raw.to_owned()),
        }
    }
    let mut out = String::new();
    for line in lines {
        let Some((head, value)) = line.split_once(':') else {
            continue;
        };
        let mut parts = head.split(';');
        let key = parts.next().unwrap_or("").to_ascii_uppercase();
        match key.as_str() {
            "SUMMARY" | "DESCRIPTION" | "LOCATION" | "COMMENT" => {
                out.push_str(&unescape_ics(value));
                out.push('\n');
            }
            "ORGANIZER" | "ATTENDEE" => {
                for p in parts {
                    if let Some(cn) = p.strip_prefix("CN=") {
                        out.push_str(cn.trim_matches('"'));
                        out.push('\n');
                    }
                }
            }
            _ => {}
        }
    }
    out
}

/// Unescape iCalendar TEXT escapes.
///
/// Inputs: an escaped value. Returns the unescaped value.
fn unescape_ics(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    let mut chars = value.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some('n' | 'N') => out.push('\n'),
            Some(other) => out.push(other),
            None => {}
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalize_collapses() {
        assert_eq!(normalize("  a \t b \r\n\r\n\n\n c  \n"), "a b\n\nc");
        assert_eq!(normalize(" \n "), "");
    }

    #[test]
    fn truncate_is_char_safe() {
        assert_eq!(truncate_chars("жжжж".into(), 2), "жж");
        assert_eq!(truncate_chars("ab".into(), 5), "ab");
    }

    #[test]
    fn latin1_fallback() {
        assert_eq!(decode_bytes(b"Caf\xe9 au lait"), "Café au lait");
    }

    #[test]
    fn utf16_bom() {
        let mut b = vec![0xFF, 0xFE];
        b.extend("Привет".encode_utf16().flat_map(u16::to_le_bytes));
        assert_eq!(decode_bytes(&b), "Привет");
    }
}
