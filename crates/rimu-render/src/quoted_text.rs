//! Whether a quoted message is one the conversation has.
//!
//! A conversation is copied without the messages its mails quote, unless one
//! is nowhere else in it. That must not lose a word: a quote counts as a
//! message of the conversation only when one of them has the quoted text in
//! one piece, whole lines or sentences of it. A word more, less
//! or other (an answer written into the quoted text, a warning a mail server
//! added) makes the whole quote another one.
//!
//! The same text differs from mail to mail in its line breaks, quote marks,
//! and punctuation, so words are compared: runs of letters and digits in lower
//! case, a number with its signs (`-1.5`, `$20`, `> 10`, `10:30`). The
//! addresses in a line, shown or behind a link, must stand between the same
//! words in the other message, without their tracking parameters. A line that
//! has none may lack them, as plain text does. A line with neither (a lone
//! "?") counts as not found. The pictures of a quote ([`Picture`]) must be
//! those of the other message, between the same words; a quote without any may
//! lack them.

use std::ops::RangeInclusive;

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

/// Stands in a line for each picture. It is not text: see [`without_picture_marks`].
pub(crate) const PICTURE_MARK: char = '\u{f8ff}';

/// Characters inside words that show nothing.
const INVISIBLE: &[char] = &['\u{ad}', '\u{200b}', '\u{200c}', '\u{200d}', '\u{2060}', '\u{feff}'];

/// A picture, as far as it can be told from another one.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Picture {
    /// One with this digest, or at this address.
    Known(String),
    /// One the mail names by this content id and does not hold.
    Absent(String),
}

/// What one message says itself, without the messages it quotes.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct OwnText {
    /// Its words, each with a space before it, and one at the end.
    words: String,
    /// Where its lines and sentences start and end: indexes in `words` of the
    /// space there.
    edges: Vec<usize>,
    /// The web addresses it shows or links to, in order, each with the index
    /// in `words` of the space it stands at.
    addresses: Vec<(usize, String)>,
    /// Its pictures in order, each with such an index.
    pictures: Vec<(usize, Picture)>,
}

impl OwnText {
    /// Reads a message's own text.
    ///
    /// Inputs: its lines, with the address of each link after its text and a
    /// [`PICTURE_MARK`] for each picture, and the pictures.
    pub(crate) fn new(lines: &[String], pictures: &[Picture]) -> OwnText {
        let mut words = String::from(" ");
        let mut edges = vec![0];
        let mut addresses: Vec<(usize, String)> = Vec::new();
        let mut places: Vec<(usize, Picture)> = Vec::new();
        for line in Line::all(lines, pictures) {
            let at = words.len() - 1;
            places.extend(line.pictures.iter().map(|(before, one)| (at + length(&line.words[..*before]), one.clone())));
            edges.extend(line.sentences.iter().map(|&before| at + length(&line.words[..before])));
            addresses.extend(line.addresses.into_iter().map(|(before, url)| (at + length(&line.words[..before]), url)));
            for word in line.words {
                words.push_str(&word);
                words.push(' ');
            }
            edges.push(words.len() - 1);
        }
        edges.dedup();
        OwnText { words, edges, addresses, pictures: places }
    }

    /// Whether the message has these lines in one piece. They may be wrapped
    /// otherwise, but the first starts and the last ends where a line or a
    /// sentence of the message does.
    fn has(&self, lines: &[Line]) -> bool {
        let has_text = lines.iter().any(|line| !line.words.is_empty() || !line.addresses.is_empty());
        self.edges.iter().any(|&start| {
            let mut pictures = Vec::new();
            let place = Place { word: start, address: 0 };
            let end = lines.iter().try_fold(place, |from, line| self.after(line, from, &mut pictures));
            end.is_some_and(|end| {
                self.edges.contains(&end.word) && self.has_pictures(&pictures, has_text, start..=end.word)
            })
        })
    }

    /// The place after a line, if the line stands at a place.
    ///
    /// Inputs: the line, the place, and the list its pictures are added to,
    /// each with the index in `words` where it has to be.
    fn after<'a>(&self, line: &'a Line, from: Place, pictures: &mut Vec<(usize, &'a Picture)>) -> Option<Place> {
        if line.is_sign {
            return None;
        }
        // The number of a list item is not part of the text of an HTML mail.
        let numbers = if line.is_numbered && line.words.len() > 1 { 0..=1 } else { 0..=0 };
        for left_out in numbers {
            let words = &line.words[left_out..];
            let addresses: Vec<(usize, String)> =
                line.addresses.iter().map(|(before, url)| (before.saturating_sub(left_out), url.clone())).collect();
            if let Some(after) = self.after_words(words, &addresses, from) {
                let at = |before: usize| from.word + length(&words[..before.saturating_sub(left_out)]);
                pictures.extend(line.pictures.iter().map(|(before, picture)| (at(*before), picture)));
                return Some(after);
            }
        }
        None
    }

    /// The place after words and addresses, if they stand at a place.
    ///
    /// Inputs: the words, the addresses, each with the number of words before
    /// it, and the place.
    fn after_words(&self, words: &[String], addresses: &[(usize, String)], from: Place) -> Option<Place> {
        let wanted: String = words.iter().map(|word| format!(" {word}")).collect();
        self.words[from.word..].strip_prefix(&wanted)?.starts_with(' ').then_some(())?;
        let address = self.addresses_at(from.word, words, addresses, from.address)?;
        Some(Place { word: from.word + wanted.len(), address })
    }

    /// Whether the pictures of a passage are those of a quote.
    ///
    /// Inputs: the quote's pictures, each with the index in `words` where it
    /// has to be, whether the quote has text too, and where the passage
    /// starts and ends. One right before or after the passage counts: it can
    /// belong to its first or last words.
    fn has_pictures(&self, quoted: &[(usize, &Picture)], has_text: bool, passage: RangeInclusive<usize>) -> bool {
        let own: Vec<&(usize, Picture)> = self.pictures.iter().filter(|(at, _)| passage.contains(at)).collect();
        let is_same = |(own, quote): (&&(usize, Picture), &(usize, &Picture))| {
            // One that is missing cannot be compared, only its place.
            own.0 == quote.0 && (own.1 == *quote.1 || (has_text && matches!(quote.1, Picture::Absent(_))))
        };
        quoted.is_empty() || (own.len() == quoted.len() && own.iter().zip(quoted).all(is_same))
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
/// Inputs: what the quote says ([`said`]), its pictures, and what the other
/// messages say. A quote with neither text nor pictures is not found.
pub(crate) fn is_in_conversation(said: &[String], pictures: &[Picture], others: &[&OwnText]) -> bool {
    let lines: Vec<Line> = Line::all(said, pictures).into_iter().filter(|line| !line.is_rule).collect();
    !lines.is_empty() && others.iter().any(|other| other.has(&lines))
}

/// The lines of a quote without those that introduce it.
///
/// Input: the lines, without the messages quoted inside the quote and written
/// as for [`OwnText::new`]. Returns the lines that are not blank. Of an
/// introduction only the pictures are left.
pub(crate) fn said(quote: &[String]) -> Vec<String> {
    let texts: Vec<String> = quote.iter().map(|line| without_picture_marks(line)).collect();
    let shown: Vec<&String> = texts.iter().filter(|text| !text.trim().is_empty()).collect();
    let mut left = introduction(&shown);
    let mut out = Vec::new();
    for (line, text) in quote.iter().zip(&texts) {
        if left == 0 || text.trim().is_empty() {
            out.push(line.clone());
        } else {
            left -= 1;
            out.push(line.chars().filter(|&c| c == PICTURE_MARK).collect());
        }
    }
    out.retain(|line| !line.trim().is_empty());
    out
}

/// A text without the marks that stand for pictures.
pub(crate) fn without_picture_marks(text: &str) -> String {
    text.replace(PICTURE_MARK, "")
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
    /// The pictures in it, each with the number of words before it.
    pictures: Vec<(usize, Picture)>,
    /// How many words there are up to the end of each sentence.
    sentences: Vec<usize>,
    /// Whether it starts like an item of a numbered list: `2. ` or `2) `.
    is_numbered: bool,
    /// Whether it only draws something: a rule, a bullet, quote marks.
    is_rule: bool,
    /// Whether it says something without words or an address: a lone "?".
    is_sign: bool,
}

impl Line {
    /// Reads lines.
    ///
    /// Inputs: the lines and the pictures that the marks in them stand for,
    /// in order.
    fn all(lines: &[String], pictures: &[Picture]) -> Vec<Line> {
        let mut pictures = pictures.iter().cloned();
        lines.iter().map(|line| Line::of(line, &mut pictures)).collect()
    }

    /// Reads a line, and takes its pictures from those that are left.
    fn of(text: &str, pictures: &mut dyn Iterator<Item = Picture>) -> Line {
        let digits = text.trim_start_matches(|c: char| c == '>' || c.is_whitespace());
        let after = digits.trim_start_matches(|c: char| c.is_ascii_digit());
        let is_numbered = after.len() < digits.len() && (after.starts_with(". ") || after.starts_with(") "));
        let mut line = Line { is_numbered, ..Line::default() };
        let mut has_mark = false;
        let text = without_image_names(text);
        // Quote marks stand apart from the text; `>10` says more than `10`.
        let starts = |part: &&str| part.chars().all(|c| c == '>');
        for part in text.split_whitespace().skip_while(starts) {
            if part.starts_with(PICTURE_MARK) {
                let before = line.words.len();
                line.pictures.extend(pictures.next().map(|picture| (before, picture)));
                continue;
            }
            if part.chars().count() <= 2 && part.chars().all(|c| SIGNS.contains(&c)) {
                line.words.push(part.to_string());
                continue;
            }
            let at = address_start(part).unwrap_or(part.len());
            let (part, address) = part.split_at(at);
            let mut word = String::new();
            let ends_sentence = part
                .trim_end_matches([')', '"', '\'', '\u{201d}', '\u{2019}', '*', '_'])
                .ends_with(['.', '?', '!', '\u{2026}']);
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
                line.sentences.extend("。！？".contains(c).then_some(line.words.len()));
            }
            if !word.is_empty() {
                line.words.push(word);
            }
            // `2.` numbers an item of a list.
            let is_number = line.words.last().is_some_and(|word| word.chars().all(|c| c.is_ascii_digit()));
            line.sentences.extend((ends_sentence && !is_number).then_some(line.words.len()));
            line.addresses.extend((!address.is_empty()).then(|| (line.words.len(), plain_address(address))));
        }
        let has_text = !line.words.is_empty() || !line.addresses.is_empty();
        line.is_sign = !has_text && has_mark;
        line.is_rule = !has_text && !has_mark && line.pictures.is_empty();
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
        is_in_conversation(&said(&lines(quote)), &[], &[&OwnText::new(&lines(message), &[])])
    }

    #[test]
    fn a_quote_is_found_however_it_is_wrapped_and_marked() {
        let message = "Hi Anna,\nthe plan is ready. It has *three* parts: one, two and three.\n\n1. first\n— Tomás";
        assert!(found(
            "On 5 Nov 2026, at 10:00, Tomás <t@fair.example> wrote:\n> Hi Anna,\n> the plan is ready. It has three\n\
             > parts: one,\n> two and three.\n>\n> 1. first\n> — Tomás",
            message
        ));
        let headers = "From: Tomás\nSent: Monday\nTo: Anna\nSubject: Plan\n\n";
        assert!(found(&format!("{headers}the plan is ready. It has three parts:\none, two and three."), message));
        assert!(found("On 5 Nov 2026, Tomás wrote:\n> the plan is ready.", message), "one sentence");
        assert!(found("三つあります。", "計画はできました。三つあります。以上"), "one sentence");
        assert!(found("1. Boxes\n2. Labels for\nthe boxes", "Boxes\nLabels for the boxes"), "a list of an HTML mail");
        assert!(found("Thanks.\nSee you", "Thanks.\nBye.\nThanks.\nSee you"), "the second time");
        assert!(found("今日は\n良い天気", "今日は良い\n天気"), "a line can break anywhere");
    }

    #[test]
    fn a_word_left_out_keeps_the_quote() {
        let message = "We must not ship on Friday.";
        for quote in ["We must\nship on Friday.", "We must\nnot ship", "ship on Friday.", "We must\n…\nship on Friday."]
        {
            assert!(!found(quote, message), "{quote}");
        }
        assert!(found("We must\nnot ship\non Friday.", message));
        assert!(!found("Monday.\nFriday.", "Monday.\nNot Tuesday.\nFriday."), "a line left out");
        assert!(!found("1. Boxes\n2. Labels", "Boxes\n3\nLabels"));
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
        assert!(found("Tuesday room\n<https://meet.example/new>\nRoom https://a.example", rooms));
        assert!(found("Monday room\nTuesday room", rooms), "plain text without the addresses");
        assert!(found("https://meet.example/old\nTuesday room", "https://meet.example/old\nTuesday room"));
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

    /// Whether a message has a quote. In both, `<west>` is a picture, and
    /// `<absent>` one the mail does not hold.
    fn found_with_pictures(quote: &str, message: &str) -> bool {
        let read = |text: &str| -> (Vec<String>, Vec<Picture>) {
            let mut pictures = Vec::new();
            let mut out = String::new();
            for part in text.split_inclusive('>') {
                let (before, picture) = part.split_once('<').unwrap_or((part, ""));
                out.push_str(before);
                if let Some(name) = picture.strip_suffix('>') {
                    out.extend([' ', PICTURE_MARK, ' ']);
                    let is_absent = name == "absent";
                    pictures.push(if is_absent { Picture::Absent(name.into()) } else { Picture::Known(name.into()) });
                }
            }
            (lines(&out), pictures)
        };
        let ((quote, quoted), (message, own)) = (read(quote), read(message));
        is_in_conversation(&said(&quote), &quoted, &[&OwnText::new(&message, &own)])
    }

    #[test]
    fn another_picture_keeps_the_quote() {
        for introduction in ["", "On 5 Nov 2026, Mira wrote:\n"] {
            for text in ["Look ", "Look\n", ""] {
                let found = |quote: &str, message: &str| {
                    found_with_pictures(&format!("{introduction}{text}{quote}"), &format!("{text}{message}"))
                };
                assert!(found("<west>", "<west>") && found("<absent>", "<absent>"), "{text}");
                assert!(!found("<west>", "<west><east>") && !found("<west>", "<east><west>"), "{text}");
                assert!(!found("<west>", "<east>") && !found("<west>", "") && !found("<absent>", ""), "{text}");
                assert!(!found("<west><west>", "<west>") && !found("<west><east>", "<east><west>"), "{text}");
                assert_eq!(found("<absent>", "<west>"), !text.is_empty(), "{text}");
                assert!(!found("<west>", "<absent>"), "{text}");
            }
        }
        assert!(!found_with_pictures("<logo>\nOn 5 Nov 2026, Mira wrote:\nLook", "Look"), "one in the introduction");
        assert!(!found_with_pictures("? <west>", "<west>"));
    }

    #[test]
    fn pictures_that_changed_places_keep_the_quote() {
        let message = "<logo>\nEntrance\n<west>\nExit\n<east>\nBye.";
        for same in [message, "Entrance\nExit"] {
            assert!(found_with_pictures(same, message), "{same}");
        }
        for changed in [
            "Entrance <east>\nExit <west>",
            "Entrance <east>\nExit <east>",
            "Entrance <west>\nExit <west>",
            "Entrance <west><east>\nExit",
            "Entrance\nExit <east>",
            "Entrance <west>\nExit",
            // Whether the picture before or after belongs to it is not known.
            "Entrance <west>\nExit <east>\nBye.",
            "Exit <east>\nBye. <east>",
            "Entrance <west>\nExit <east>\nBye. <east>",
        ] {
            assert!(!found_with_pictures(changed, message), "{changed}");
        }
        let message = "Entrance <west>\nExit <east>";
        assert!(found_with_pictures(message, message));
        assert!(!found_with_pictures("Entrance <west>\nExit", message), "the last one left out");
        assert!(!found_with_pictures("Entrance\nExit <east>", message), "the first one left out");
        assert!(found_with_pictures("1. Entrance <west>\n2. Exit <east>", message), "a list");
        assert!(!found_with_pictures("1. Entrance <east>\n2. Exit <west>", message), "a list");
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
