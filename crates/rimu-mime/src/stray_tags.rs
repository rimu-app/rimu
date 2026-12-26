//! HTML tags inside a plain-text part.
//!
//! Newsletters whose plain text is made from their HTML by a machine, and
//! notices written in Markdown, leave tags among the words: a
//! `<link rel=stylesheet …>` before the first one, a `<br>` for a line
//! break, a `<details>` around a list. A list preview is better without
//! them. Text also has angle brackets of its own (`<anna@example.com>`,
//! `<https://example.com>`, `a < b`, `List<string>`), and people write
//! about tags; both must stay.

use std::borrow::Cow;
use std::collections::{HashMap, HashSet};
use std::ops::Range;

/// Elements that run on within a line: their tags leave no gap.
const INLINE: [&str; 28] = [
    "a", "abbr", "b", "bdi", "bdo", "big", "cite", "code", "del", "em", "font", "i", "ins", "kbd", "label", "mark",
    "q", "s", "samp", "small", "span", "strike", "strong", "sub", "sup", "tt", "u", "wbr",
];

/// Elements that stand apart from the text around them: their tags become
/// a space.
const APART: [&str; 58] = [
    "address",
    "article",
    "aside",
    "blockquote",
    "body",
    "br",
    "button",
    "caption",
    "center",
    "col",
    "colgroup",
    "dd",
    "details",
    "div",
    "dl",
    "dt",
    "figcaption",
    "figure",
    "footer",
    "form",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "head",
    "header",
    "hr",
    "html",
    "iframe",
    "img",
    "input",
    "li",
    "link",
    "main",
    "meta",
    "nav",
    "noscript",
    "o:p",
    "ol",
    "p",
    "picture",
    "pre",
    "script",
    "section",
    "source",
    "style",
    "summary",
    "table",
    "tbody",
    "td",
    "tfoot",
    "th",
    "thead",
    "title",
    "tr",
    "ul",
];

/// Elements whose content is not text to read.
const UNREAD: [&str; 5] = ["head", "noscript", "script", "style", "title"];

/// Elements that are never closed, so a bare tag of theirs is markup.
const BREAKS: [&str; 2] = ["br", "hr"];

/// What stands between two angle brackets in a text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    /// The start of an element; whether it has attributes.
    Opening { attributes: bool },
    /// The end of an element.
    Closing,
    /// A comment (`<!-- … -->`) or a document type.
    Declaration,
}

/// One tag of a text.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Tag {
    /// Its bytes in the text, brackets included.
    range: Range<usize>,
    /// The element's name in lower case; empty for a [`Kind::Declaration`].
    name: &'static str,
    /// What it is.
    kind: Kind,
}

/// The HTML element a word names.
///
/// Input: the word, in any letter case. Returns the name as the tables
/// here have it, or `None` when HTML has no such element.
fn element(word: &str) -> Option<&'static str> {
    INLINE.iter().chain(&APART).copied().find(|name| name.eq_ignore_ascii_case(word))
}

/// Read the name of an HTML element behind a `<`.
///
/// Inputs: the text and the offset of the `<`. Returns the name, the offset
/// behind it and whether a `/` is before it, or `None` when no element's name
/// stands there.
fn name_at(text: &str, start: usize) -> Option<(&'static str, usize, bool)> {
    let is_closing = text[start + 1..].starts_with('/');
    let from = start + 1 + usize::from(is_closing);
    let length = text[from..].bytes().take_while(|byte| byte.is_ascii_alphanumeric() || *byte == b':').count();
    element(&text[from..from + length]).map(|name| (name, from + length, is_closing))
}

/// Find where a tag ends.
///
/// Inputs: the text and the offset behind the element's name. A `>` or `<`
/// inside a quoted attribute value does not end the tag, unless the quote is
/// never closed. A tag never holds the start of another one, quoted or not,
/// so no byte is looked at for two tags. Returns the offset of the closing
/// `>`, or `None` when there is none.
fn tag_end(text: &str, from: usize) -> Option<usize> {
    let mut quote: Option<u8> = None;
    let mut first = None;
    let mut before = b' ';
    for (at, &byte) in text.as_bytes().iter().enumerate().skip(from) {
        match (quote, byte) {
            (None, b'<') => break,
            (Some(_), b'<') if text[at + 1..].starts_with('!') || name_at(text, at).is_some() => break,
            (None, b'>') => return Some(at),
            (Some(_), b'>') => first = first.or(Some(at)),
            (Some(open), _) if open == byte => quote = None,
            (None, b'"' | b'\'') if before == b'=' => quote = Some(byte),
            (Some(_) | None, _) => {}
        }
        if !byte.is_ascii_whitespace() {
            before = byte;
        }
    }
    first
}

/// Read the tag at an offset.
///
/// Inputs: the text and the offset of a `<`. Returns the tag, or `None`
/// when what follows is not a comment, a document type or a tag of an HTML
/// element: an address, a link, a comparison, a type parameter, or a name
/// followed by words that are no attributes (of those without a value only
/// the `open` of `<details open>` is known).
fn tag_at(text: &str, start: usize) -> Option<Tag> {
    let rest = &text[start + 1..];
    if rest.starts_with("!--") {
        let end = start + 4 + text[start + 4..].find("-->")? + 3;
        return Some(Tag { range: start..end, name: "", kind: Kind::Declaration });
    }
    if rest.get(..8).is_some_and(|head| head.eq_ignore_ascii_case("!doctype")) {
        let end = tag_end(text, start + 9)? + 1;
        return Some(Tag { range: start..end, name: "", kind: Kind::Declaration });
    }
    let (name, name_end, is_closing) = name_at(text, start)?;
    let end = tag_end(text, name_end)?;
    let inside = &text[name_end..end];
    if !inside.is_empty() && !inside.starts_with(|ch: char| ch == '/' || ch.is_ascii_whitespace()) {
        return None;
    }
    let inside = inside.trim_matches(|ch: char| ch == '/' || ch.is_ascii_whitespace());
    let attributes = inside.contains('=') || inside.eq_ignore_ascii_case("open");
    if !inside.is_empty() && !attributes {
        return None;
    }
    let kind = if is_closing { Kind::Closing } else { Kind::Opening { attributes } };
    Some(Tag { range: start..end + 1, name, kind })
}

/// Find the end of a piece of code set in backquotes, as Markdown has it.
///
/// Inputs: the text and the offset of its first backquote. One or two
/// backquotes are closed by as many on the same line, three or more by
/// three or more anywhere below. Returns the offset behind the closing
/// ones, or behind the opening ones when they are not closed.
fn code_end(text: &str, start: usize) -> usize {
    let run = |at: usize| text[at..].bytes().take_while(|&byte| byte == b'`').count();
    let opened = run(start);
    let from = start + opened;
    let block = opened >= 3;
    let mut at = from;
    while let Some(next) = text[at..].find(['`', '\n']) {
        at += next;
        if text.as_bytes()[at] == b'\n' {
            if !block {
                break;
            }
            at += 1;
            continue;
        }
        let length = run(at);
        at += length;
        if length == opened || (block && length >= 3) {
            return at;
        }
    }
    from
}

/// Every tag of a text, in order.
///
/// Input: the text. Quoted reply lines (starting with `>`) and code set in
/// backquotes are passed over: the first are never part of a preview, and
/// in the second a tag is what the author writes about.
fn tags_of(text: &str) -> Vec<Tag> {
    let mut tags = Vec::new();
    // Once no comment ends below, none is looked for again.
    let last_comment_end = text.rfind("-->").unwrap_or(0);
    let mut at = 0;
    let mut line_start = true;
    while at < text.len() {
        if line_start && text[at..].trim_start_matches([' ', '\t']).starts_with('>') {
            at = text[at..].find('\n').map_or(text.len(), |end| at + end + 1);
            continue;
        }
        line_start = false;
        let Some(next) = text[at..].find(['<', '`', '\n']) else { break };
        at += next;
        match text.as_bytes()[at] {
            b'\n' => {
                line_start = true;
                at += 1;
            }
            b'`' => at = code_end(text, at),
            _ if text[at..].starts_with("<!--") && at > last_comment_end => at += 1,
            _ => match tag_at(text, at) {
                Some(tag) => {
                    at = tag.range.end;
                    tags.push(tag);
                }
                None => at += 1,
            },
        }
    }
    tags
}

/// Whether a tag stands where a word of a sentence would.
///
/// Inputs: the text and the tag. Returns true when text comes before it on
/// its line and white space, a full stop or the like right after it, as in
/// "Put <html> first" and unlike "<p> Dear Anna" or "a <b>bold</b> step".
fn stands_as_a_word(text: &str, tag: &Tag) -> bool {
    let before = text[..tag.range.start].trim_end_matches([' ', '\t']);
    let after = text[tag.range.end..].chars().next();
    !(before.is_empty() || before.ends_with(['\n', '>']))
        && after.is_none_or(|ch| ch.is_whitespace() || matches!(ch, '.' | ',' | ';' | ':' | '!' | '?' | ')'))
}

/// Whether the tags of a text are its markup, not words of its author.
///
/// Inputs: the text and its tags. One tag that only markup has is enough:
/// one with attributes, a line break or rule, a comment, or an element that
/// is both opened and closed around its content. "Start with <html> and end
/// with </html>" has none of them.
fn are_markup(text: &str, tags: &[Tag]) -> bool {
    let mut open: HashSet<&str> = HashSet::new();
    tags.iter().any(|tag| match tag.kind {
        Kind::Declaration => true,
        Kind::Opening { attributes } => {
            if !stands_as_a_word(text, tag) {
                open.insert(tag.name);
            }
            attributes || BREAKS.contains(&tag.name)
        }
        Kind::Closing => open.contains(tag.name) || BREAKS.contains(&tag.name),
    })
}

/// A plain text without the HTML tags left in it.
///
/// Input: the text of a `text/plain` part. When its tags are markup
/// ([`are_markup`]), every tag of an HTML element and every comment goes,
/// and so does what stands inside a style, a script or a title; a tag that
/// parts two pieces of text leaves a space. Everything else in angle
/// brackets, quoted reply lines and code in backquotes stay as written.
/// Returns the text, borrowed when nothing changed. Takes time linear in
/// the length of the text.
pub(crate) fn without_stray_tags(text: &str) -> Cow<'_, str> {
    let tags = tags_of(text);
    if !are_markup(text, &tags) {
        return Cow::Borrowed(text);
    }
    let last_closing: HashMap<&str, usize> =
        tags.iter().enumerate().filter(|(_, tag)| tag.kind == Kind::Closing).map(|(n, tag)| (tag.name, n)).collect();
    let mut out = String::with_capacity(text.len());
    let mut kept_from = 0;
    let mut n = 0;
    while let Some(tag) = tags.get(n) {
        out.push_str(&text[kept_from..tag.range.start]);
        if !INLINE.contains(&tag.name) {
            out.push(' ');
        }
        let unread = matches!(tag.kind, Kind::Opening { .. })
            && UNREAD.contains(&tag.name)
            && last_closing.get(tag.name).is_some_and(|&last| last > n);
        if unread {
            n += tags[n..].iter().take_while(|other| other.kind != Kind::Closing || other.name != tag.name).count();
        }
        kept_from = tags[n].range.end;
        n += 1;
    }
    out.push_str(&text[kept_from..]);
    Cow::Owned(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The text without its tags, white space collapsed.
    fn cleaned(text: &str) -> String {
        without_stray_tags(text).split_whitespace().collect::<Vec<_>>().join(" ")
    }

    #[test]
    fn tags_left_by_a_newsletter_go() {
        for (text, expected) in [
            (
                "<link rel=stylesheet href=https://cdn.example.com/font-face.css>\nThe Weekly\nhttps://example.com/a",
                "The Weekly https://example.com/a",
            ),
            ("Dear Anna,<br>your parcel<BR/>is here.<br />Bye", "Dear Anna, your parcel is here. Bye"),
            ("<style type=\"text/css\">p > a { color: red }</style><p>Hello</p>", "Hello"),
            ("<p>One</p><p>Two", "One Two"),
            ("See <a\n href=\"https://example.com/?a>b\"\n>the page</a>.", "See the page."),
            ("A <b>bold</b>er step", "A bolder step"),
            ("<!-- id: 5 -->\nDone <!--[if mso]><p>x</p><![endif]-->now", "Done now"),
            ("<!DOCTYPE html PUBLIC \"-//W3C\">Hi", "Hi"),
            ("<img src='x.png' alt='A logo'>Hi", "Hi"),
            ("<img src='comparison.png' alt='x < y'>Today's maths roundup", "Today's maths roundup"),
            ("<img alt=\"I <3 a<c and c>a\" src=x>Hi", "Hi"),
            ("Hi <a href=\"https://example.com>there", "Hi there"),
            ("Dear Anna,</br>hello", "Dear Anna, hello"),
            ("Files <details open>\n<summary>More</summary>\n\nText", "Files More Text"),
            ("<details> <summary>More</summary>\n\nText</details>", "More Text"),
        ] {
            assert_eq!(cleaned(text), expected, "{text:?}");
        }
    }

    #[test]
    fn angle_brackets_of_the_text_stay() {
        for text in [
            "",
            "Write to Anna <anna@example.com> or <b@example.com>",
            "See <https://example.com/a?b=c> and <mailto:a@example.com>",
            "1 < 2 and 3 > 2, a<b && c>d, x <b and c> y",
            "List<string> and Map<String, List<i>>",
            "Put <html> first, then the <title>",
            "Start the page with <html> and end it with </html>.",
            "Run it with <name> and <path/to/file>",
            "I <3 you",
            "An open <a href=\"x",
            "<!-- never closed",
            "Use `<br>` or ``<p class=\"x\">a</p>`` here",
            "```\n<div class=\"x\">\n</div>\n```",
            "> <p class=\"x\">quoted</p>\n  > <br>",
            "<",
            "`",
            "</",
        ] {
            assert!(matches!(without_stray_tags(text), Cow::Borrowed(_)), "{text:?}");
        }
    }

    #[test]
    fn marked_up_text_keeps_its_other_angle_brackets() {
        let text = "<p>Write to <anna@example.com>, not `<br>`: 1 < 2</p>";
        assert_eq!(cleaned(text), "Write to <anna@example.com>, not `<br>`: 1 < 2");
    }

    #[test]
    fn a_quoted_line_stays_a_quoted_line() {
        let text = "Yes<br>\n> <a\n> href=\"x\">old</a>\nBye";
        assert_eq!(without_stray_tags(text), "Yes \n> <a\n> href=\"x\">old</a>\nBye");
    }

    #[test]
    fn hostile_text_takes_linear_time() {
        let started = std::time::Instant::now();
        for piece in ["<", "<a ", "<a b=\"", "<a \" =\"", "<a b=\"<x", "<!--", "<style>", "<style a=b>", "`", "``` ` ", "<p>`", "</p>", "\n>"] {
            let text = piece.repeat(256 * 1024 / piece.len());
            let _ = without_stray_tags(&text);
            let _ = without_stray_tags(&format!("{text}--></style><br>"));
        }
        // Quadratic time would be many minutes; the margin is for a machine busy with other builds.
        assert!(started.elapsed() < std::time::Duration::from_secs(60), "took {:?}", started.elapsed());
    }
}
