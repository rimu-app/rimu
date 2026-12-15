//! The name on a recipient's address: cleaning it, telling a personal name
//! from a company's or a role's, and putting "Family, Given" in given-name
//! order.
//!
//! Every step reads the display name a bounded number of times.

use super::words::{capitalise, is_apostrophe, is_marker, is_name_letter};

/// Titles skipped at the start of a name, lower-case and without the dot.
const HONORIFICS: &[&str] = &["mr", "mrs", "ms", "miss", "mx", "dr", "prof"];

/// What may follow a name after a comma without being a given name,
/// lower-case and without dots ("Anna Petrova, PhD").
const SUFFIXES: &[&str] = &["phd", "md", "mba", "cpa", "esq", "msc", "bsc", "jr", "sr", "ii", "iii", "iv"];

/// How many trailing notes in brackets are taken off a display name.
const MAX_NOTES: usize = 3;

/// The most words a personal name has; more reads as a sentence.
const MAX_WORDS: usize = 5;

/// A display name read as a person's.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct PersonName {
    /// The given name, capitalised; `None` when the name starts with an
    /// initial ("J. Smith").
    pub(crate) first: Option<String>,
    /// The whole name, given name first.
    pub(crate) full: String,
}

/// What a display name gives.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Display<'a> {
    /// The personal name, when the display name is one.
    pub(crate) name: Option<PersonName>,
    /// The display name's words of letters as written, whether it is a
    /// personal name or not; empty when it holds an address.
    pub(crate) words: Vec<&'a str>,
}

/// What a word without letters or digits does to a display name.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Symbol {
    /// Ends the name: what follows is a company or a note ("Anna | ACME").
    Cut,
    /// Joins two names, so the whole is not one person's ("A & B").
    Join,
    /// Decoration, left out (an emoji).
    Decoration,
}

/// Read a display name.
///
/// Inputs: the display name as mail carries it (`None`, empty, quoted or the
/// address again are all fine) and the address it stands on. Returns the
/// personal name, if it is one, and its words.
pub(crate) fn read<'a>(display_name: Option<&'a str>, address: &str) -> Display<'a> {
    let nothing = Display { name: None, words: Vec::new() };
    let Some(text) = display_name.map(clean).filter(|text| !text.is_empty()) else {
        return nothing;
    };
    if text.contains('@') || text.to_lowercase() == address.trim().to_lowercase() {
        return nothing;
    }
    let words = text.split(|c: char| !is_name_letter(c)).filter(|word| !word.is_empty()).collect();
    Display { name: person(text), words }
}

/// Take the wrapping off a display name: spaces and quotes around it and
/// notes in round or square brackets at its end ("Anna Petrova (ACME)").
///
/// Input: the display name. Returns the part that is left, a slice of it.
fn clean(display_name: &str) -> &str {
    let mut text = display_name.trim_matches(is_wrapping);
    for _ in 0..MAX_NOTES {
        let open = match text.chars().next_back() {
            Some(')') => '(',
            Some(']') => '[',
            Some('\u{ff09}') => '\u{ff08}',
            _ => break,
        };
        let Some(at) = text.rfind(open) else {
            break;
        };
        text = text[..at].trim_matches(is_wrapping);
    }
    text
}

/// Whether a character wraps a display name: white space or a quote mark.
///
/// Input: the character. Returns `true` when it is dropped at either end.
fn is_wrapping(c: char) -> bool {
    c.is_whitespace()
        || matches!(
            c,
            '"' | '\'' | '\u{201c}' | '\u{201d}' | '\u{201e}' | '\u{2018}' | '\u{2019}' | '\u{ab}' | '\u{bb}'
        )
}

/// Read a cleaned display name as a person's.
///
/// Input: the cleaned display name. One comma puts the given name after it
/// ("Petrova, Anna"), unless what follows is a degree or "Jr". Returns the
/// name, or `None` when the text is a company's, a role's, a sentence, or
/// has characters a name does not.
fn person(text: &str) -> Option<PersonName> {
    let mut parts: Vec<Vec<&str>> = Vec::new();
    for piece in text.split([',', '\u{ff0c}']) {
        let tokens = name_tokens(piece)?;
        let is_suffix = !parts.is_empty() && tokens.iter().all(|token| SUFFIXES.contains(&folded(token).as_str()));
        if !tokens.is_empty() && !is_suffix {
            parts.push(tokens);
        }
    }
    let tokens: Vec<&str> = match parts.len() {
        1 => parts.swap_remove(0),
        2 => {
            let family = parts.swap_remove(0);
            let mut given = parts.swap_remove(0);
            given.extend(family);
            given
        }
        _ => return None,
    };
    if tokens.len() > MAX_WORDS || tokens.iter().any(|token| is_marker(&folded(token))) {
        return None;
    }
    let letters = |token: &str| token.chars().filter(|&c| is_name_letter(c)).count();
    let has_upper = tokens.iter().any(|token| token.chars().any(char::is_uppercase));
    let has_lower = tokens.iter().any(|token| token.chars().any(char::is_lowercase));
    if let [only] = tokens.as_slice() {
        let shouting = has_upper && !has_lower && letters(only) > 3;
        if shouting || letters(only) < 2 {
            return None;
        }
    }
    let given = tokens[0].trim_end_matches('.');
    let first = (letters(given) >= 2).then(|| capitalise(given));
    let mixed = has_upper && has_lower;
    let full: Vec<String> = tokens
        .iter()
        .enumerate()
        .map(|(index, token)| if mixed && index > 0 { (*token).to_string() } else { capitalise(token) })
        .collect();
    Some(PersonName { first, full: full.join(" ") })
}

/// A word for comparing with the word lists.
///
/// Input: the word as written. Returns it lower-case without dots around it.
fn folded(token: &str) -> String {
    token.trim_matches('.').to_lowercase()
}

/// The words of one part of a display name (all of it, or one side of its
/// comma), without titles at the start.
///
/// Input: the part. Returns its words as written, possibly none; `None`
/// when a word cannot be part of a name (digits, an inner dot, a sign) or a
/// sign joins two names.
fn name_tokens(piece: &str) -> Option<Vec<&str>> {
    let mut tokens = Vec::new();
    for token in piece.split_whitespace() {
        if token.chars().any(char::is_alphanumeric) {
            if !is_name_word(token) {
                return None;
            }
            tokens.push(token);
            continue;
        }
        match symbol(token) {
            Symbol::Cut => break,
            Symbol::Join => return None,
            Symbol::Decoration => {}
        }
    }
    let titles = tokens.iter().take_while(|token| HONORIFICS.contains(&folded(token).as_str())).count();
    tokens.drain(..titles);
    Some(tokens)
}

/// What a word without letters or digits means in a display name.
///
/// Input: the word. Returns its meaning: a dash, bar, slash or dot on its
/// own cuts the name, `&` or `+` joins two names, anything else is
/// decoration.
fn symbol(token: &str) -> Symbol {
    if token.contains(['&', '+']) {
        Symbol::Join
    } else if token.contains(['|', '-', '\u{2013}', '\u{2014}', '/', '\u{b7}', '\u{2022}', ':']) {
        Symbol::Cut
    } else {
        Symbol::Decoration
    }
}

/// Whether a word can be part of a personal name: letters, with apostrophes
/// and hyphens, and a dot only at its end ("J.", "Jr.").
///
/// Input: the word, without white space. Returns `true` when it can.
fn is_name_word(token: &str) -> bool {
    let body = token.trim_end_matches('.');
    body.chars().any(is_name_letter) && body.chars().all(|c| is_name_letter(c) || is_apostrophe(c) || c == '-')
}
