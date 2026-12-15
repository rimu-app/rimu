//! The part of an address before the `@` read as a person's name:
//! `first.last`, `first_last`, or one word the display name has too.

use super::words::{capitalise, is_marker, is_name_letter, is_role_word};

/// The part of an address before its `@`.
///
/// Input: the address. Returns the part before the last `@` without spaces
/// around it; `None` when there is no `@` or nothing before it.
pub(crate) fn local_part(address: &str) -> Option<&str> {
    let (local, _domain) = address.trim().rsplit_once('@')?;
    let local = local.trim();
    (!local.is_empty()).then_some(local)
}

/// The first name an address spells.
///
/// Inputs: the part of the address before the `@` and the words of the
/// display name as written. A plus-tag is cut first ("anna.petrova+news").
/// Two or three parts joined by dots or underscores, each of at least two
/// letters and nothing else, give the first part ("anna.petrova"); one word
/// of letters counts only when the display name has it as a word, and is
/// then taken as the display name writes it. A role mailbox ("info",
/// "no-reply") and parts with a role or company word give nothing. Returns
/// the name capitalised, or `None`.
pub(crate) fn address_first(local_part: &str, display_words: &[&str]) -> Option<String> {
    let local = local_part.split('+').next().unwrap_or("");
    let lower = local.to_lowercase();
    if is_role_word(&lower) {
        return None;
    }
    let parts: Vec<&str> = local.split(['.', '_']).collect();
    let is_word = |part: &str| part.chars().all(is_name_letter) && part.chars().take(2).count() == 2;
    if !parts.iter().all(|part| is_word(part) && !is_marker(&part.to_lowercase())) {
        return None;
    }
    match parts.as_slice() {
        [_] => display_words.iter().find(|word| word.to_lowercase() == lower).map(|word| capitalise(word)),
        [first, _] | [first, _, _] => Some(capitalise(first)),
        // No parts or more than three: any other length, not a forgotten case.
        _ => None,
    }
}
