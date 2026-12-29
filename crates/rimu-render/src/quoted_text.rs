//! Whether a quoted message is one the conversation has.
//!
//! Copying a conversation leaves out the earlier messages each mail quotes.
//! That must not lose a word: a quote is left out only when every line of it
//! is found, in order, in one other message. A line that is not (an answer
//! written between the quoted lines, a message nobody else has) keeps the
//! whole quote.
//!
//! The same text differs from mail to mail in its line breaks, quote marks,
//! punctuation and links, so only words are compared: runs of letters and
//! digits in lower case. A line with nothing but addresses is compared by
//! them, and one with neither (a lone "?") counts as not found.

use std::collections::HashSet;

use crate::quotes::{is_forward_phrase, starts_with_label, DATE_LABELS, FROM_LABELS, RECIPIENT_LABELS, SUBJECT_LABELS};

/// The most lines the header block above a quoted message may take.
const HEADER_LINES: usize = 60;

/// The most lines a "… wrote:" line may be wrapped over.
const ATTRIBUTION_LINES: usize = 4;

/// Characters inside words that show nothing.
const INVISIBLE: &[char] = &['\u{ad}', '\u{200b}', '\u{200c}', '\u{200d}', '\u{2060}', '\u{feff}'];

/// What one message says itself, without the messages it quotes.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct OwnText {
    /// Its words, each with a space before it, and one at the end.
    words: String,
    /// The web addresses it shows or links to.
    addresses: HashSet<String>,
}

impl OwnText {
    /// Reads a message's own text.
    ///
    /// Inputs: its lines, and the addresses its links go to.
    pub(crate) fn new(lines: &[String], links: impl IntoIterator<Item = String>) -> OwnText {
        let mut words = String::from(" ");
        let mut addresses: HashSet<String> = links.into_iter().map(|link| plain_address(&link)).collect();
        for line in lines {
            let line = Line::of(line);
            for word in line.words {
                words.push_str(&word);
                words.push(' ');
            }
            addresses.extend(line.addresses);
        }
        OwnText { words, addresses }
    }

    /// Whether the message has every one of these lines, in their order.
    fn has(&self, lines: &[Line]) -> bool {
        let mut from = 0;
        lines.iter().all(|line| {
            if line.words.is_empty() {
                return !line.addresses.is_empty()
                    && line.addresses.iter().all(|address| self.addresses.contains(address));
            }
            let mut find = |words: &[String]| {
                let wanted = format!(" {} ", words.join(" "));
                self.words[from..].find(&wanted).map(|at| from += at + wanted.len() - 1).is_some()
            };
            // The number of a list item is not part of the text of an HTML mail.
            find(&line.words)
                || (line.words.len() > 1 && line.words[0].chars().all(|c| c.is_ascii_digit()) && find(&line.words[1..]))
        })
    }
}

/// Whether one of the other messages has all a quote says.
///
/// Inputs: the lines of the quote, without the messages quoted inside it,
/// and what the other messages say. The lines that introduce the quote are
/// not compared. A quote without any words is not found.
pub(crate) fn is_in_conversation(quote: &[String], others: &[&OwnText]) -> bool {
    let shown: Vec<&String> = quote.iter().filter(|line| !line.trim().is_empty()).collect();
    let lines: Vec<Line> =
        shown[introduction(&shown)..].iter().map(|line| Line::of(line)).filter(|line| !line.is_rule).collect();
    !shown.is_empty() && others.iter().any(|other| other.has(&lines))
}

/// How many lines introduce a quoted message: "On … wrote:", or a header
/// block, with or without an "Original Message" rule above.
///
/// Input: the quote's lines, none of them blank.
pub(crate) fn introduction(lines: &[&String]) -> usize {
    let lower: Vec<String> =
        lines.iter().take(HEADER_LINES).map(|line| line.replace('\u{a0}', " ").trim().to_lowercase()).collect();
    let is_rule = |line: &String| (line.starts_with("--") && line.ends_with("--")) || is_forward_phrase(line);
    let start = usize::from(lower.first().is_some_and(is_rule));
    if lower.get(start).is_some_and(|line| starts_with_label(line, FROM_LABELS)) {
        let (mut has_date, mut has_subject) = (false, false);
        for (index, line) in lower.iter().enumerate().skip(start) {
            let is_date = starts_with_label(line, DATE_LABELS);
            let is_subject = starts_with_label(line, SUBJECT_LABELS);
            if has_date && has_subject && !is_date && !is_subject && !starts_with_label(line, RECIPIENT_LABELS) {
                return index;
            }
            has_date |= is_date;
            has_subject |= is_subject;
        }
        return if has_date && has_subject { lower.len() } else { start };
    }
    let says_who = |line: &String| line.contains('@') || line.chars().any(|c| c.is_numeric());
    let end = lower.iter().skip(start).take(ATTRIBUTION_LINES).position(|line| line.ends_with([':', '：']));
    match end {
        Some(end) if lower[start..=start + end].iter().any(says_who) => start + end + 1,
        Some(_) | None => start,
    }
}

/// One line for comparing.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct Line {
    /// Its words in lower case; a character of Chinese, Japanese or Korean,
    /// whose lines break anywhere, is a word of its own, as is an emoji.
    words: Vec<String>,
    /// The web addresses in it.
    addresses: Vec<String>,
    /// Whether it only draws something: a rule, a bullet, quote marks.
    is_rule: bool,
}

impl Line {
    /// Reads a line.
    fn of(text: &str) -> Line {
        let mut line = Line::default();
        let mut has_mark = false;
        for part in without_image_names(text).split_whitespace() {
            let at = address_start(part).unwrap_or(part.len());
            let (part, address) = part.split_at(at);
            line.addresses.extend((!address.is_empty()).then(|| plain_address(address)));
            let mut word = String::new();
            for c in part.chars().filter(|c| !INVISIBLE.contains(c)) {
                let stands_alone = is_unspaced(c) || is_picture(c);
                if c.is_alphanumeric() && !stands_alone {
                    word.extend(c.to_lowercase());
                    continue;
                }
                if !word.is_empty() {
                    line.words.push(std::mem::take(&mut word));
                }
                if stands_alone {
                    line.words.push(c.to_string());
                }
                has_mark |= "?!+:;()".contains(c);
            }
            if !word.is_empty() {
                line.words.push(word);
            }
        }
        line.is_rule = line.words.is_empty() && line.addresses.is_empty() && !has_mark;
        line
    }
}

/// A line without the names mail programs write for pictures in plain text:
/// `[image: a.png]`, `[cid:a@x]`.
fn without_image_names(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(start) = rest.find('[') {
        let inside = rest[start + 1..].to_lowercase();
        let end = rest[start..].find(']');
        match end {
            Some(end) if inside.starts_with("image:") || inside.starts_with("cid:") => {
                out.push_str(&rest[..start]);
                rest = &rest[start + end + 1..];
            }
            Some(_) | None => {
                out.push_str(&rest[..=start]);
                rest = &rest[start + 1..];
            }
        }
    }
    out + rest
}

/// Where a web address starts in a word, if it holds one.
fn address_start(word: &str) -> Option<usize> {
    let lower = word.to_ascii_lowercase();
    ["http://", "https://", "mailto:", "www."].iter().filter_map(|start| lower.find(start)).min()
}

/// An address without what a sentence or a mail program puts around it.
fn plain_address(address: &str) -> String {
    let trimmed = address.trim().trim_end_matches(['>', ')', ']', '.', ',', ';', ':', '!', '?', '"', '\'', '/', '*']);
    trimmed.trim_start_matches("mailto:").to_string()
}

/// Whether a character is written without spaces between words.
fn is_unspaced(c: char) -> bool {
    matches!(c, '\u{3040}'..='\u{30ff}' | '\u{3400}'..='\u{9fff}' | '\u{ac00}'..='\u{d7af}' | '\u{f900}'..='\u{faff}'
        | '\u{e00}'..='\u{e7f}' | '\u{20000}'..='\u{3ffff}')
}

/// Whether a character is an emoji or another sign that says something.
fn is_picture(c: char) -> bool {
    matches!(c, '\u{2600}'..='\u{27bf}' | '\u{1f000}'..='\u{1faff}')
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Lines as the comparison takes them.
    fn lines(text: &str) -> Vec<String> {
        text.lines().map(String::from).collect()
    }

    /// Whether a message with this text has a quote.
    fn found(quote: &str, message: &str) -> bool {
        is_in_conversation(&lines(quote), &[&OwnText::new(&lines(message), [])])
    }

    #[test]
    fn a_quote_is_found_however_it_is_wrapped_and_marked() {
        let message = "Hi Anna,\nthe plan is ready. It has *three* parts: one, two and three.\n\n1. first\n— Tomás";
        assert!(found(
            "On 5 Nov 2026, at 10:00, Tomás <t@fair.example> wrote:\n> Hi Anna,\n> the plan is ready. It has three\n\
             > parts: one,\n> two and three.\n>\n> 1. first\n> — Tomás",
            message
        ));
        assert!(found("From: Tomás\nSent: Monday\nTo: Anna\nSubject: Plan\n\nthe plan is ready.", message));
        assert!(found("2. the plan is ready", message), "the number of a list item");
        assert!(found("今日は\n良い天気", "今日は良い天気です"), "a line can break anywhere");
    }

    #[test]
    fn a_line_nobody_else_wrote_keeps_the_quote() {
        let message = "Shall we meet on Monday?\nYes or no?\nThe room is free. https://x.example/room";
        for answer in ["Tuesday is better", "Yes", "👍", "?", "+1", "https://x.example/other"] {
            let quote =
                format!("On 5 Nov, A wrote:\nShall we meet on Monday?\nYes or no?\n{answer}\nThe room is free.");
            assert!(!found(&quote, message), "{answer}");
        }
        assert!(found("The room is free.\n<https://x.example/room>", message));
        assert!(!found("The room is free.\nShall we meet on Monday?", message), "another order");
        assert!(!found("", message));
    }

    #[test]
    fn the_lines_that_introduce_a_quote_are_known() {
        let count = |text: &str| introduction(&lines(text).iter().collect::<Vec<_>>());
        assert_eq!(count("On Mon, 5 Nov 2026 at 10:00, Anna Berg\n<a@fair.example> wrote:\nHi"), 2);
        assert_eq!(count("-----Original Message-----\nFrom: A\nSent: B\nTo: C;\nD\nSubject: E\nCc: F\nHi"), 7);
        assert_eq!(count("---------- Forwarded message ---------\nFrom: A\nDate: B\nSubject: C\nTo: D\nHi"), 5);
        assert_eq!(count("From: here to there\nit is far"), 0);
        assert_eq!(count("Hi\nHere is the list:\none"), 0);
    }
}
