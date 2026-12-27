//! HTML tags inside a plain-text part.
//!
//! Newsletters whose plain text is made from their HTML by a machine, and
//! notices written in Markdown, leave tags among the words: a
//! `<link rel=stylesheet …>` before the first one, a `<br>` for a line
//! break, a `<details>` around a list. A list preview is better without
//! them. Text also has angle brackets of its own (`<anna@example.com>`,
//! `<https://example.com>`, `a < b`, `List<string>`), and people write
//! about tags; both must stay.
//!
//! The rule: tags go only from a text in which one of them can be nothing but
//! markup: it has attributes, breaks the line, is a comment, or is one of a
//! pair that touches the text it is around. Even there a tag that stands in
//! its sentence like a word, with a space before it and a space or a full stop
//! behind it, stays, unless its partner does not stand like that.

use std::borrow::Cow;
use std::collections::HashMap;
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

/// Attributes that stand without a value.
const VALUELESS: [&str; 31] = [
    "allowfullscreen",
    "async",
    "autofocus",
    "autoplay",
    "checked",
    "compact",
    "controls",
    "declare",
    "default",
    "defer",
    "disabled",
    "formnovalidate",
    "hidden",
    "inert",
    "ismap",
    "itemscope",
    "loop",
    "multiple",
    "muted",
    "nohref",
    "nomodule",
    "noresize",
    "noshade",
    "novalidate",
    "nowrap",
    "open",
    "playsinline",
    "readonly",
    "required",
    "reversed",
    "selected",
];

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
    /// Whether it stands in its sentence like a word ([`find_words`]).
    is_word: bool,
    /// For a start tag, which tag of the text ends the element.
    closed_by: Option<usize>,
}

impl Tag {
    /// A tag that was not looked at in its text yet.
    fn new(range: Range<usize>, name: &'static str, kind: Kind) -> Self {
        Self { range, name, kind, is_word: false, closed_by: None }
    }

    /// Whether the tag can be nothing but markup, wherever it stands.
    fn is_plain_markup(&self) -> bool {
        match self.kind {
            Kind::Declaration => true,
            Kind::Opening { attributes } => attributes || BREAKS.contains(&self.name),
            Kind::Closing => BREAKS.contains(&self.name),
        }
    }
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

/// Where a tag ends when the quote at an offset closes one of its attribute
/// values, by that offset and whether a value up to there holds the start of
/// another tag; `None` when it does not end.
///
/// Kept for a whole text, so that no stretch behind a quote is read again for
/// another tag: a value may hold the start of one.
type EndsBehindQuotes = HashMap<(usize, bool), Option<usize>>;

/// Whether the text behind a quote goes on as a tag does behind a value.
///
/// Input: the text right behind the quote. Up to the end of the tag or the
/// next quoted value there may only be attributes, each with white space
/// before it: `name=value`, or one of [`VALUELESS`]; a `/` may stand among
/// them. Returns false for the words of a sentence.
fn goes_on_as_a_tag(text: &str) -> bool {
    let mut rest = text;
    loop {
        let next = rest.trim_start();
        if next.starts_with('>') {
            return true;
        }
        let word = next.split(|ch: char| ch == '>' || ch.is_whitespace()).next().unwrap_or("");
        let name = word.trim_end_matches('/');
        let is_apart = next.len() < rest.len();
        if word.is_empty() || !(name.is_empty() || is_apart) {
            return false;
        }
        match name.split_once('=') {
            Some((_, value)) if value.starts_with(['"', '\'']) => return true,
            Some(_) => {}
            None if name.is_empty() || VALUELESS.iter().any(|known| known.eq_ignore_ascii_case(name)) => {}
            None => return false,
        }
        rest = &next[word.len()..];
    }
}

/// Find where a tag ends.
///
/// Inputs: the text, the offset behind the element's name and what was found
/// for the tags before. A `>` or `<` inside a quoted attribute value does not
/// end the tag, unless the quote is never closed. From the first value on
/// that holds the start of another tag, only attributes may follow a value
/// ([`goes_on_as_a_tag`]), up to a `>`; if something else does, the first `>`
/// before that start ends this one. Returns the offset of the closing `>`, or
/// `None` when there is none.
fn tag_end(text: &str, from: usize, ends: &mut EndsBehindQuotes) -> Option<usize> {
    let mut quote: Option<u8> = None;
    let mut first = None;
    let mut holds_tag = false;
    let mut closed = Vec::new();
    let mut end = None;
    let mut before = b' ';
    for (at, &byte) in text.as_bytes().iter().enumerate().skip(from) {
        match (quote, byte) {
            (None, b'<') => break,
            (Some(_), b'<') if text[at + 1..].starts_with('!') || name_at(text, at).is_some() => holds_tag = true,
            (None, b'>') => {
                end = Some(at);
                break;
            }
            (Some(_), b'>') if !holds_tag => first = first.or(Some(at)),
            (Some(open), _) if open == byte => {
                if let Some(&known) = ends.get(&(at, holds_tag)) {
                    end = known;
                    break;
                }
                closed.push((at, holds_tag));
                if holds_tag && !goes_on_as_a_tag(&text[at + 1..]) {
                    break;
                }
                quote = None;
            }
            (None, b'"' | b'\'') if before == b'=' => quote = Some(byte),
            (Some(_) | None, _) => {}
        }
        if !byte.is_ascii_whitespace() {
            before = byte;
        }
    }
    ends.extend(closed.into_iter().map(|quote| (quote, end)));
    end.or(first)
}

/// Read the tag at an offset.
///
/// Inputs: the text, the offset of a `<` and what [`tag_end`] found for the
/// tags before. Returns the tag, or `None` when what follows is not a comment,
/// a document type or a tag of an HTML element: an address, a link, a
/// comparison, a type parameter, or a name followed by words that are no
/// attributes (of those without a value only the `open` of `<details open>`
/// is known).
fn tag_at(text: &str, start: usize, ends: &mut EndsBehindQuotes) -> Option<Tag> {
    let rest = &text[start + 1..];
    if rest.starts_with("!--") {
        let end = start + 4 + text[start + 4..].find("-->")? + 3;
        return Some(Tag::new(start..end, "", Kind::Declaration));
    }
    if rest.get(..8).is_some_and(|head| head.eq_ignore_ascii_case("!doctype")) {
        let end = tag_end(text, start + 9, ends)? + 1;
        return Some(Tag::new(start..end, "", Kind::Declaration));
    }
    let (name, name_end, is_closing) = name_at(text, start)?;
    let end = tag_end(text, name_end, ends)?;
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
    Some(Tag::new(start..end + 1, name, kind))
}

/// Find the end of a piece of code set in backquotes, as Markdown has it.
///
/// Inputs: the text and the offset of its first backquote. One or two
/// backquotes are closed by as many in the same paragraph, which ends at an
/// empty line, three or more by three or more anywhere below. Returns the
/// offset behind the closing ones, or behind the opening ones when they are
/// not closed. Within a paragraph the search fails once at most for one
/// backquote and once for two, so all of them take linear time.
fn code_end(text: &str, start: usize) -> usize {
    let run = |at: usize| text[at..].bytes().take_while(|&byte| byte == b'`').count();
    let opened = run(start);
    let from = start + opened;
    let is_block = opened >= 3;
    let mut at = from;
    while let Some(next) = text[at..].find(['`', '\n']) {
        at += next;
        if text.as_bytes()[at] == b'\n' {
            at += 1;
            if !is_block && text[at..].trim_start_matches([' ', '\t', '\r']).starts_with('\n') {
                break;
            }
            continue;
        }
        let length = run(at);
        at += length;
        if length == opened || (is_block && length >= 3) {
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
    let mut ends = EndsBehindQuotes::new();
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
            _ => match tag_at(text, at, &mut ends) {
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
/// Inputs: the text, the tag and the one before it, already looked at.
/// Returns true when text comes before the tag on its line, white space or an
/// opening bracket or quote right before it, and white space, a full stop or
/// the like right after it, as in "Put <html> first" and unlike
/// "<p> Dear Anna" or "a <b>bold</b> step". Behind another tag and a space it
/// is a word when that one is.
fn stands_as_a_word(text: &str, tag: &Tag, previous: Option<&Tag>) -> bool {
    let before = &text[..tag.range.start];
    let line = before.trim_end_matches([' ', '\t']);
    let has_text_before = match previous.filter(|previous| previous.range.end == line.len()) {
        Some(previous) => previous.is_word,
        None => !(line.is_empty() || line.ends_with('\n')),
    };
    let opens = |ch: char| ch.is_whitespace() || matches!(ch, '(' | '[' | '"' | '\'' | '“' | '‘' | '«');
    let ends = |ch: char| {
        ch.is_whitespace() || matches!(ch, '.' | ',' | ';' | ':' | '!' | '?' | ')' | ']' | '"' | '\'' | '”' | '’' | '»')
    };
    has_text_before
        && before.chars().next_back().is_some_and(opens)
        && text[tag.range.end..].chars().next().is_none_or(ends)
}

/// Tell the tags the author wrote about from markup, and find the pairs.
///
/// Inputs: the text and its tags, whose `is_word` and `closed_by` are set. A
/// tag stands like a word ([`stands_as_a_word`]) only when it can be
/// something else than markup, and one of a pair only when both do. Returns
/// whether any tag is surely markup: by itself, or as one of a pair that does
/// not stand like words.
fn find_words(text: &str, tags: &mut [Tag]) -> bool {
    let mut has_markup = false;
    let mut open: HashMap<&str, Vec<usize>> = HashMap::new();
    for n in 0..tags.len() {
        let is_markup = tags[n].is_plain_markup();
        has_markup |= is_markup;
        tags[n].is_word =
            !is_markup && stands_as_a_word(text, &tags[n], n.checked_sub(1).map(|previous| &tags[previous]));
        match tags[n].kind {
            Kind::Opening { .. } => open.entry(tags[n].name).or_default().push(n),
            Kind::Closing => {
                let Some(start) = open.get_mut(tags[n].name).and_then(Vec::pop) else { continue };
                tags[start].closed_by = Some(n);
                if !(tags[start].is_word && tags[n].is_word) {
                    has_markup = true;
                    tags[start].is_word = false;
                    tags[n].is_word = false;
                }
            }
            Kind::Declaration => {}
        }
    }
    has_markup
}

/// A plain text without the HTML tags left in it.
///
/// Input: the text of a `text/plain` part. When one of its tags is surely
/// markup ([`find_words`]), every comment and every tag of an HTML element
/// goes that does not stand like a word, and so does what stands inside a
/// style, a script or a title; a tag that parts two pieces of text leaves a
/// space. Everything else in angle brackets, quoted reply lines and code in
/// backquotes stay as written. Returns the text, borrowed when nothing
/// changed. Takes time linear in the length of the text.
pub(crate) fn without_stray_tags(text: &str) -> Cow<'_, str> {
    let mut tags = tags_of(text);
    if !find_words(text, &mut tags) {
        return Cow::Borrowed(text);
    }
    let mut out = String::with_capacity(text.len());
    let mut kept_from = 0;
    let mut n = 0;
    while let Some(tag) = tags.get(n) {
        if !tag.is_word {
            out.push_str(&text[kept_from..tag.range.start]);
            if !INLINE.contains(&tag.name) {
                out.push(' ');
            }
            if UNREAD.contains(&tag.name) {
                n = tag.closed_by.unwrap_or(n);
            }
            kept_from = tags[n].range.end;
        }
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

    /// What the rule makes of a text; `None` when it stays as written.
    #[test]
    fn markup_goes_and_what_the_author_wrote_stays() {
        for (text, expected) in [
            // Tags left by a newsletter or a notice.
            (
                "<link rel=stylesheet href=https://cdn.example.com/font-face.css>\nThe Weekly\nhttps://example.com/a",
                Some("The Weekly https://example.com/a"),
            ),
            ("Dear Anna,<br>your parcel<BR/>is here.<br />Bye", Some("Dear Anna, your parcel is here. Bye")),
            ("<style type=\"text/css\">p > a { color: red }</style><p>Hello</p>", Some("Hello")),
            ("<p>One</p><p>Two", Some("One Two")),
            ("<p> Dear Anna,<p> hello </p><br>", Some("Dear Anna, hello")),
            ("See <a\n href=\"https://example.com/?a>b\"\n>the page</a>.", Some("See the page.")),
            ("See <a href=\"https://example.com\"> the page </a> now", Some("See the page now")),
            ("A <b>bold</b>er step", Some("A bolder step")),
            ("Your total is <b>$42 </b> today.", Some("Your total is $42 today.")),
            ("<!-- id: 5 -->\nDone <!--[if mso]><p>x</p><![endif]-->now", Some("Done now")),
            ("<!DOCTYPE html PUBLIC \"-//W3C\">Hi", Some("Hi")),
            ("<img src='x.png' alt='A logo'>Hi", Some("Hi")),
            ("<img src='comparison.png' alt='x < y'>Today's maths roundup", Some("Today's maths roundup")),
            ("<img alt=\"I <3 a<c and c>a\" src=x>Hi", Some("Hi")),
            ("<img alt='Use <b> for bold' src=x>Hi", Some("Hi")),
            ("<img src=x alt=\"<b>Don't</b> <!-- -->\"/>Hi <img alt='</p>'>you", Some("Hi you")),
            ("<img alt='<b>' title=\"a <i> b\" src=x>Hi <i>you</i>", Some("Hi you")),
            ("<img alt='Use <b> for bold' hidden>Hi", Some("Hi")),
            ("<img alt='Use <b>' HIDDEN ismap src=x hidden />Hi", Some("Hi")),
            ("<input value='<b>' disabled checked/>Hi <img alt='<i>' src=x title=\"a b\"\nhidden>you", Some("Hi you")),
            // A quote that is not closed as in a tag takes nothing with it.
            ("<b class='x <i>' is hidden here> text", None),
            ("<b class='x <i>' hidden here> text", None),
            ("<b class='x <i>' hidden", None),
            ("<b class='x <i>'hidden> text", None),
            ("<b class='x <i>' src=y and words> text", None),
            ("<b class='x <i>' title='y' and words> text", None),
            ("<a href='x>One</a> <b>it' is hidden</b> 5 > 4", Some("One it' is hidden 5 > 4")),
            ("<a href='x>One</a> <b>it' hidden</b> 5 > 4", Some("One it' hidden 5 > 4")),
            ("Hi <a href=\"https://example.com>there", Some("Hi there")),
            ("Hi <a href=\"https://example.com>there</a>, <b>you</b>", Some("Hi there, you")),
            ("<a href=\"x>I don't</a> say \"<b>no</b>\" now", Some("I don't say \"no\" now")),
            ("<a href='x>I don't</a> like <b>it' or</b> 5 > 4", Some("I don't like it' or 5 > 4")),
            ("<a href=\"x>One</a> <a href=\"y\">two</a> <img alt=\"\" src=z>three", Some("One two three")),
            ("I don't <b>know</b>, it's <i>so</i>", Some("I don't know, it's so")),
            ("Dear Anna,</br>hello", Some("Dear Anna, hello")),
            ("Files <details open>\n<summary>More</summary>\n\nText", Some("Files More Text")),
            ("<details> <summary>More</summary>\n\nText</details>", Some("More Text")),
            ("<tr> <td> One </td> <td> Two </td> </tr><br>", Some("One Two")),
            // Angle brackets of the text, without and beside markup.
            ("", None),
            ("Write to Anna <anna@example.com> or <b@example.com>", None),
            ("See <https://example.com/a?b=c> and <mailto:a@example.com>", None),
            ("1 < 2 and 3 > 2, a<b && c>d, x <b and c> y", None),
            ("List<string> and Map<String, List<i>>", None),
            ("Run it with <name> and <path/to/file>", None),
            ("I <3 you", None),
            ("An open <a href=\"x", None),
            ("<!-- never closed", None),
            ("<", None),
            ("`", None),
            ("</", None),
            (
                "<p>Write to <anna@example.com>, not `<br>`: 1 < 2</p>",
                Some("Write to <anna@example.com>, not `<br>`: 1 < 2"),
            ),
            // Tags the author writes about, without and beside markup.
            ("Put <html> first, then the <title>", None),
            ("Start the page with <html> and end it with </html>.", None),
            ("Put <html> first.<br>Then add a heading.", Some("Put <html> first. Then add a heading.")),
            (
                "<p>Start with <html> (or \"<body>\") and end with </html>.</p>",
                Some("Start with <html> (or \"<body>\") and end with </html>."),
            ),
            ("Put <html> <head> first.<br>Bye", Some("Put <html> <head> first. Bye")),
            // The same shape as the line on <html> and </html>, so it stays too.
            ("Your total is <b> $42 </b> today.", None),
            // Code in backquotes.
            ("Use `<br>` or ``<p class=\"x\">a</p>`` here", None),
            ("```\n<div class=\"x\">\n\n</div>\n```", None),
            ("Use the `the\n<br> tag` here", None),
            ("Use `the\r\n<br> tag` here.<br>Bye", Some("Use `the <br> tag` here. Bye")),
            ("It`s one\n \nparagraph<br>and it`s over", Some("It`s one paragraph and it`s over")),
            // Quoted reply lines.
            ("> <p class=\"x\">quoted</p>\n  > <br>", None),
        ] {
            match expected {
                Some(expected) => assert_eq!(cleaned(text), expected, "{text:?}"),
                None => assert!(matches!(without_stray_tags(text), Cow::Borrowed(_)), "{text:?}: {:?}", cleaned(text)),
            }
        }
    }

    #[test]
    fn a_quoted_line_stays_a_quoted_line() {
        let text = "Yes<br>\n> <a\n> href=\"x\">old</a>\nBye";
        assert_eq!(without_stray_tags(text), "Yes \n> <a\n> href=\"x\">old</a>\nBye");
    }

    /// Texts of 200 kB made to have the same bytes read over and over.
    #[test]
    fn hostile_text_takes_linear_time() {
        const LENGTH: usize = 200_000;
        let pieces = [
            "<",
            "\"",
            "`",
            "<\"`",
            "<a ",
            "<a b=\"",
            "<a \" =\"",
            "<a b='<3\" =\"'",
            "<a b=\"<x",
            "<a \" b=\"",
            "<a ' b='",
            "<a \" b='<b ' c=\"",
            "<a b=\"<b\" ",
            "<a b='\" c=\"' d='",
            "<a b=\"<a\" c='<a' ",
            "\" b=\"",
            "<a b='<b' hidden ",
            "' hidden ",
            "<a b='<b' c=d ",
            "<a b='<b' c='' ",
            "<a b='\" c=\"<b' hidden d='",
            "<!--",
            "<style>",
            "<style a=b>",
            "``` ` ",
            "` `` ",
            "`\n",
            "``\n\n",
            "`\n \t",
            "<p>`",
            "</p>",
            "\n>",
            " <b>",
            "x <b> y </b> ",
        ];
        let mut texts: Vec<String> = pieces.iter().map(|piece| piece.repeat(LENGTH / piece.len())).collect();
        // Runs of backquotes of ever new lengths, and one of each sign without any order.
        texts.push((1..630).map(|length| "`".repeat(length) + "<b>").collect());
        let mut state = 1u32;
        texts.push(
            (0..LENGTH)
                .map(|_| {
                    state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                    char::from(b"<<>\"'`=/!-ab \n"[(state >> 16) as usize % 14])
                })
                .collect(),
        );
        let started = std::time::Instant::now();
        for text in texts {
            let _ = without_stray_tags(&text);
            let _ = without_stray_tags(&format!("<a b=\"{text}--></style><br>"));
        }
        // Quadratic time would be many minutes; the margin is for a machine busy with other builds.
        assert!(started.elapsed() < std::time::Duration::from_secs(30), "took {:?}", started.elapsed());
    }
}
