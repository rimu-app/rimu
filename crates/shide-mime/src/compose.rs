//! Building outgoing mail.

use std::sync::atomic::{AtomicU64, Ordering};

use mail_builder::headers::address::Address as BuilderAddress;
use mail_builder::MessageBuilder;
use shide_model::Address;

/// Everything that goes into one outgoing message.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct OutgoingMessage {
    /// `Message-ID` without angle brackets; see [`new_message_id`].
    pub message_id: String,
    /// `Date` as Unix seconds.
    pub date: i64,
    /// The sender.
    pub from: Address,
    /// `To` recipients.
    pub to: Vec<Address>,
    /// `Cc` recipients.
    pub cc: Vec<Address>,
    /// `Bcc` recipients. They receive the message but are not written into it.
    pub bcc: Vec<Address>,
    /// Subject.
    pub subject: String,
    /// Plain-text body.
    pub text: String,
    /// HTML body; with it the message is `multipart/alternative`.
    pub html: Option<String>,
    /// `Message-ID` of the message being replied to, without angle brackets.
    pub in_reply_to: Option<String>,
    /// `References` chain, oldest first, without angle brackets.
    pub references: Vec<String>,
}

/// Serialize an outgoing message to RFC 5322 bytes.
///
/// Input: the message. Headers are encoded as needed (RFC 2047), the body is
/// `text/plain` or, with an HTML part, `multipart/alternative`. `Bcc` is left
/// out of the headers. Returns the raw message with CRLF line endings.
pub fn build_message(message: &OutgoingMessage) -> Vec<u8> {
    let mut builder = MessageBuilder::new()
        .message_id(message.message_id.as_str())
        .date(message.date)
        .from(to_builder(&message.from))
        .subject(message.subject.as_str())
        .text_body(message.text.as_str());
    if !message.to.is_empty() {
        builder = builder.to(to_list(&message.to));
    }
    if !message.cc.is_empty() {
        builder = builder.cc(to_list(&message.cc));
    }
    if let Some(parent) = &message.in_reply_to {
        builder = builder.in_reply_to(parent.as_str());
    }
    if !message.references.is_empty() {
        builder = builder.references(message.references.as_slice());
    }
    if let Some(html) = &message.html {
        builder = builder.html_body(html.as_str());
    }
    builder.write_to_vec().expect("writing to a Vec cannot fail")
}

/// The addresses the message must be delivered to.
///
/// Input: the message. Returns the e-mail addresses of `To`, `Cc` and `Bcc`
/// in that order, without duplicates and without entries lacking an address.
pub fn envelope_recipients(message: &OutgoingMessage) -> Vec<String> {
    let mut seen = std::collections::HashSet::new();
    message
        .to
        .iter()
        .chain(&message.cc)
        .chain(&message.bcc)
        .filter_map(|address| address.email.clone())
        .filter(|email| seen.insert(email.to_lowercase()))
        .collect()
}

/// Make a new, globally unique `Message-ID` (without angle brackets).
///
/// Inputs: the sender's e-mail address, whose domain becomes the id's right
/// side, and the current time in nanoseconds. The left side is a hash of the
/// time, the process id and a per-process counter, so ids differ even within
/// one nanosecond. Returns e.g. `1f0c…9a@example.com`.
pub fn new_message_id(sender_email: &str, now_nanos: u128) -> String {
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let mut hasher = blake3::Hasher::new();
    hasher.update(&now_nanos.to_le_bytes());
    hasher.update(&std::process::id().to_le_bytes());
    hasher.update(&COUNTER.fetch_add(1, Ordering::Relaxed).to_le_bytes());
    hasher.update(sender_email.as_bytes());
    let domain = sender_email.rsplit_once('@').map_or("localhost", |(_, domain)| domain);
    format!("{}@{domain}", &hasher.finalize().to_hex()[..32])
}

/// Convert one address for the builder.
///
/// Input: the address. Returns the builder's address with the display name
/// when there is one.
fn to_builder(address: &Address) -> BuilderAddress<'_> {
    BuilderAddress::new_address(address.name.as_deref(), address.email.as_deref().unwrap_or_default())
}

/// Convert an address list for the builder.
///
/// Input: the addresses. Returns the builder's list.
fn to_list(addresses: &[Address]) -> BuilderAddress<'_> {
    BuilderAddress::new_list(addresses.iter().map(to_builder).collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{no_extract, parse_message};

    /// An address with a name.
    fn addr(name: &str, email: &str) -> Address {
        Address { name: Some(name.to_string()).filter(|n| !n.is_empty()), email: Some(email.to_string()) }
    }

    /// A reply with every field set.
    fn sample() -> OutgoingMessage {
        OutgoingMessage {
            message_id: "new@example.com".into(),
            date: 1_794_823_200,
            from: addr("Глеб", "me@example.com"),
            to: vec![addr("Anna", "anna@example.com"), addr("", "bob@example.com")],
            cc: vec![addr("", "carol@example.com")],
            bcc: vec![addr("", "secret@example.com"), addr("", "ANNA@example.com")],
            subject: "Re: Счёт".into(),
            text: "Привет,\n\n**thanks**".into(),
            html: Some("<p>Привет,</p><p><strong>thanks</strong></p>".into()),
            in_reply_to: Some("parent@example.com".into()),
            references: vec!["root@example.com".into(), "parent@example.com".into()],
        }
    }

    #[test]
    fn a_built_message_parses_back_to_the_same_fields() {
        let raw = build_message(&sample());
        let parsed = parse_message(&raw, &no_extract).unwrap();
        assert_eq!(parsed.message_id, "new@example.com");
        assert_eq!(parsed.date, Some(1_794_823_200));
        assert_eq!(parsed.subject, "Re: Счёт");
        assert_eq!(parsed.from, vec![addr("Глеб", "me@example.com")]);
        assert_eq!(parsed.to.len(), 2);
        assert_eq!(parsed.cc, vec![addr("", "carol@example.com")]);
        assert_eq!(parsed.in_reply_to, vec!["parent@example.com"]);
        assert_eq!(parsed.references, vec!["root@example.com", "parent@example.com"]);
        assert!(parsed.has_html);
        assert!(parsed.body_text.contains("**thanks**"), "{}", parsed.body_text);
    }

    #[test]
    fn bcc_is_delivered_but_never_written() {
        let message = sample();
        let raw = String::from_utf8(build_message(&message)).unwrap();
        assert!(!raw.to_lowercase().contains("secret@example.com"));
        assert!(!raw.to_lowercase().contains("bcc"));
        assert_eq!(
            envelope_recipients(&message),
            vec!["anna@example.com", "bob@example.com", "carol@example.com", "secret@example.com"],
            "all recipients once, ignoring case"
        );
    }

    #[test]
    fn a_text_only_message_is_not_multipart() {
        let message = OutgoingMessage { html: None, ..sample() };
        let raw = String::from_utf8(build_message(&message)).unwrap();
        assert!(!raw.contains("multipart/"));
        assert!(!parse_message(raw.as_bytes(), &no_extract).unwrap().has_html);
    }

    #[test]
    fn message_ids_are_unique_and_use_the_sender_domain() {
        let a = new_message_id("me@example.com", 1);
        let b = new_message_id("me@example.com", 1);
        assert_ne!(a, b);
        assert!(a.ends_with("@example.com"));
        assert!(new_message_id("no-at-sign", 1).ends_with("@localhost"));
    }
}
