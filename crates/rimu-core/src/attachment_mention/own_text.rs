//! The user's own text in a draft: which parts of its Markdown were written
//! by the user, leaving out quoted mail, its attribution line, the signature,
//! a forwarded message's header and what follows it, Markdown link targets,
//! image references, web addresses and e-mail addresses.
//!
//! The result is a list of byte ranges of the Markdown, so a word found in
//! them can be returned exactly as written. Every step reads each line a
//! bounded number of times, so the work is linear in the draft's length
//! (comparing the signature costs its number of lines per candidate line).

use std::ops::Range;

use rimu_render::header_labels::{DATE_LABELS, FORWARD_PHRASES, FROM_LABELS, SUBJECT_LABELS};

/// What a line of the draft is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum LineKind {
    /// Written by the user.
    Own,
    /// A quoted line (starts with `>`).
    Quote,
    /// The line that introduces a quote ("Anna wrote:").
    Attribution,
    /// The signature: its `-- ` line and what follows it.
    Signature,
    /// A forwarded or original message's header and everything after it.
    Forwarded,
}

/// Words that mark an attribution line, lower-case: "wrote" in the languages
/// mail programs write it in. A line ending in ":" right above a quote is an
/// attribution when it has one of them or an `@` (Gmail's Russian form names
/// only the date and the address: "пн, 14 дек. 2026 г. в 10:00, Anna <a@x>:").
const ATTRIBUTION_WORDS: &[&str] = &[
    "wrote",
    "writes",
    "schrieb",
    "a écrit",
    "escribió",
    "escreveu",
    "ha scritto",
    "schreef",
    "написал",
    "пишет",
    "skrev",
    "kirjoitti",
    "napisał",
];

/// Lines that start a forwarded or original message, lower-case, besides the
/// "Forwarded message" phrases shared with the quote folding: Outlook's
/// "Original Message" separators and Apple Mail's "Begin forwarded message"
/// in the same languages. The translations of Apple Mail's line are a best
/// effort, not checked against each localisation.
const MORE_HEADER_PHRASES: &[&str] = &[
    "original message",
    "ursprüngliche nachricht",
    "message d'origine",
    "mensaje original",
    "mensagem original",
    "messaggio originale",
    "oorspronkelijk bericht",
    "исходное сообщение",
    "begin forwarded message",
    "anfang der weitergeleiteten nachricht",
    "début du message réexpédié",
    "inicio del mensaje reenviado",
    "início da mensagem reencaminhada",
    "inizio messaggio inoltrato",
    "begin doorgestuurd bericht",
    "начало пересылаемого сообщения",
];

/// How many lines after an Outlook-style "From:" line may hold its "Date:",
/// "Sent:" or "Subject:" line.
const HEADER_LOOKAHEAD: usize = 6;

/// How many characters of a line are read to find a header label.
const LABEL_PREFIX_CHARS: usize = 48;

/// The parts of a draft's Markdown the user wrote.
///
/// Inputs: the Markdown and the account's signature as the app wrote it into
/// the draft (without its `-- ` line), if any. Returns the byte ranges of the
/// Markdown to search, in order.
pub(crate) fn own_text(markdown: &str, signature: Option<&str>) -> Vec<Range<usize>> {
    let lines = split_lines(markdown);
    let kinds = classify(markdown, &lines, signature);
    let mut parts = Vec::new();
    for (line, kind) in lines.iter().zip(&kinds) {
        match kind {
            LineKind::Own => inline_parts(markdown, line.clone(), &mut parts),
            LineKind::Quote | LineKind::Attribution | LineKind::Signature | LineKind::Forwarded => {}
        }
    }
    parts
}

/// The user's own lines of a draft as one text, as written.
///
/// Inputs: the Markdown and the account's signature as the app wrote it into
/// the draft (without its `-- ` line), if any. Quoted lines, the attribution
/// above them, the signature and a forwarded message are left out, as in
/// [`own_text`]; what is left keeps its Markdown, links and images. Returns
/// the remaining lines joined with `\n`, without empty lines at the start
/// and the end; empty when the user wrote nothing.
pub(crate) fn own_lines(markdown: &str, signature: Option<&str>) -> String {
    let lines = split_lines(markdown);
    let kinds = classify(markdown, &lines, signature);
    let mut own: Vec<&str> = Vec::new();
    for (line, kind) in lines.iter().zip(&kinds) {
        match kind {
            LineKind::Own => own.push(&markdown[line.clone()]),
            LineKind::Quote | LineKind::Attribution | LineKind::Signature | LineKind::Forwarded => {}
        }
    }
    let first = own.iter().position(|line| !line.trim().is_empty()).unwrap_or(own.len());
    let last = own.iter().rposition(|line| !line.trim().is_empty()).map_or(first, |index| index + 1);
    own[first..last].join("\n")
}

/// The parts of a one-line text (a subject) to search: all of it but link
/// targets, image references and addresses.
///
/// Input: the text. Returns the byte ranges to search, in order.
pub(crate) fn plain_text(text: &str) -> Vec<Range<usize>> {
    let mut parts = Vec::new();
    for line in split_lines(text) {
        inline_parts(text, line, &mut parts);
    }
    parts
}

/// Split a text into lines.
///
/// Input: the text. Returns each line's byte range without its `\n` and a
/// `\r` before it.
fn split_lines(text: &str) -> Vec<Range<usize>> {
    let mut lines = Vec::new();
    let mut start = 0;
    for piece in text.split('\n') {
        let end = start + piece.len();
        let content_end = if piece.ends_with('\r') { end - 1 } else { end };
        lines.push(start..content_end);
        start = end + 1;
    }
    lines
}

/// Classify every line of a draft.
///
/// Inputs: the Markdown, its lines and the signature, if any. Quoted lines
/// come first, then attribution lines (which need the quotes), then a
/// forwarded header (which ends the user's text), then the signature (which
/// stops at the next quote, attribution or forwarded header). Returns one
/// kind per line.
fn classify(text: &str, lines: &[Range<usize>], signature: Option<&str>) -> Vec<LineKind> {
    let line = |i: usize| &text[lines[i].clone()];
    let count = lines.len();
    let mut kinds: Vec<LineKind> =
        (0..count).map(|i| if is_quote(line(i)) { LineKind::Quote } else { LineKind::Own }).collect();

    // Whether the first non-blank line after each line is a quote.
    let mut quote_follows = vec![false; count];
    let mut next_is_quote = false;
    for i in (0..count).rev() {
        quote_follows[i] = next_is_quote;
        if !line(i).trim().is_empty() {
            next_is_quote = kinds[i] == LineKind::Quote;
        }
    }
    for i in 0..count {
        if kinds[i] == LineKind::Own && quote_follows[i] && is_attribution(line(i)) {
            kinds[i] = LineKind::Attribution;
        }
    }

    // Whether each line is a "Date:", "Sent:" or "Subject:" line, read once
    // so the look-ahead after each "From:" line costs nothing.
    let dated: Vec<bool> =
        (0..count).map(|i| has_label(line(i), DATE_LABELS) || has_label(line(i), SUBJECT_LABELS)).collect();
    let forwarded = (0..count).find(|&i| {
        kinds[i] == LineKind::Own
            && (is_header_phrase(line(i))
                || (has_label(line(i), FROM_LABELS)
                    && dated[i + 1..count.min(i + 1 + HEADER_LOOKAHEAD)].contains(&true)))
    });
    if let Some(first) = forwarded {
        kinds[first..].fill(LineKind::Forwarded);
    }

    mark_signature(text, lines, signature, &mut kinds);
    kinds
}

/// Mark the signature's lines.
///
/// Inputs: the Markdown, its lines, the signature (if any) and the kinds so
/// far, changed in place. A line that is `--` (the `-- ` delimiter, its
/// trailing space possibly gone) followed by the signature's lines marks
/// those lines; a delimiter followed by anything else (an edited signature,
/// or none given) marks everything up to the next quote, attribution or
/// forwarded header, or the end. The signature's lines found as they are
/// without a delimiter are marked too.
fn mark_signature(text: &str, lines: &[Range<usize>], signature: Option<&str>, kinds: &mut [LineKind]) {
    let line = |i: usize| &text[lines[i].clone()];
    let signature_lines: Vec<&str> = signature
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| s.lines().map(str::trim_end).collect())
        .unwrap_or_default();
    let count = lines.len();
    let matches_signature = |at: usize, kinds: &[LineKind]| {
        !signature_lines.is_empty()
            && at + signature_lines.len() <= count
            && signature_lines
                .iter()
                .enumerate()
                .all(|(k, wanted)| kinds[at + k] == LineKind::Own && line(at + k).trim_end() == *wanted)
    };

    let mut i = 0;
    while i < count {
        if kinds[i] == LineKind::Own && line(i).trim() == "--" {
            if matches_signature(i + 1, kinds) {
                let end = i + 1 + signature_lines.len();
                kinds[i..end].fill(LineKind::Signature);
                i = end;
            } else {
                while i < count && matches!(kinds[i], LineKind::Own | LineKind::Signature) {
                    kinds[i] = LineKind::Signature;
                    i += 1;
                }
            }
            continue;
        }
        i += 1;
    }

    let mut i = 0;
    while i < count {
        if matches_signature(i, kinds) {
            kinds[i..i + signature_lines.len()].fill(LineKind::Signature);
            i += signature_lines.len();
        } else {
            i += 1;
        }
    }
}

/// Whether a line is quoted: its first character after any spaces is `>`.
///
/// Input: the line. Returns `true` for a quoted line.
fn is_quote(line: &str) -> bool {
    line.trim_start().starts_with('>')
}

/// Whether a line reads as an attribution ("Anna wrote:"), leaving aside
/// whether a quote follows it.
///
/// Input: the line. Returns `true` when it ends with ":" and has one of
/// [`ATTRIBUTION_WORDS`] or an `@`.
fn is_attribution(line: &str) -> bool {
    let trimmed = line.trim_end();
    if !trimmed.ends_with(':') {
        return false;
    }
    if trimmed.contains('@') {
        return true;
    }
    let lower = trimmed.to_lowercase();
    ATTRIBUTION_WORDS.iter().any(|word| lower.contains(word))
}

/// Whether a line is a forwarded or original message's separator, such as
/// "---------- Forwarded message ---------" or "Begin forwarded message:".
///
/// Input: the line. Returns `true` when, without the dashes, equals signs,
/// underscores, asterisks, angle brackets and colons around it, it is one of
/// the phrases (letter case ignored).
fn is_header_phrase(line: &str) -> bool {
    let core = line.trim_matches(|c: char| {
        c.is_whitespace() || matches!(c, '-' | '=' | '_' | '*' | ':' | '<' | '>' | '\u{2013}' | '\u{2014}')
    });
    if core.is_empty() || core.chars().count() > 64 {
        return false;
    }
    let lower = core.to_lowercase();
    FORWARD_PHRASES.contains(&lower.as_str()) || MORE_HEADER_PHRASES.contains(&lower.as_str())
}

/// Whether a line starts with one of a list of header labels and a colon
/// ("From:", "**Date:**", "Subject :").
///
/// Inputs: the line and the labels, lower-case without the colon. Returns
/// `true` when the line, after spaces and Markdown emphasis, starts with a
/// label followed by a colon.
fn has_label(line: &str, labels: &[&str]) -> bool {
    let start = line.trim_start().trim_start_matches(['*', '_']);
    labels.iter().any(|label| {
        strip_prefix_folded(start, label).is_some_and(|rest| {
            rest.chars().take(LABEL_PREFIX_CHARS).find(|&c| c != '*' && c != '_' && !c.is_whitespace()) == Some(':')
        })
    })
}

/// Take a lower-case prefix off a text, ignoring the text's letter case.
///
/// Inputs: the text and the prefix, lower-case. Returns the rest of the text
/// after it, or `None` when the text does not start with it.
fn strip_prefix_folded<'a>(text: &'a str, prefix: &str) -> Option<&'a str> {
    let mut wanted = prefix.chars();
    for (offset, c) in text.char_indices() {
        for lower in c.to_lowercase() {
            match wanted.next() {
                Some(expected) if expected == lower => {}
                Some(_) => return None,
                None => return None,
            }
        }
        if wanted.as_str().is_empty() {
            return Some(&text[offset + c.len_utf8()..]);
        }
    }
    wanted.as_str().is_empty().then_some("")
}

/// Add the parts of one line to search: the line without image references,
/// link targets and address-like words.
///
/// Inputs: the text, the line's byte range and the list to add to.
fn inline_parts(text: &str, line: Range<usize>, parts: &mut Vec<Range<usize>>) {
    let mut skipped = markdown_targets(&text[line.clone()]);
    skipped.extend(address_words(&text[line.clone()]));
    skipped.sort_by_key(|range| range.start);
    let mut at = 0;
    let length = line.end - line.start;
    for range in skipped {
        if range.start > at {
            parts.push(line.start + at..line.start + range.start);
        }
        at = at.max(range.end);
    }
    if at < length {
        parts.push(line.start + at..line.end);
    }
}

/// The Markdown image references and link targets in a line.
///
/// Input: the line. Returns the byte ranges (in the line) of every image
/// reference whole (`![name](target)`, `![name][id]`, `![name]`: a pasted
/// image's name is not the user's words) and of every link's target
/// (`(target)` after `]`, the link's text being kept). A target without its
/// closing bracket runs to the end of the line.
fn markdown_targets(line: &str) -> Vec<Range<usize>> {
    let bytes = line.as_bytes();
    let find = |from: usize, wanted: u8| bytes.get(from..)?.iter().position(|&b| b == wanted).map(|at| from + at);
    let close = |at: usize| -> usize {
        match bytes.get(at) {
            Some(b'(') => find(at + 1, b')').map_or(bytes.len(), |end| end + 1),
            Some(b'[') => find(at + 1, b']').map_or(bytes.len(), |end| end + 1),
            _ => at,
        }
    };
    let mut ranges = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'!' && bytes.get(i + 1) == Some(&b'[') {
            // No `]` later on the line means no image and no link either.
            let Some(name_end) = find(i + 2, b']') else {
                break;
            };
            let end = close(name_end + 1);
            ranges.push(i..end);
            i = end;
        } else if bytes[i] == b']' && bytes.get(i + 1) == Some(&b'(') {
            let end = close(i + 1);
            ranges.push(i + 1..end);
            i = end;
        } else {
            i += 1;
        }
    }
    ranges
}

/// The words of a line that are addresses: web addresses (with `://`, or
/// starting with `www.`, `mailto:`, `cid:`, `file:`, `data:` or `tel:`,
/// after an opening bracket or quote) and e-mail addresses (an `@` with
/// something on both sides).
///
/// Input: the line. Returns their byte ranges in the line, whole words
/// between whitespace (from a link's `(` when the word holds `](`).
fn address_words(line: &str) -> Vec<Range<usize>> {
    let mut ranges = Vec::new();
    let mut start: Option<usize> = None;
    let check = |from: usize, to: usize, ranges: &mut Vec<Range<usize>>| {
        // A link's text glued to its target ("file](https://…)") stays: only
        // the target is the address.
        let from = from + line[from..to].rfind("](").map_or(0, |at| at + 1);
        let word = &line[from..to];
        let core = word.trim_start_matches(['<', '(', '[', '"', '\'']);
        let starts_with = |prefix: &str| core.get(..prefix.len()).is_some_and(|head| head.eq_ignore_ascii_case(prefix));
        let address = core.contains("://")
            || ["www.", "mailto:", "cid:", "file:", "data:", "tel:"].iter().any(|prefix| starts_with(prefix))
            || core.find('@').is_some_and(|at| at > 0 && at + 1 < core.len());
        if address {
            ranges.push(from..to);
        }
    };
    for (offset, c) in line.char_indices() {
        if c.is_whitespace() {
            if let Some(from) = start.take() {
                check(from, offset, &mut ranges);
            }
        } else if start.is_none() {
            start = Some(offset);
        }
    }
    if let Some(from) = start {
        check(from, line.len(), &mut ranges);
    }
    ranges
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The kinds of a draft's lines.
    ///
    /// Inputs: the draft and the signature. Returns one kind per line.
    fn kinds(text: &str, signature: Option<&str>) -> Vec<LineKind> {
        classify(text, &split_lines(text), signature)
    }

    /// The searched text, parts joined by `|`.
    ///
    /// Input: the one-line text. Returns the parts.
    fn searched(text: &str) -> String {
        plain_text(text).into_iter().map(|range| &text[range]).collect::<Vec<_>>().join("|")
    }

    #[test]
    fn lines_lose_their_line_breaks() {
        let text = "a\r\nb\n\nc";
        let lines: Vec<&str> = split_lines(text).into_iter().map(|range| &text[range]).collect();
        assert_eq!(lines, ["a", "b", "", "c"]);
    }

    #[test]
    fn the_core_s_reply_is_own_text_then_attribution_then_quote() {
        use LineKind::{Attribution, Own, Quote};
        let draft = "Hi\n\nAnna <a@x.io> wrote:\n\n> one\n>\n  >> two";
        assert_eq!(kinds(draft, None), [Own, Own, Attribution, Own, Quote, Quote, Quote]);
    }

    #[test]
    fn a_colon_line_above_a_quote_without_a_name_or_verb_is_the_user_s() {
        use LineKind::{Own, Quote};
        assert_eq!(kinds("See the list:\n> a", None), [Own, Quote]);
        assert_eq!(kinds("Anna wrote:\nno quote", None), [Own, Own]);
    }

    #[test]
    fn a_forwarded_header_ends_the_user_s_text() {
        use LineKind::{Forwarded, Own};
        let draft = "Look\n---------- Forwarded message ---------\nFrom: A\nmore";
        assert_eq!(kinds(draft, None), [Own, Forwarded, Forwarded, Forwarded]);
        let outlook = "Look\n\n**From:** Anna\n**Sent:** Monday\nbody";
        assert_eq!(kinds(outlook, None), [Own, Own, Forwarded, Forwarded, Forwarded]);
        assert_eq!(kinds("From: me\nTo: you", None), [Own, Own]);
    }

    #[test]
    fn a_signature_is_its_delimiter_and_lines_or_runs_to_the_next_quote() {
        use LineKind::{Attribution, Own, Quote, Signature};
        let draft = "Hi\n\n-- \nBest,\nGleb\nafter";
        assert_eq!(kinds(draft, Some("Best,\nGleb")), [Own, Own, Signature, Signature, Signature, Own]);
        assert_eq!(kinds(draft, Some("Cheers")), [Own, Own, Signature, Signature, Signature, Signature]);
        let above = "Hi\n-- \nedited\n\nA wrote:\n> q";
        assert_eq!(kinds(above, None), [Own, Signature, Signature, Signature, Attribution, Quote]);
        assert_eq!(kinds("Hi\nBest,\nGleb", Some("Best,\nGleb\n")), [Own, Signature, Signature]);
    }

    #[test]
    fn link_targets_images_and_addresses_are_not_searched() {
        assert_eq!(searched("see [the file](https://x.io/a) ok"), "see [the file]| ok");
        assert_eq!(searched("x ![attachment.png](cid:1) y"), "x | y");
        assert_eq!(searched("![a][1] and ![b]"), " and ");
        assert_eq!(searched("go https://x.io/attachments/1 or www.x.io now"), "go | or | now");
        assert_eq!(searched("mail attachments@acme.com, @Anna"), "mail | @Anna");
        assert_eq!(searched("open ](unclosed attachment"), "open ]");
        assert_eq!(searched("no ![ close"), "no ![ close");
    }

    #[test]
    fn header_labels_read_markdown_emphasis_and_spaces() {
        assert!(has_label("**From:** Anna", FROM_LABELS));
        assert!(has_label("Objet : Devis", SUBJECT_LABELS));
        assert!(has_label("Тема: Счёт", SUBJECT_LABELS));
        assert!(!has_label("Fromage: yes", FROM_LABELS));
        assert!(!has_label("Datum ohne Doppelpunkt", DATE_LABELS));
    }
}
