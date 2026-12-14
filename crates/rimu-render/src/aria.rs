//! The accessibility attributes of incoming HTML mail that are kept.
//!
//! A mail's `role` and `aria-*` attributes only change what assistive
//! technology reads out. Layout tables marked `role="presentation"` are what
//! stop VoiceOver from announcing a newsletter's skeleton as a data table, so
//! a fixed, value-checked subset survives sanitizing:
//!
//! - `role`: only the values of [`SAFE_ROLES`];
//! - `aria-hidden`: only `true` or `false`;
//! - `aria-label`: plain text of at most [`MAX_LABEL_CHARS`] characters, with
//!   control and invisible formatting characters removed, and never on `<a>`;
//! - `aria-level`: an integer from 1 to 6.
//!
//! Why this is safe: none of these values is a URL, script or style, none can
//! start a load or a navigation, and the browser does not interpret them
//! beyond the accessibility tree; each value is checked against the closed
//! set or shape above, so nothing else can ride along.
//!
//! `aria-describedby` and `aria-labelledby` stay out. They name other
//! elements by `id`, and the sanitizer does keep `id` (see `GENERIC_ATTRS`),
//! so a reference could point into the app's own markup or at text the reader
//! cannot see; they would add nothing the label does not already give.
//! Every other `aria-*` attribute (`aria-live`, `aria-expanded`,
//! `aria-controls`, `aria-owns`, ...) is dropped: they describe scripted
//! behaviour, and a mail has none.
//!
//! Residual risk, stated plainly: a sender can hide visible text from
//! VoiceOver with `aria-hidden="true"` or give an element a spoken name that
//! differs from what is drawn. CSS (`display:none` pairs, white-on-white or
//! off-screen text) already lets a sender show a screen reader different text
//! than a sighted reader, so this adds no new class of abuse. `aria-label` is
//! not kept on links, where a spoken name that differs from the visible text
//! would be the most misleading (a link read as "Your invoice" that is drawn
//! as something else); the visible text is what is read there.

use std::borrow::Cow;

/// The `role` values mail may keep (lower case).
const SAFE_ROLES: &[&str] = &[
    "presentation",
    "none",
    "img",
    "heading",
    "list",
    "listitem",
    "separator",
    "article",
    "note",
    "group",
    "region",
    "banner",
    "contentinfo",
    "main",
    "navigation",
    "button",
    "link",
    "table",
    "row",
    "cell",
    "columnheader",
    "rowheader",
];

/// The longest `aria-label` kept, in characters.
const MAX_LABEL_CHARS: usize = 500;

/// The attributes this module may keep, to be allowed on every element.
pub(crate) const ARIA_ATTRS: &[&str] = &["role", "aria-hidden", "aria-label", "aria-level"];

/// Checks one accessibility attribute.
///
/// Inputs: the element name, the attribute name and its value. Returns the
/// value to keep (normalised), or `None` when the attribute is not one of
/// [`ARIA_ATTRS`]'s checked kinds or its value fails the check. The caller
/// only passes names it allows; an unlisted name is dropped.
pub(crate) fn filter_aria<'a>(element: &str, attribute: &str, value: &'a str) -> Option<Cow<'a, str>> {
    // Attribute names are an open set: the final arm is a deliberate drop of
    // every name that is not one of the four kept here.
    match attribute {
        "role" => safe_roles(value).map(Cow::Owned),
        "aria-hidden" => match value.trim().to_ascii_lowercase().as_str() {
            "true" => Some(Cow::Borrowed("true")),
            "false" => Some(Cow::Borrowed("false")),
            _ => None,
        },
        "aria-label" if element == "a" => None,
        "aria-label" => clean_label(value).map(Cow::Owned),
        "aria-level" => match value.trim().parse::<u8>() {
            Ok(level @ 1..=6) if value.trim().bytes().all(|b| b.is_ascii_digit()) => {
                Some(Cow::Owned(level.to_string()))
            }
            Ok(_) | Err(_) => None,
        },
        _ => None,
    }
}

/// Normalises a `role` value.
///
/// Input: the attribute value, a space-separated token list. Returns the
/// tokens lower-cased and joined by single spaces when every token is in
/// [`SAFE_ROLES`], and `None` when one is not or there is none.
fn safe_roles(value: &str) -> Option<String> {
    let mut roles: Vec<String> = Vec::new();
    for token in value.split_whitespace() {
        let token = token.to_ascii_lowercase();
        if !SAFE_ROLES.contains(&token.as_str()) {
            return None;
        }
        roles.push(token);
    }
    if roles.is_empty() {
        None
    } else {
        Some(roles.join(" "))
    }
}

/// Cleans an `aria-label` value.
///
/// Input: the attribute value. Removes control characters and invisible
/// formatting characters (zero-width and bidirectional controls), trims, and
/// cuts the text to [`MAX_LABEL_CHARS`] characters. Returns `None` when
/// nothing is left.
fn clean_label(value: &str) -> Option<String> {
    let cleaned: String = value.chars().filter(|c| !c.is_control() && !is_invisible_format(*c)).collect();
    let capped: String = cleaned.trim().chars().take(MAX_LABEL_CHARS).collect();
    let capped = capped.trim_end().to_string();
    if capped.is_empty() {
        None
    } else {
        Some(capped)
    }
}

/// Whether `c` is a zero-width or text-direction formatting character.
fn is_invisible_format(c: char) -> bool {
    matches!(
        c,
        '\u{200B}'..='\u{200F}' | '\u{202A}'..='\u{202E}' | '\u{2060}'..='\u{2064}' | '\u{2066}'..='\u{2069}' | '\u{FEFF}'
    )
}
