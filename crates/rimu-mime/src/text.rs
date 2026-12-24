//! Small text helpers shared by the parser.

use std::borrow::Cow;

use rimu_extract::decode_entities;

/// Truncate `s` to at most `max` characters, on a char boundary.
///
/// Inputs: the string to shorten in place and the character budget. Returns
/// nothing.
pub(crate) fn truncate_chars(s: &mut String, max: usize) {
    if let Some((idx, _)) = s.char_indices().nth(max) {
        s.truncate(idx);
    }
}

/// Whether `ch` is an invisible filler that never belongs in a preview.
///
/// Input: one character. Returns true for soft hyphens, zero-width spaces,
/// the combining grapheme joiner, word joiners, byte-order marks, Hangul
/// fillers and the blank Braille pattern, which newsletters use to pad the
/// hidden "preheader" line at the top of a message.
fn is_filler(ch: char) -> bool {
    matches!(
        ch,
        '\u{AD}' | '\u{34F}' | '\u{115F}' | '\u{1160}' | '\u{180E}' | '\u{200B}' | '\u{2060}'
            ..='\u{2064}' | '\u{2800}' | '\u{3164}' | '\u{FEFF}' | '\u{FFA0}'
    )
}

/// Whether `ch` is an invisible joiner or direction mark.
///
/// Input: one character. Returns true for the zero-width joiner and
/// non-joiner and the left-to-right and right-to-left marks. Inside a word
/// they shape Persian, Indic and emoji text, so a preview keeps them there
/// and drops them only at a word's edges, where they are padding.
fn is_joiner(ch: char) -> bool {
    matches!(ch, '\u{200C}'..='\u{200F}')
}

/// A person's or file's name without the characters that make it look like
/// another name.
///
/// Input: the decoded name. Control characters and the characters that
/// force a direction on the text after them (embeddings, overrides and
/// isolates) are dropped: with them `invoice<RLO>fdp.exe` reads
/// "invoiceexe.pdf". The marks and joiners that words in Arabic, Hebrew,
/// Persian and emoji are written with stay. Returns the trimmed name, or
/// `None` when nothing is left.
pub(crate) fn honest_name(name: &str) -> Option<String> {
    let kept: String = name
        .chars()
        .filter(|ch| !ch.is_control() && !matches!(ch, '\u{202A}'..='\u{202E}' | '\u{2066}'..='\u{2069}'))
        .collect();
    let trimmed = kept.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

/// How an HTML document starts, in lower case.
const HTML_OPENINGS: [&str; 2] = ["<!doctype html", "<html"];

/// Whether a plain-text body is really an HTML document.
///
/// Some senders put their HTML in the `text/plain` part. Input: the body.
/// Returns true when it starts, after white space and invisible padding
/// (a byte-order mark, say), with `<!doctype html` or `<html` in any
/// letter case, followed by `>` or white space. Text that only mentions a
/// tag further on is not a document, and neither is one that starts with a
/// longer name (`<htmlish>`).
pub(crate) fn is_html_document(text: &str) -> bool {
    let start = text.trim_start_matches(|ch: char| ch.is_whitespace() || is_filler(ch) || is_joiner(ch)).as_bytes();
    HTML_OPENINGS.iter().any(|opening| {
        start.get(..opening.len()).is_some_and(|head| head.eq_ignore_ascii_case(opening.as_bytes()))
            && start.get(opening.len()).is_some_and(|&next| next == b'>' || next.is_ascii_whitespace())
    })
}

/// Replace character references that stand for blank or invisible characters.
///
/// Input: one line of body text. Plain-text parts of some newsletters carry
/// the HTML padding verbatim (`&zwnj;`, `&nbsp;`, `&#847;`); those references
/// become the characters they name so the preview can drop them. Any other
/// reference (`&amp;`) is kept as written, because in plain text it is what
/// the author typed. Returns the line, borrowed when nothing changed.
fn decode_blank_references(line: &str) -> Cow<'_, str> {
    if !line.contains('&') {
        return Cow::Borrowed(line);
    }
    let mut out = String::with_capacity(line.len());
    let mut rest = line;
    while let Some(pos) = rest.find('&') {
        out.push_str(&rest[..pos]);
        rest = &rest[pos..];
        let blank = rest.as_bytes()[1..].iter().take(11).position(|&b| b == b';').and_then(|n| {
            let decoded = decode_entities(&rest[..n + 2]);
            let mut chars = decoded.chars();
            match (chars.next(), chars.next()) {
                (Some(ch), None) if ch.is_whitespace() || is_filler(ch) || is_joiner(ch) => Some((ch, n + 2)),
                (Some(_), Some(_)) | (Some(_), None) | (None, _) => None,
            }
        });
        match blank {
            Some((ch, used)) => {
                out.push(ch);
                rest = &rest[used..];
            }
            None => {
                out.push('&');
                rest = &rest[1..];
            }
        }
    }
    out.push_str(rest);
    Cow::Owned(out)
}

/// Build a one-line preview of a body.
///
/// Inputs: the plain-text body and the maximum number of characters.
/// Whitespace runs collapse to single spaces, quoted reply lines (starting
/// with `>`) are skipped, and invisible padding is dropped: filler characters
/// anywhere, joiners and direction marks at the edges of a word, and
/// references to either written out as text (`&zwnj;`). Returns the preview,
/// possibly empty.
pub(crate) fn preview_of(body: &str, max: usize) -> String {
    let mut out = String::new();
    let mut count = 0;
    'lines: for line in body.lines() {
        if line.trim_start().starts_with('>') {
            continue;
        }
        let line = decode_blank_references(line);
        for word in line.split_whitespace() {
            let word: Cow<'_, str> =
                if word.contains(is_filler) { word.replace(is_filler, "").into() } else { word.into() };
            let word = word.trim_matches(is_joiner);
            if word.is_empty() {
                continue;
            }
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
    fn an_html_document_is_told_by_how_it_starts() {
        for document in [
            "<html>x",
            "<HTML lang=\"en\">x",
            "<html\nlang=\"en\">x",
            "<!DOCTYPE html>x",
            "<!doctype HTML PUBLIC \"-//W3C//DTD HTML 4.01//EN\">x",
            "\r\n\r\n  <html>x",
            "\u{FEFF}<html>x",
            "\u{200B}\u{A0}\u{200C}\n<html>x",
        ] {
            assert!(is_html_document(document), "{document:?}");
        }
        for text in [
            "",
            "<html",
            "<htmlish>x",
            "<!doctype htmlish>x",
            "<!doctype xml>x",
            "<p>x</p>",
            "Put <html> first",
            "> <html>",
            "<htmл>x",
        ] {
            assert!(!is_html_document(text), "{text:?}");
        }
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

    #[test]
    fn preview_drops_preheader_padding() {
        let padded = "Your transaction alert \u{200C} \u{200C}\u{A0}\u{34F} \u{200C}\u{FEFF}\u{AD}\nDear customer";
        assert_eq!(preview_of(padded, 100), "Your transaction alert Dear customer");
        assert_eq!(preview_of("\u{200C} \u{200C} \u{200C}", 100), "");
    }

    #[test]
    fn preview_drops_padding_written_as_references() {
        let body = "&zwnj; &zwnj; &nbsp;&#847; &#x200C;&zwnj;\nDear customer, R&D spent &amp; saved";
        assert_eq!(preview_of(body, 100), "Dear customer, R&D spent &amp; saved");
    }

    #[test]
    fn preview_keeps_joiners_inside_words_and_does_not_count_padding() {
        assert_eq!(preview_of("می\u{200C}خواهم \u{200C}", 100), "می\u{200C}خواهم");
        assert_eq!(preview_of("soft\u{AD}hyphen", 100), "softhyphen");
        assert_eq!(preview_of("\u{200C} \u{200C} \u{200C} abcdef", 3), "abc");
    }
}
