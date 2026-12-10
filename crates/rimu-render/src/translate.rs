//! Translating the text of a rendered body, leaving its markup alone.
//!
//! The renderer does not know how text is translated; the caller passes a
//! [`FragmentTranslator`]. The body is cut into fragments at block
//! boundaries: a fragment is the text of one paragraph, cell, list item or
//! line, with the inline tags inside it (`<a>`, `<b>`, `<span>`, ...), so
//! the translator sees whole sentences and can put the inline tags back
//! around the words they belong to. Everything between fragments (block
//! tags, images, `<br>`, comments, `<style>`) is copied unchanged.
//!
//! The translator is not trusted with markup. A translated fragment is
//! used only when every tag in it is, byte for byte, one of the tags of
//! the fragment it was made from, properly nested; otherwise the original
//! fragment stays. So a translation can move, drop or repeat the sender's
//! (already sanitized) inline tags, and nothing else.
//!
//! Like [`crate::images`], this works on the sanitizer's output (serializer
//! HTML: text is escaped, attribute values are double-quoted, only `<style>`
//! holds raw text), so a small scanner is enough.

use crate::document::escape_html;
use crate::images::tag_end;

/// Translates fragments of a mail body.
///
/// Input: the fragments, each escaped HTML text that may hold inline tags
/// (balanced within the fragment). Output: one translated fragment for each
/// input, in order, with the same escaping; a fragment the translator
/// cannot do is returned as it came. A result of another length is ignored
/// and the body stays untranslated.
pub type FragmentTranslator<'a> = dyn Fn(&[&str]) -> Vec<String> + 'a;

/// Elements that sit inside a sentence; every other tag ends a fragment.
const INLINE_ELEMENTS: &[&str] = &[
    "a", "abbr", "b", "bdi", "bdo", "big", "cite", "del", "dfn", "em", "font", "i", "ins", "mark", "q", "s", "small",
    "span", "strike", "strong", "sub", "sup", "u",
];

/// Elements whose text is never translated (code and the like).
const VERBATIM_ELEMENTS: &[&str] = &["code", "kbd", "pre", "samp", "tt", "var"];

/// One piece of a serialized body.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Token {
    /// Escaped text between tags.
    Text,
    /// A start or end tag of an inline element.
    Inline,
    /// Anything else: a block tag, a void element, a comment, a whole
    /// `<style>` element or a whole element whose text stays verbatim.
    Boundary,
}

/// A token with its byte range in the body.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Piece {
    /// What the piece is.
    token: Token,
    /// Start of the piece in the body.
    start: usize,
    /// End of the piece in the body.
    end: usize,
}

/// The lower-case element name of the tag `tag` (`<a href>` and `</a>` both
/// give `a`); empty for a comment or anything that is not a tag.
fn element_name(tag: &str) -> String {
    let inside = tag.trim_start_matches('<').trim_start_matches('/');
    if !inside.starts_with(|c: char| c.is_ascii_alphabetic()) {
        return String::new();
    }
    inside.chars().take_while(|c| c.is_ascii_alphanumeric()).collect::<String>().to_ascii_lowercase()
}

/// Whether `tag` is an end tag (`</a>`).
fn is_end_tag(tag: &str) -> bool {
    tag.starts_with("</")
}

/// The end of the element that starts with the tag at `start..open_end`:
/// the index just past its matching end tag, counting nested elements of
/// the same name. Returns the end of `body` when it is never closed.
fn element_end(body: &str, lower: &str, name: &str, open_end: usize) -> usize {
    let open = format!("<{name}");
    let close = format!("</{name}");
    let mut depth = 1usize;
    let mut cursor = open_end;
    while let Some(offset) = lower[cursor..].find('<') {
        let at = cursor + offset;
        let end = tag_end(body, at);
        let named = |prefix: &str| {
            lower[at..].strip_prefix(prefix).is_some_and(|rest| !rest.starts_with(|c: char| c.is_ascii_alphanumeric()))
        };
        if named(&close) {
            depth -= 1;
            if depth == 0 {
                return end;
            }
        } else if named(&open) {
            depth += 1;
        }
        cursor = end;
    }
    body.len()
}

/// Cuts a sanitized body into text, inline tags and boundaries.
///
/// Input: the sanitizer's output. Returns the pieces in order; together
/// they cover the whole body.
fn pieces(body: &str) -> Vec<Piece> {
    let lower = body.to_ascii_lowercase();
    let mut out = Vec::new();
    let mut cursor = 0;
    while cursor < body.len() {
        let Some(offset) = body[cursor..].find('<') else {
            out.push(Piece { token: Token::Text, start: cursor, end: body.len() });
            break;
        };
        let start = cursor + offset;
        if start > cursor {
            out.push(Piece { token: Token::Text, start: cursor, end: start });
        }
        let (token, end) = if body[start..].starts_with("<!--") {
            (Token::Boundary, body[start..].find("-->").map_or(body.len(), |i| start + i + 3))
        } else {
            let open_end = tag_end(body, start);
            let tag = &body[start..open_end];
            let name = element_name(tag);
            if name == "style" || (VERBATIM_ELEMENTS.contains(&name.as_str()) && !is_end_tag(tag)) {
                (Token::Boundary, element_end(body, &lower, &name, open_end))
            } else if INLINE_ELEMENTS.contains(&name.as_str()) {
                (Token::Inline, open_end)
            } else {
                (Token::Boundary, open_end)
            }
        };
        out.push(Piece { token, start, end });
        cursor = end;
    }
    out
}

/// Marks the inline tags of one run that have no partner inside the run
/// (an element that starts in one paragraph and ends in another).
///
/// Input: the body and a run of text and inline pieces. Returns, for each
/// piece, whether it is such an unmatched tag.
fn unmatched(body: &str, run: &[Piece]) -> Vec<bool> {
    let mut lone = vec![false; run.len()];
    let mut open: Vec<(usize, String)> = Vec::new();
    for (index, piece) in run.iter().enumerate() {
        if piece.token != Token::Inline {
            continue;
        }
        let tag = &body[piece.start..piece.end];
        let name = element_name(tag);
        if !is_end_tag(tag) {
            open.push((index, name));
        } else if open.last().is_some_and(|(_, top)| *top == name) {
            open.pop();
        } else {
            lone[index] = true;
        }
    }
    for (index, _) in open {
        lone[index] = true;
    }
    lone
}

/// Whether escaped text has something to translate: a letter outside
/// character references.
fn has_words(text: &str) -> bool {
    let mut rest = text;
    while let Some(amp) = rest.find('&') {
        if rest[..amp].chars().any(char::is_alphabetic) {
            return true;
        }
        let tail = &rest[amp + 1..];
        let name_len = tail.chars().take(32).take_while(|c| c.is_ascii_alphanumeric() || *c == '#').count();
        rest = if tail[name_len..].starts_with(';') { &tail[name_len + 1..] } else { tail };
    }
    rest.chars().any(char::is_alphabetic)
}

/// The byte ranges of the fragments of a sanitized body, in order.
///
/// Input: the sanitizer's output. A fragment is a run of text and matched
/// inline tags with at least one word, without the whitespace and the tags
/// around its text.
fn fragment_ranges(body: &str) -> Vec<(usize, usize)> {
    let all = pieces(body);
    let mut ranges = Vec::new();
    let mut index = 0;
    while index < all.len() {
        if all[index].token == Token::Boundary {
            index += 1;
            continue;
        }
        let run_end = all[index..].iter().position(|p| p.token == Token::Boundary).map_or(all.len(), |n| index + n);
        let run = &all[index..run_end];
        let lone = unmatched(body, run);
        let mut part_start = 0;
        for cut in 0..=run.len() {
            if cut < run.len() && !lone[cut] {
                continue;
            }
            push_fragment(body, &run[part_start..cut], &mut ranges);
            part_start = cut + 1;
        }
        index = run_end;
    }
    ranges
}

/// Adds the fragment of one run to `ranges`, if it has words.
///
/// Inputs: the body and a run of text and matched inline tags. The fragment
/// is the whole run without the whitespace at its ends. A run whose tags
/// still do not pair up gives one fragment for each text with words.
fn push_fragment(body: &str, run: &[Piece], ranges: &mut Vec<(usize, usize)>) {
    let worded = |piece: &&Piece| piece.token == Token::Text && has_words(&body[piece.start..piece.end]);
    let (Some(first), Some(last)) = (run.first(), run.last()) else {
        return;
    };
    if !run.iter().any(|piece| worded(&piece)) {
        return;
    }
    let trimmed = |start: usize, end: usize| {
        let text = &body[start..end];
        let lead = text.len() - text.trim_start().len();
        (start + lead, start + text.trim_end().len())
    };
    let (start, end) = trimmed(first.start, last.end);
    if balanced(&body[start..end]) {
        ranges.push((start, end));
        return;
    }
    for piece in run.iter().filter(worded) {
        ranges.push(trimmed(piece.start, piece.end));
    }
}

/// The tags of a fragment, in order, as written.
///
/// Returns `None` when the fragment holds a comment or an unterminated tag.
fn tags_of(fragment: &str) -> Option<Vec<&str>> {
    let mut tags = Vec::new();
    let mut cursor = 0;
    while let Some(offset) = fragment[cursor..].find('<') {
        let start = cursor + offset;
        let end = tag_end(fragment, start);
        let tag = &fragment[start..end];
        if !tag.ends_with('>') || tag.starts_with("<!") || element_name(tag).is_empty() {
            return None;
        }
        tags.push(tag);
        cursor = end;
    }
    Some(tags)
}

/// Whether every tag of a fragment has its partner, properly nested.
fn balanced(fragment: &str) -> bool {
    let Some(tags) = tags_of(fragment) else {
        return false;
    };
    let mut open: Vec<String> = Vec::new();
    for tag in tags {
        let name = element_name(tag);
        if !is_end_tag(tag) {
            open.push(name);
        } else if open.pop().as_deref() != Some(name.as_str()) {
            return false;
        }
    }
    open.is_empty()
}

/// Whether a translated fragment may replace the original.
///
/// Inputs: the original fragment and its translation. True when the
/// translation's tags are all tags of the original, byte for byte, and
/// properly nested (tags may be moved, dropped or repeated), and it is not
/// empty.
fn acceptable(original: &str, translated: &str) -> bool {
    if translated.trim().is_empty() {
        return false;
    }
    let (Some(allowed), Some(tags)) = (tags_of(original), tags_of(translated)) else {
        return false;
    };
    tags.iter().all(|tag| allowed.contains(tag)) && balanced(translated)
}

/// Translates the text of a sanitized body.
///
/// Inputs: the sanitizer's output and the translator. Returns the body with
/// each fragment replaced by its translation where the translation passed
/// the tag check, and unchanged everywhere else.
pub(crate) fn translate_body(body: &str, translate: &FragmentTranslator<'_>) -> String {
    let ranges = fragment_ranges(body);
    if ranges.is_empty() {
        return body.to_string();
    }
    let fragments: Vec<&str> = ranges.iter().map(|&(start, end)| &body[start..end]).collect();
    let translated = translate(&fragments);
    if translated.len() != fragments.len() {
        return body.to_string();
    }
    let mut out = String::with_capacity(body.len() + body.len() / 4);
    let mut cursor = 0;
    for ((start, end), new) in ranges.into_iter().zip(&translated) {
        out.push_str(&body[cursor..start]);
        out.push_str(if acceptable(&body[start..end], new) { new } else { &body[start..end] });
        cursor = end;
    }
    out.push_str(&body[cursor..]);
    out
}

/// One paragraph of a plain-text body.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Paragraph {
    /// The quote prefix of its lines (`> > `), empty outside quotes.
    prefix: String,
    /// Its text: the lines without their prefix, joined by spaces.
    text: String,
}

/// Splits a line into its quote prefix (`>` marks and the spaces around
/// them) and the rest.
fn split_quote_prefix(line: &str) -> (&str, &str) {
    let mut end = 0;
    let mut seen = false;
    for (i, c) in line.char_indices() {
        match c {
            '>' => {
                seen = true;
                end = i + 1;
            }
            ' ' if seen || i == 0 => {}
            _ => break,
        }
    }
    if !seen {
        return ("", line);
    }
    let rest = &line[end..];
    let spaces = rest.len() - rest.trim_start_matches(' ').len();
    line.split_at(end + spaces.min(1))
}

/// A line shorter than this ends its paragraph: the sender pressed Return
/// there, the mail program did not wrap it.
const WRAPPED_LINE_MIN: usize = 60;

/// Translates a plain-text body.
///
/// Inputs: the decoded body and the translator. Lines wrapped by the
/// sender's mail program are joined into paragraphs first (a line of 60
/// characters or more continues on the next line of the same quote depth),
/// so the translator sees whole sentences; each paragraph is translated as
/// one fragment and written back on one line behind its quote prefix.
/// Lines without words and the signature separator stay as they are.
/// Returns the translated text, or the text unchanged when the translator
/// returns another number of fragments.
pub fn translate_plain_text(text: &str, translate: &FragmentTranslator<'_>) -> String {
    let mut paragraphs: Vec<Paragraph> = Vec::new();
    let mut open = false;
    for line in text.split('\n') {
        let line = line.strip_suffix('\r').unwrap_or(line);
        let (prefix, rest) = split_quote_prefix(line);
        let continues = open && paragraphs.last().is_some_and(|last| last.prefix == prefix) && !rest.trim().is_empty();
        if continues {
            let last = paragraphs.last_mut().expect("an open paragraph");
            last.text.push(' ');
            last.text.push_str(rest.trim());
        } else {
            paragraphs.push(Paragraph { prefix: prefix.to_string(), text: rest.to_string() });
        }
        open = rest.trim().chars().count() >= WRAPPED_LINE_MIN;
    }
    let wanted: Vec<usize> = paragraphs
        .iter()
        .enumerate()
        .filter(|(_, p)| p.text.chars().any(char::is_alphabetic) && p.text.trim() != "--")
        .map(|(index, _)| index)
        .collect();
    let escaped: Vec<String> = wanted.iter().map(|&index| escape_html(paragraphs[index].text.trim())).collect();
    let fragments: Vec<&str> = escaped.iter().map(String::as_str).collect();
    let translated = translate(&fragments);
    if translated.len() != fragments.len() {
        return text.to_string();
    }
    for (&index, new) in wanted.iter().zip(&translated) {
        if new.trim().is_empty() || new.contains('<') {
            continue;
        }
        let old = &paragraphs[index].text;
        let lead = &old[..old.len() - old.trim_start().len()];
        paragraphs[index].text = format!("{lead}{}", unescape_text(new.trim()));
    }
    paragraphs.iter().map(|p| format!("{}{}", p.prefix, p.text)).collect::<Vec<_>>().join("\n")
}

/// Undoes [`escape_html`] on translated plain text.
fn unescape_text(text: &str) -> String {
    text.replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&#x27;", "'")
        .replace("&amp;", "&")
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A translator that upper-cases the text of each fragment and keeps
    /// its tags and character references.
    fn shout(fragments: &[&str]) -> Vec<String> {
        fragments.iter().map(|fragment| shout_one(fragment)).collect()
    }

    /// Upper-cases the text outside tags and character references.
    fn shout_one(fragment: &str) -> String {
        let mut out = String::new();
        let mut rest = fragment;
        while let Some(at) = rest.find(['<', '&']) {
            out.push_str(&rest[..at].to_uppercase());
            let close = if rest[at..].starts_with('<') { '>' } else { ';' };
            let end = rest[at..].find(close).map_or(rest.len(), |i| at + i + 1);
            out.push_str(&rest[at..end]);
            rest = &rest[end..];
        }
        out.push_str(&rest.to_uppercase());
        out
    }

    /// The fragments a body is cut into.
    fn fragments(body: &str) -> Vec<&str> {
        fragment_ranges(body).into_iter().map(|(start, end)| &body[start..end]).collect()
    }

    #[test]
    fn a_paragraph_with_inline_tags_is_one_fragment() {
        let body = "<p>Hello <b>dear</b> <a href=\"https://x.example/\">friend</a>.</p><p> Second one </p>";
        assert_eq!(fragments(body), ["Hello <b>dear</b> <a href=\"https://x.example/\">friend</a>.", "Second one"]);
    }

    #[test]
    fn blocks_breaks_images_and_cells_separate_fragments() {
        let body = "<div>One<br>Two<img src=\"rimu-cid:a\">Three</div><table><tbody><tr><td>A</td><td>B</td></tr></tbody></table>";
        assert_eq!(fragments(body), ["One", "Two", "Three", "A", "B"]);
    }

    #[test]
    fn style_comments_code_and_wordless_text_are_not_fragments() {
        let body = "<style>p{color:red}</style><!-- note --><p>12:30 &amp; 4 &nbsp;</p><pre>let x = 1;</pre><p>Run <code>cargo test</code> now</p>";
        assert_eq!(fragments(body), ["Run", "now"]);
    }

    #[test]
    fn a_wrapping_inline_pair_is_part_of_the_fragment_and_outer_whitespace_is_not() {
        let body = "<td> <span style=\"color:red\">Sale ends <b>today</b></span> </td>";
        assert_eq!(fragments(body), ["<span style=\"color:red\">Sale ends <b>today</b></span>"]);
    }

    #[test]
    fn an_inline_element_spanning_blocks_is_cut_out_of_the_fragments() {
        let body = "<span>First<br>Second</span><p>a <b>b<br>c</b> d</p>";
        assert_eq!(fragments(body), ["First", "Second", "a", "b", "c", "d"]);
    }

    #[test]
    fn translates_fragments_and_copies_everything_else() {
        let body = "<div class=\"x\">Hello <b>dear</b> friend &amp; co.<br>\n  Bye </div><style>b{color:red}</style>";
        assert_eq!(
            translate_body(body, &shout),
            "<div class=\"x\">HELLO <b>DEAR</b> FRIEND &amp; CO.<br>\n  BYE </div><style>b{color:red}</style>"
        );
    }

    #[test]
    fn a_translation_may_move_drop_or_repeat_the_fragments_tags() {
        let body = "<p>one <b>two</b> <i>three</i></p>";
        let moved = |_: &[&str]| vec!["<i>drei</i> <b>zwei</b> eins <b>!</b>".to_string()];
        assert_eq!(translate_body(body, &moved), "<p><i>drei</i> <b>zwei</b> eins <b>!</b></p>");
        let dropped = |_: &[&str]| vec!["eins zwei drei".to_string()];
        assert_eq!(translate_body(body, &dropped), "<p>eins zwei drei</p>");
    }

    #[test]
    fn a_translation_with_foreign_or_unbalanced_markup_is_refused() {
        let body = "<p>one <b>two</b></p>";
        for bad in [
            "eins <script>alert(1)</script>",
            "eins <b onclick=\"x()\">zwei</b>",
            "eins <B>zwei</B>",
            "eins <b>zwei",
            "eins </b>zwei<b>",
            "eins <!-- x --> zwei",
            "eins <img src=\"https://t.example/p.gif\">",
            "eins <b",
            "   ",
        ] {
            let translator = |_: &[&str]| vec![bad.to_string()];
            assert_eq!(translate_body(body, &translator), body, "{bad}");
        }
    }

    #[test]
    fn a_result_of_the_wrong_length_leaves_the_body_alone() {
        let body = "<p>one</p><p>two</p>";
        let short = |_: &[&str]| vec!["eins".to_string()];
        assert_eq!(translate_body(body, &short), body);
    }

    #[test]
    fn a_body_without_words_never_calls_the_translator() {
        let never = |_: &[&str]| -> Vec<String> { panic!("called") };
        assert_eq!(translate_body("<p>12 &nbsp;</p><hr>", &never), "<p>12 &nbsp;</p><hr>");
    }

    #[test]
    fn plain_text_joins_wrapped_lines_and_keeps_quote_prefixes() {
        let text = "Hello there, this line is long enough to have been wrapped by the program\nand it goes on here.\n\nShort line\nAnother\n-- \nOlga\n> quoted words that are long enough to be wrapped by the mail program too\n> and more.\n>> deeper";
        assert_eq!(
            translate_plain_text(text, &shout),
            "HELLO THERE, THIS LINE IS LONG ENOUGH TO HAVE BEEN WRAPPED BY THE PROGRAM AND IT GOES ON HERE.\n\nSHORT LINE\nANOTHER\n-- \nOLGA\n> QUOTED WORDS THAT ARE LONG ENOUGH TO BE WRAPPED BY THE MAIL PROGRAM TOO AND MORE.\n>> DEEPER"
        );
    }

    #[test]
    fn plain_text_is_escaped_for_the_translator_and_unescaped_after() {
        let seen = std::cell::RefCell::new(Vec::new());
        let translator = |fragments: &[&str]| {
            seen.borrow_mut().extend(fragments.iter().map(|f| f.to_string()));
            fragments.iter().map(|f| f.replace("a &lt;", "o &lt;")).collect()
        };
        assert_eq!(translate_plain_text("a < b & c", &translator), "o < b & c");
        assert_eq!(*seen.borrow(), ["a &lt; b &amp; c"]);
        let markup = |_: &[&str]| vec!["<b>x</b>".to_string()];
        assert_eq!(translate_plain_text("a < b", &markup), "a < b");
    }
}
