//! Plain shared types for Rimu.
//!
//! Every other crate depends on these: `rimu-mime` produces [`IndexDoc`]s,
//! `rimu-store` assigns [`DocId`]s, and the search crates consume both. This
//! crate does no I/O.

mod docset;
mod mailbox;
mod message;
mod message_id;
mod quoted;

pub use docset::DocSet;
pub use mailbox::{mailbox_as_kept, mailbox_key, same_mailbox};
pub use message::{ParsedAttachment, ParsedMessage};
pub use message_id::{message_id_as_kept, synthetic_id_tail, synthetic_message_id};
pub use quoted::QuotedOriginal;

use serde::{Deserialize, Serialize};

/// Identifier of one unique message.
///
/// It is the row id of the message in the store's `message` table. Ids are
/// dense (assigned 1, 2, 3, ...), which lets [`DocSet`] be a plain bitset. A
/// message that sits in several mailboxes has one id.
pub type DocId = u64;

/// One e-mail address as it appeared in a header.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
pub struct Address {
    /// Display name, e.g. `Jane Doe`.
    pub name: Option<String>,
    /// Address part, e.g. `jane@example.com`.
    pub email: Option<String>,
}

impl Address {
    /// Render the address the way it is shown to users.
    ///
    /// Returns `Name <email>`, or whichever part is present, or an empty
    /// string when both are missing.
    pub fn display(&self) -> String {
        match (&self.name, &self.email) {
            (Some(n), Some(e)) => format!("{n} <{e}>"),
            (Some(n), None) => n.clone(),
            (None, Some(e)) => e.clone(),
            (None, None) => String::new(),
        }
    }
}

/// An attachment as the search index sees it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct IndexAttachment {
    /// File name from `Content-Disposition` or `Content-Type`, if any.
    pub filename: Option<String>,
    /// Lower-cased MIME type, e.g. `application/pdf`.
    pub mime: String,
    /// Decoded size in bytes.
    pub size: u64,
    /// Extracted plain text (filled by `rimu-extract`), if supported.
    pub text: Option<String>,
}

/// The immutable, searchable content of one message.
///
/// Mutable state (mailboxes, labels, read and starred flags) is deliberately
/// absent: the search indexes are written once per message, and state filters
/// are applied through a [`DocSet`] allow-list supplied by the store.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct IndexDoc {
    /// Store id of the message.
    pub doc_id: DocId,
    /// Name of the owning account as matched by the `account:` operator,
    /// normally its e-mail address.
    pub account: String,
    /// `Date` header as Unix seconds (UTC), if parseable.
    pub date: Option<i64>,
    /// Decoded subject.
    pub subject: String,
    /// `From` addresses.
    pub from: Vec<Address>,
    /// `To` addresses.
    pub to: Vec<Address>,
    /// `Cc` addresses.
    pub cc: Vec<Address>,
    /// `Bcc` addresses, which drafts and the sender's own copy can have.
    pub bcc: Vec<Address>,
    /// Size of the raw message in bytes.
    pub size: u64,
    /// Plain-text body (HTML parts converted to text).
    pub body: String,
    /// Attachments, possibly with extracted text.
    pub attachments: Vec<IndexAttachment>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn address_display_variants() {
        let full = Address { name: Some("Jane".into()), email: Some("j@x.io".into()) };
        assert_eq!(full.display(), "Jane <j@x.io>");
        assert_eq!(Address { name: None, email: Some("j@x.io".into()) }.display(), "j@x.io");
        assert_eq!(Address { name: Some("Jane".into()), email: None }.display(), "Jane");
        assert_eq!(Address::default().display(), "");
    }
}
