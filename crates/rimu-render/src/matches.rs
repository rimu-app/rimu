//! Marking search matches in a rendered body.
//!
//! The renderer does not know how words are searched; the caller passes a
//! [`MatchFinder`] that says which parts of a piece of plain text matched.
//! Each match is wrapped in `<mark class="rimu-match">`, which the base
//! stylesheet draws as a background behind the unchanged text.
//!
//! Like [`crate::images`], this works on the sanitizer's output (serializer
//! HTML: text is escaped, attribute values are double-quoted, only `<style>`
//! holds raw text), so a small scanner is enough. A word split across tags
//! (`in<b>voice</b>`) is not matched.

use std::ops::Range;

use crate::document::escape_html;
use crate::images::tag_end;

/// Finds the search matches in a piece of plain text.
///
/// Input: text without markup. Output: the byte ranges of the matches, in
/// order, not overlapping, on character boundaries. Ranges that break those
/// rules are skipped.
pub type MatchFinder<'a> = dyn Fn(&str) -> Vec<Range<usize>> + 'a;

/// The opening tag of a marked match.
const MARK_OPEN: &str = "<mark class=\"rimu-match\">";

/// The class of a marked match.
pub(crate) const MARK_CLASS: &str = "rimu-match";
/// The closing tag of a marked match.
const MARK_CLOSE: &str = "</mark>";

/// Wraps the matches in the text of a sanitized body.
///
/// Inputs: the sanitizer's output and the finder. Tags, comments and the
/// text of `<style>` are copied unchanged; character references (`&amp;`)
/// separate words and are never matched. Returns the body with each match
/// inside `<mark class="rimu-match">`.
pub(crate) fn mark_body(body: &str, find: &MatchFinder<'_>) -> String {
    let lower = body.to_ascii_lowercase();
    let mut out = String::with_capacity(body.len() + body.len() / 16);
    let mut cursor = 0;
    while cursor < body.len() {
        let Some(offset) = body[cursor..].find('<') else {
            mark_escaped_text(&body[cursor..], find, &mut out);
            break;
        };
        let start = cursor + offset;
        mark_escaped_text(&body[cursor..start], find, &mut out);
        let end = if lower[start..].starts_with("<style") {
            let open_end = tag_end(body, start);
            let close = lower[open_end..].find("</style").map_or(body.len(), |i| open_end + i);
            tag_end(body, close)
        } else if body[start..].starts_with("<!--") {
            body[start..].find("-->").map_or(body.len(), |i| start + i + 3)
        } else {
            tag_end(body, start)
        };
        out.push_str(&body[start..end]);
        cursor = end;
    }
    out
}

/// Marks the matches in escaped text (no tags), appending to `out`.
///
/// The text is cut at character references; each piece between them is plain
/// text for the finder, and is copied as it was (already escaped).
fn mark_escaped_text(text: &str, find: &MatchFinder<'_>, out: &mut String) {
    let mut rest = text;
    while let Some(amp) = rest.find('&') {
        mark_piece(&rest[..amp], find, out, false);
        let tail = &rest[amp..];
        // A reference is `&`, up to 32 name characters, `;`. Anything else is a bare `&`.
        let end = tail[1..]
            .char_indices()
            .take(33)
            .find(|(_, c)| !(c.is_ascii_alphanumeric() || *c == '#'))
            .filter(|(_, c)| *c == ';')
            .map_or(1, |(i, _)| i + 2);
        out.push_str(&tail[..end]);
        rest = &tail[end..];
    }
    mark_piece(rest, find, out, false);
}

/// Appends `piece` to `out` with its matches wrapped; with `escape`, the
/// piece is raw text and is escaped on the way.
fn mark_piece(piece: &str, find: &MatchFinder<'_>, out: &mut String, escape: bool) {
    let push = |text: &str, out: &mut String| {
        if escape {
            out.push_str(&escape_html(text));
        } else {
            out.push_str(text);
        }
    };
    if piece.is_empty() {
        return;
    }
    let mut cursor = 0;
    for range in find(piece) {
        let valid = range.start >= cursor
            && range.start < range.end
            && range.end <= piece.len()
            && piece.is_char_boundary(range.start)
            && piece.is_char_boundary(range.end);
        if !valid {
            continue;
        }
        push(&piece[cursor..range.start], out);
        out.push_str(MARK_OPEN);
        push(&piece[range.clone()], out);
        out.push_str(MARK_CLOSE);
        cursor = range.end;
    }
    push(&piece[cursor..], out);
}

/// Escapes plain text for HTML with its matches wrapped.
///
/// Inputs: raw text and the finder. Returns escaped HTML text with each
/// match inside `<mark class="rimu-match">`.
pub(crate) fn mark_plain_text(text: &str, find: &MatchFinder<'_>) -> String {
    let mut out = String::with_capacity(text.len() + text.len() / 16);
    mark_piece(text, find, &mut out, true);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A finder that matches every occurrence of `word`, ignoring ASCII case.
    fn finder(word: &'static str) -> impl Fn(&str) -> Vec<Range<usize>> {
        move |text: &str| {
            let lower = text.to_ascii_lowercase();
            lower.match_indices(word).map(|(i, m)| i..i + m.len()).collect()
        }
    }

    #[test]
    fn marks_text_and_leaves_tags_attributes_and_styles() {
        let body = "<style>.amp{color:red}</style><p title=\"amp > amp\">Amp &amp; <b>amp</b>lifier</p><!-- amp -->";
        let marked = mark_body(body, &finder("amp"));
        assert_eq!(
            marked,
            "<style>.amp{color:red}</style><p title=\"amp > amp\"><mark class=\"rimu-match\">Amp</mark> &amp; \
             <b><mark class=\"rimu-match\">amp</mark></b>lifier</p><!-- amp -->"
        );
    }

    #[test]
    fn character_references_are_never_matched() {
        assert_eq!(
            mark_body("a&nbsp;&lt;nbsp&gt; & lt", &finder("nbsp")),
            "a&nbsp;&lt;<mark class=\"rimu-match\">nbsp</mark>&gt; & lt"
        );
    }

    #[test]
    fn plain_text_is_escaped_around_marks() {
        assert_eq!(
            mark_plain_text("<b> & b's", &finder("b")),
            "&lt;<mark class=\"rimu-match\">b</mark>&gt; &amp; <mark class=\"rimu-match\">b</mark>&#39;s"
        );
    }

    #[test]
    fn bad_ranges_are_skipped() {
        let reversed = Range { start: 2, end: 1 };
        let bad = move |_: &str| vec![reversed.clone(), 0..2, 1..3, 3..99, 4..5];
        assert_eq!(
            mark_body("abcdef", &bad),
            "<mark class=\"rimu-match\">ab</mark>cd<mark class=\"rimu-match\">e</mark>f"
        );
        let split = |_: &str| vec![Range { start: 1, end: 2 }];
        assert_eq!(mark_body("ёж", &split), "ёж");
    }

    #[test]
    fn unterminated_markup_does_not_panic() {
        for body in ["<p", "<style>x", "<!-- x", "x &", "&#", "&;", "<"] {
            let _ = mark_body(body, &finder("x"));
        }
    }
}
