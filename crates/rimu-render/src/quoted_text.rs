//! Whether a quoted message is one the conversation has.
//!
//! A conversation is copied without the messages its mails quote, unless one
//! is nowhere else in it. That must not lose a word: a quote counts as a
//! message of the conversation only when every line of it is found, in order,
//! in one of them. A line that is not (an answer written into the quoted
//! text, a warning a mail server added) makes the whole quote another one.
//!
//! The same text differs from mail to mail in its line breaks, quote marks,
//! and punctuation, so words are compared: runs of letters and digits in lower
//! case, a number with its signs (`-1.5`, `$20`, `> 10`, `10:30`). The
//! addresses in a line, shown or behind a link, must stand between the same
//! words in the other message, without their tracking parameters. A line that
//! has none may lack them, as plain text does. A line with neither (a lone "?") counts as not
//! found, and so does a quote with more pictures than the message.

use crate::links::clean_link;
use crate::quotes::{is_forward_phrase, starts_with_label, DATE_LABELS, FROM_LABELS, RECIPIENT_LABELS, SUBJECT_LABELS};

/// The most lines the header block above a quoted message may take.
const HEADER_LINES: usize = 60;

/// The most lines a "… wrote:" line may be wrapped over.
const ATTRIBUTION_LINES: usize = 4;

/// Signs that change what the number next to them says, also with a space
/// between.
const SIGNS: &[char] = &[
    '<', '>', '=', '+', '%', '$', '€', '£', '¥', '\u{b1}', '\u{2030}', '\u{2212}', '\u{2248}', '\u{2260}', '\u{2264}',
    '\u{2265}',
];

/// Characters inside words that show nothing.
const INVISIBLE: &[char] = &['\u{ad}', '\u{200b}', '\u{200c}', '\u{200d}', '\u{2060}', '\u{feff}'];

/// What one message says itself, without the messages it quotes.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct OwnText {
    /// Its words, each with a space before it, and one at the end.
    words: String,
    /// The web addresses it shows or links to, in order, each with the index
    /// in `words` of the space it stands at.
    addresses: Vec<(usize, String)>,
    /// How many pictures it has.
    pictures: usize,
}

impl OwnText {
    /// Reads a message's own text.
    ///
    /// Inputs: its lines, with the address of each link after its text, and
    /// how many pictures it has.
    pub(crate) fn new(lines: &[String], pictures: usize) -> OwnText {
        let mut words = String::from(" ");
        let mut addresses: Vec<(usize, String)> = Vec::new();
        for line in lines {
            let line = Line::of(line);
            let at = words.len() - 1;
            addresses.extend(line.addresses.into_iter().map(|(before, url)| (at + length(&line.words[..before]), url)));
            for word in line.words {
                words.push_str(&word);
                words.push(' ');
            }
        }
        OwnText { words, addresses, pictures }
    }

    /// Whether the message has every one of these lines, in their order.
    fn has(&self, lines: &[Line]) -> bool {
        let mut from = Place::default();
        lines.iter().all(|line| {
            let mut found = self.find(&line.words, &line.addresses, from).map(|(_, end)| end);
            if found.is_none() && line.is_numbered && line.words.len() > 1 {
                // The number of a list item is not part of the text of an HTML
                // mail. Where the message has another number, that one counts.
                let has_number = |at: usize| self.words[..at].ends_with(|c: char| c.is_ascii_digit());
                let addresses: Vec<(usize, String)> =
                    line.addresses.iter().map(|(before, url)| (before.saturating_sub(1), url.clone())).collect();
                found = self
                    .find(&line.words[1..], &addresses, from)
                    .filter(|&(start, _)| !has_number(start))
                    .map(|(_, end)| end);
            }
            from = found.unwrap_or(from);
            found.is_some()
        })
    }

    /// Looks for a line from a place on.
    ///
    /// Inputs: its words, its addresses, each with the number of words before
    /// it, and the place. A line without words has to be right there. Returns
    /// where it starts and the place after it.
    fn find(&self, words: &[String], addresses: &[(usize, String)], from: Place) -> Option<(usize, Place)> {
        if words.is_empty() {
            let address = self.addresses_at(from.word, words, addresses, from.address)?;
            return (!addresses.is_empty()).then_some((from.word, Place { address, ..from }));
        }
        let wanted = format!(" {} ", words.join(" "));
        let mut search = from.word;
        while let Some(start) = self.words[search..].find(&wanted).map(|at| search + at) {
            if let Some(address) = self.addresses_at(start, words, addresses, from.address) {
                return Some((start, Place { word: start + wanted.len() - 1, address }));
            }
            search = start + 1;
        }
        None
    }

    /// Whether the addresses of a line stand where its words were found.
    ///
    /// Inputs: where the words start, the words, their addresses, and the
    /// first address that may count. Returns the first one after them.
    fn addresses_at(
        &self,
        start: usize,
        words: &[String],
        addresses: &[(usize, String)],
        first: usize,
    ) -> Option<usize> {
        let mut next = first;
        for (before, url) in addresses {
            let at = start + length(&words[..*before]);
            next = next.max(self.addresses.partition_point(|(place, _)| *place < at));
            let here = self.addresses[next..].iter().take_while(|(place, _)| *place == at);
            next += here.map(|(_, own)| own).position(|own| own == url)? + 1;
        }
        Some(next)
    }
}

/// How far a message was compared.
#[derive(Debug, Clone, Copy, Default)]
struct Place {
    /// The index in [`OwnText::words`] of the space after the last word found.
    word: usize,
    /// The first of [`OwnText::addresses`] that was not found yet.
    address: usize,
}

/// How long words are in [`OwnText::words`], each with a space.
fn length(words: &[String]) -> usize {
    words.iter().map(|word| word.len() + 1).sum()
}

/// Whether one of the other messages has all a quote says.
///
/// Inputs: the lines of the quote, without the messages quoted inside it and
/// written as for [`OwnText::new`], how many pictures it has, and what the
/// other messages say. The lines that introduce the quote are
/// not compared. A quote without any words is not found.
pub(crate) fn is_in_conversation(quote: &[String], pictures: usize, others: &[&OwnText]) -> bool {
    let shown: Vec<&String> = quote.iter().filter(|line| !line.trim().is_empty()).collect();
    let lines: Vec<Line> =
        shown[introduction(&shown)..].iter().map(|line| Line::of(line)).filter(|line| !line.is_rule).collect();
    !shown.is_empty() && others.iter().any(|other| pictures <= other.pictures && other.has(&lines))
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
    /// The web addresses in it, each with the number of words before it.
    addresses: Vec<(usize, String)>,
    /// Whether it starts like an item of a numbered list: `2. ` or `2) `.
    is_numbered: bool,
    /// Whether it only draws something: a rule, a bullet, quote marks.
    is_rule: bool,
}

impl Line {
    /// Reads a line.
    fn of(text: &str) -> Line {
        let digits = text.trim_start_matches(|c: char| c == '>' || c.is_whitespace());
        let after = digits.trim_start_matches(|c: char| c.is_ascii_digit());
        let is_numbered = after.len() < digits.len() && (after.starts_with(". ") || after.starts_with(") "));
        let mut line = Line { is_numbered, ..Line::default() };
        let mut has_mark = false;
        let text = without_image_names(text);
        // Quote marks stand apart from the text; `>10` says more than `10`.
        let starts = |part: &&str| part.chars().all(|c| c == '>');
        for part in text.split_whitespace().skip_while(starts) {
            if part.chars().count() <= 2 && part.chars().all(|c| SIGNS.contains(&c)) {
                line.words.push(part.to_string());
                continue;
            }
            let at = address_start(part).unwrap_or(part.len());
            let (part, address) = part.split_at(at);
            let mut word = String::new();
            let part: Vec<char> = part.chars().filter(|c| !INVISIBLE.contains(c)).collect();
            for (index, &c) in part.iter().enumerate() {
                let stands_alone = is_unspaced(c) || is_picture(c);
                if (c.is_alphanumeric() && !stands_alone) || is_part_of_number(&part, index) {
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
            line.addresses.extend((!address.is_empty()).then(|| (line.words.len(), plain_address(address))));
        }
        line.is_rule = line.words.is_empty() && line.addresses.is_empty() && !has_mark;
        line
    }
}

/// Whether a sign belongs to the number next to it, whose value it changes:
/// `1.5`, `10:30`, `-5`, `$20`, `20%`.
///
/// Inputs: the characters of a part of a line without spaces, and which one.
fn is_part_of_number(part: &[char], index: usize) -> bool {
    let is_digit = |at: Option<usize>| at.and_then(|at| part.get(at)).is_some_and(|c| c.is_numeric());
    let (before, after) = (is_digit(index.checked_sub(1)), is_digit(Some(index + 1)));
    match part[index] {
        '.' | ',' | ':' | '/' | '\'' | '\u{2019}' => before && after,
        '-' | '~' | '#' => after,
        c if SIGNS.contains(&c) => before || after,
        // Any other sign is punctuation.
        _ => false,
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
    if lower.starts_with("tel:") {
        return Some(0);
    }
    ["http://", "https://", "mailto:", "www."].iter().filter_map(|start| lower.find(start)).min()
}

/// An address without its tracking parameters, its scheme, and what a
/// sentence or a mail program puts around it.
fn plain_address(address: &str) -> String {
    let trimmed = address.trim().trim_end_matches(['>', ')', ']', '.', ',', ';', ':', '!', '?', '"', '\'', '/', '*']);
    let cleaned = clean_link(trimmed).url;
    let bare = ["https://", "http://", "mailto:"].iter().find_map(|scheme| cleaned.strip_prefix(scheme));
    bare.unwrap_or(&cleaned).trim_end_matches('/').to_string()
}

/// Whether the text of a link shows where it goes, so that comparing the
/// text compares the address.
///
/// Inputs: the text and the address.
pub(crate) fn shows_address(text: &str, address: &str) -> bool {
    let compared = |text: &str| -> String { text.chars().filter(|c| !c.is_whitespace()).collect() };
    let address = plain_address(address);
    compared(text).contains(compared(address.trim_start_matches("tel:")).as_str())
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
        is_in_conversation(&lines(quote), 0, &[&OwnText::new(&lines(message), 0)])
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
    fn a_changed_number_keeps_the_quote() {
        assert!(!found("10 seats are available.", "8 seats are available."));
        assert!(!found("10. seats", "8. seats"));
        assert!(found("8 seats are available.", "8 seats are available."));
        for (quoted, sent) in
            [("$20", "€20"), ("-5", "5"), ("1", "1.5"), ("10:30", "10:45"), ("1.5", "1,5"), ("20%", "20"), ("+1", "1")]
        {
            assert!(!found(&format!("It is {quoted} now"), &format!("It is {sent} now")), "{quoted} for {sent}");
        }
        assert!(found("It is (20) now.", "It is 20, now"));
        for sign in ["<", ">", "\u{2264}", "\u{2265}", "=", "~", "\u{b1}", "+", "$"] {
            for signed in [format!("{sign}10"), format!("{sign} 10")] {
                let quote = format!("The limit is {signed} seats.");
                assert!(sign == "~" && signed.contains(' ') || !found(&quote, "The limit is 10 seats."), "{signed}");
                assert!(found(&quote, &quote), "{signed}");
            }
        }
        assert!(
            found("> The limit is 10 seats.\n> > 8 are taken", "The limit is 10 seats.\n8 are taken"),
            "quote marks"
        );
    }

    #[test]
    fn a_changed_address_keeps_the_quote() {
        let message = "The room link is https://meet.example/old?utm_source=a.";
        assert!(!found("The room link is https://meet.example/new", message));
        assert!(found("The room link is <http://meet.example/old/>", message));
        let rooms =
            "Monday room https://meet.example/old\nTuesday room https://meet.example/new\nRoom https://a.example\n\
                     Room https://b.example or https://c.example";
        assert!(found(rooms, rooms));
        assert!(found("Tuesday room\n<https://meet.example/new>\nRoom https://b.example", rooms));
        assert!(found("Monday room\nTuesday room", rooms), "plain text without the addresses");
        for changed in [
            "Monday room https://meet.example/new",
            "Monday room\n<https://meet.example/new>\nTuesday room",
            "Room https://c.example or https://b.example",
            "https://meet.example/new Tuesday room",
        ] {
            assert!(!found(changed, rooms), "{changed}");
        }
        assert!(shows_address("anna@fair.example", "mailto:anna@fair.example"));
        assert!(!shows_address("https://meet.example/old", "https://meet.example/new"));
    }

    #[test]
    fn a_picture_more_keeps_the_quote() {
        let message = OwnText::new(&lines("Look"), 1);
        assert!(is_in_conversation(&lines("Look"), 1, &[&message]));
        assert!(!is_in_conversation(&lines("Look"), 2, &[&message]));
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
