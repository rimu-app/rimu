//! How to address a mail recipient by name: the value of template fields
//! such as `{first name}`.
//!
//! Three sources are tried in order. The display name on their address,
//! when it is a personal name and not a company's or a role's
//! (`display.rs`). In a reply, the name they signed their message with,
//! when it agrees with their display name or address (`signed.rs`). The
//! part of the address before the `@`, when it spells a name (`address.rs`).
//! The word lists and the capitalisation are in `words.rs`. Everything is
//! pure, never panics on any text and is linear in its inputs' length.

mod address;
mod display;
mod signed;
mod words;

#[cfg(test)]
mod tests;

/// A recipient's name as a template writes it.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct RecipientName {
    /// The given name ("Anna"); `None` when none was found.
    pub first: Option<String>,
    /// The whole name, given name first ("Anna Petrova"); the given name
    /// alone when the display name is not a personal name; `None` when
    /// nothing was found.
    pub full: Option<String>,
}

/// Work out how to address a recipient by name.
///
/// Inputs: the name on their address as mail carries it (`None`, empty,
/// quoted or the address again are all fine), their e-mail address, and, in
/// a reply, the text of their message as Markdown or plain text (`None`
/// otherwise).
///
/// The first name is, in this order: the given name of the display name,
/// when that is a personal name ("Anna Petrova", "Petrova, Anna", with
/// quotes, a note in brackets or a title dropped; not "ACME", "Stripe
/// Billing" or the address); the name they signed their message with, when
/// its start agrees with a word of the display name or a part of the
/// address ("Thanks, Anna" from anna77@…); the first part of an address
/// like `anna.petrova@…`, or a one-word address the display name has as a
/// word. Role mailboxes ("info", "no-reply") give nothing.
///
/// Returns the first name and the full name, capitalised ("anna" and "ANNA"
/// become "Anna", "McDonald" stays); each is `None` when not found.
pub fn recipient_name(display_name: Option<&str>, address: &str, answered_markdown: Option<&str>) -> RecipientName {
    let shown = display::read(display_name, address);
    let local = address::local_part(address);
    let (given, full) = match shown.name {
        Some(name) => (name.first, Some(name.full)),
        None => (None, None),
    };
    let first = given
        .or_else(|| answered_markdown.and_then(|answered| signed::signed_first(answered, &shown.words, local)))
        .or_else(|| local.and_then(|local| address::address_first(local, &shown.words)));
    let full = full.or_else(|| first.clone());
    RecipientName { first, full }
}
