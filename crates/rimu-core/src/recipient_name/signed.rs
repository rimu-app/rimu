//! The name a person signed their message with: the last line of their own
//! text, when it is a short name that agrees with their display name or
//! address.
//!
//! Which lines are their own is decided by the rules the missing-attachment
//! check uses for a draft (`attachment_mention::own_markdown`): quoted
//! lines, the line that introduces them, a `-- ` signature and a forwarded
//! message are not. Reading stops at the first of those. The work is linear
//! in the message's length.

use super::words::{capitalise, is_apostrophe, is_marker, is_name_letter, shares_start};

/// Words a message closes with before the name, lower-case: "Thanks, Anna".
/// They are taken off when a comma or an exclamation mark follows them, and
/// a last line that is only one of them is not a name.
const CLOSINGS: &[&str] = &[
    "thanks",
    "thank you",
    "many thanks",
    "thanks a lot",
    "thanks again",
    "thx",
    "best",
    "best regards",
    "best wishes",
    "all the best",
    "regards",
    "kind regards",
    "warm regards",
    "cheers",
    "sincerely",
    "yours",
    "yours sincerely",
    "yours truly",
    "cordially",
    "take care",
    "talk soon",
    "mit freundlichen grüßen",
    "viele grüße",
    "liebe grüße",
    "beste grüße",
    "gruß",
    "danke",
    "vielen dank",
    "mfg",
    "lg",
    "cordialement",
    "bien cordialement",
    "merci",
    "bien à vous",
    "amicalement",
    "salutations",
    "saludos",
    "un saludo",
    "gracias",
    "atentamente",
    "grazie",
    "cordiali saluti",
    "saluti",
    "a presto",
    "obrigado",
    "obrigada",
    "abraços",
    "atenciosamente",
    "cumprimentos",
    "groeten",
    "groetjes",
    "met vriendelijke groet",
    "bedankt",
    "спасибо",
    "с уважением",
    "всего доброго",
    "с наилучшими пожеланиями",
];

/// The most words a signed name has.
const MAX_WORDS: usize = 3;

/// The first name a person signed their message with.
///
/// Inputs: their message as Markdown or plain text, the words of their
/// display name as written, and the part of their address before the `@`
/// (`None` when the address has none). Returns the first word of the last
/// line of their own text, capitalised, when that line is a name of at most
/// three words and its first word starts like a word of the display name or
/// a part of the address (see [`shares_start`]); `None` otherwise.
pub(crate) fn signed_first(answered: &str, display_words: &[&str], local_part: Option<&str>) -> Option<String> {
    let name = sign_off_name(last_own_line(answered)?)?;
    let first = name.split_whitespace().next()?;
    let lower = first.to_lowercase();
    if is_marker(&lower) {
        return None;
    }
    let address_parts = local_part.unwrap_or("").split([' ', '.', '_', '-', '+']);
    let known = display_words
        .iter()
        .copied()
        .chain(address_parts)
        .any(|part| !part.is_empty() && shares_start(&lower, &part.to_lowercase()));
    known.then(|| capitalise(first))
}

/// The last line with text among a message's own lines before its first
/// quote, attribution line, signature delimiter or forwarded header.
///
/// Input: the message. Returns the line, a slice of the message; `None`
/// when no line with text comes before the stop.
fn last_own_line(answered: &str) -> Option<&str> {
    // The own lines come back in order without the others, so the first
    // line of the message that is not the next own line is where to stop.
    let own = crate::attachment_mention::own_markdown(answered, None);
    let mut own_lines = own.split('\n');
    let mut last = None;
    for line in answered.split('\n') {
        let line = line.strip_suffix('\r').unwrap_or(line);
        let blank = line.trim().is_empty();
        if blank && last.is_none() {
            // Empty lines at the start are not among the own lines.
            continue;
        }
        if own_lines.next() != Some(line) {
            break;
        }
        if !blank {
            last = Some(line);
        }
    }
    last
}

/// The name on a sign-off line.
///
/// Input: the line. Markdown emphasis and a hard line break's backslash
/// around it, a dash before it ("— Anna"), a closing with its comma or
/// exclamation mark ("Thanks, Anna") and a full stop after it are taken
/// off. Returns what is left when it is one to three words of letters
/// (apostrophes and hyphens allowed inside a word) and not itself a closing;
/// `None` otherwise.
fn sign_off_name(line: &str) -> Option<&str> {
    let is_emphasis = |c: char| c.is_whitespace() || matches!(c, '*' | '_' | '\\');
    let mut text = line.trim_matches(is_emphasis).trim_start_matches(['-', '\u{2013}', '\u{2014}']).trim_start();
    if let Some((before, after)) = text.split_once([',', '!', '\u{ff0c}']) {
        if is_closing(before) {
            text = after;
        }
    }
    let text = text.trim_matches(is_emphasis).trim_end_matches(['.', '!']).trim_matches(is_emphasis);
    let mut words = 0;
    for word in text.split_whitespace() {
        words += 1;
        if words > MAX_WORDS || !is_signed_word(word) {
            return None;
        }
    }
    (words > 0 && !is_closing(text)).then_some(text)
}

/// Whether a text is one of the [`CLOSINGS`], letter case ignored.
///
/// Input: the text. Returns `true` when it is.
fn is_closing(text: &str) -> bool {
    CLOSINGS.contains(&text.trim().to_lowercase().as_str())
}

/// Whether a word of a sign-off line can be part of a name: letters, with
/// apostrophes and hyphens only between them.
///
/// Input: the word. Returns `true` when it can.
fn is_signed_word(word: &str) -> bool {
    let inner = |c: char| is_apostrophe(c) || c == '-';
    word.chars().all(|c| is_name_letter(c) || inner(c)) && !word.starts_with(inner) && !word.ends_with(inner)
}
