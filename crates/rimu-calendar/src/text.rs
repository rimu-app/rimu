//! Text values: unescaping, cleaning for display, and quoting parameter
//! values for output.

/// Undo the escapes of an RFC 5545 TEXT value.
///
/// `\n` and `\N` become a line feed; `\,`, `\;` and `\\` become the
/// character. Any other backslash pair is read leniently as the second
/// character (Outlook writes `\:`). Returns the plain text.
pub(crate) fn unescape(value: &str) -> String {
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

/// Whether `c` is an invisible formatting character that is removed from
/// shown text: bidi embeddings, overrides and isolates, marks, zero-width
/// space, word joiner and invisible operators, the byte-order mark, soft
/// hyphen, interlinear annotation marks and Unicode tag characters.
///
/// Zero-width non-joiner (U+200C) and joiner (U+200D) are kept on purpose:
/// Persian and Indic scripts need the first and emoji sequences the second,
/// and neither reorders or hides text.
pub(crate) fn is_invisible_format(c: char) -> bool {
    matches!(
        c,
        '\u{00AD}'
            | '\u{061C}'
            | '\u{180E}'
            | '\u{200B}'
            | '\u{200E}'
            | '\u{200F}'
            | '\u{202A}'..='\u{202E}'
            | '\u{2060}'..='\u{206F}'
            | '\u{FEFF}'
            | '\u{FFF9}'..='\u{FFFB}'
            | '\u{E0000}'..='\u{E007F}'
    )
}

/// Clean text for display and cap its length.
///
/// `text` is already unescaped. Line breaks, tabs and the Unicode line and
/// paragraph separators become spaces; other control characters and the
/// characters of [`is_invisible_format`] are removed; runs of white space
/// collapse to one space and the ends are trimmed. `max_chars` is the most
/// characters kept (extra ones are cut off). Returns the cleaned text,
/// possibly empty.
pub(crate) fn clean(text: &str, max_chars: usize) -> String {
    let mut out = String::with_capacity(text.len().min(max_chars * 4));
    let mut count = 0;
    let mut pending_space = false;
    for c in text.chars() {
        let c = match c {
            '\n' | '\r' | '\t' | '\u{2028}' | '\u{2029}' => ' ',
            c if c.is_control() || is_invisible_format(c) => continue,
            c => c,
        };
        if c.is_whitespace() {
            pending_space = count > 0;
            continue;
        }
        if pending_space {
            if count + 1 >= max_chars {
                break;
            }
            out.push(' ');
            count += 1;
            pending_space = false;
        }
        if count >= max_chars {
            break;
        }
        out.push(c);
        count += 1;
    }
    out
}

/// Clean a text value and return it only when something is left.
///
/// `value` is the raw (escaped) value; `max_chars` as for [`clean`].
/// Returns `None` when the cleaned text is empty.
pub(crate) fn clean_value(value: &str, max_chars: usize) -> Option<String> {
    let cleaned = clean(&unescape(value), max_chars);
    (!cleaned.is_empty()).then_some(cleaned)
}

/// Quote a parameter value for output.
///
/// `value` must already be clean (no control characters). Double quotes and
/// carets are caret-encoded (RFC 6868) and the result is wrapped in double
/// quotes, so `;`, `:` and `,` inside it are safe. Returns the quoted value.
pub(crate) fn quote_param(value: &str) -> String {
    let mut out = String::with_capacity(value.len() + 2);
    out.push('"');
    for c in value.chars() {
        match c {
            '^' => out.push_str("^^"),
            '"' => out.push_str("^'"),
            '\n' => out.push_str("^n"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn caps_on_character_boundaries() {
        assert_eq!(clean("ééééé", 3), "ééé");
        assert_eq!(clean("ab cd", 3), "ab");
        assert_eq!(clean("  a   b  ", 10), "a b");
    }

    #[test]
    fn unescapes() {
        assert_eq!(unescape(r"a\,b\;c\\d\ne\:f\"), "a,b;c\\d\ne:f");
    }

    #[test]
    fn quotes() {
        assert_eq!(quote_param("a \"b\" ^c"), "\"a ^'b^' ^^c\"");
    }
}
