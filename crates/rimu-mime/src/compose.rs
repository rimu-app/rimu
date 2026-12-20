//! Building outgoing mail.

use std::sync::atomic::{AtomicU64, Ordering};

use mail_builder::headers::address::Address as BuilderAddress;
use mail_builder::headers::content_type::ContentType;
use mail_builder::mime::MimePart;
use mail_builder::MessageBuilder;
use rimu_model::Address;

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
    /// Files sent along, in order.
    pub attachments: Vec<OutgoingAttachment>,
    /// An iCalendar object sent as the last alternative of the body (an
    /// answer to a meeting invitation); `None` for ordinary mail.
    pub calendar: Option<OutgoingCalendar>,
}

/// An iCalendar object carried in a message's body (RFC 6047): a
/// `text/calendar` alternative, not an attachment.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct OutgoingCalendar {
    /// The iTIP method, e.g. `REPLY`; written as the part's `method`
    /// parameter and expected to match the object's own `METHOD`.
    pub method: String,
    /// The iCalendar object, with CRLF line ends.
    pub ics: String,
}

/// One file sent with a message.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct OutgoingAttachment {
    /// File name shown to the recipient.
    pub filename: String,
    /// MIME type, e.g. `image/png`.
    pub mime: String,
    /// The file's bytes.
    pub data: Vec<u8>,
    /// For an image shown inside the text: the id the body refers to as
    /// `cid:<id>`. `None` makes a regular attachment.
    pub inline_cid: Option<String>,
}

/// Serialize an outgoing message to RFC 5322 bytes.
///
/// Input: the message. Headers are encoded as needed (RFC 2047), the body is
/// `text/plain` or, with an HTML part or a calendar, `multipart/alternative`
/// (plain text, HTML, then the `text/calendar` part); inline images
/// and attachments wrap that in `multipart/related` and `multipart/mixed`.
/// `Bcc` is left out of the headers. Returns the raw message with CRLF line endings.
pub fn build_message(message: &OutgoingMessage) -> Vec<u8> {
    write_message(message, false)
}

/// Serialize a draft to RFC 5322 bytes for the server's Drafts mailbox.
///
/// Input: the draft as an outgoing message. Same as [`build_message`] except
/// that the `Bcc` header is written, so the recipients survive a round trip
/// through the server's copy. Never use it for mail that is sent: the result
/// would show the Bcc recipients to everyone. Returns the raw message with
/// CRLF line endings.
pub fn build_draft_message(message: &OutgoingMessage) -> Vec<u8> {
    write_message(message, true)
}

/// Write a message with or without its `Bcc` header.
///
/// Inputs: the message, and whether `Bcc` recipients are written into the
/// headers (drafts) or left out (mail to be sent). Returns the raw message.
fn write_message(message: &OutgoingMessage, with_bcc: bool) -> Vec<u8> {
    let mut builder = MessageBuilder::new()
        .message_id(message.message_id.as_str())
        .date(message.date)
        .from(to_builder(&message.from))
        .subject(message.subject.as_str())
        .body(body_of(message));
    if !message.to.is_empty() {
        builder = builder.to(to_list(&message.to));
    }
    if !message.cc.is_empty() {
        builder = builder.cc(to_list(&message.cc));
    }
    if with_bcc && !message.bcc.is_empty() {
        builder = builder.bcc(to_list(&message.bcc));
    }
    if let Some(parent) = &message.in_reply_to {
        builder = builder.in_reply_to(parent.as_str());
    }
    if !message.references.is_empty() {
        builder = builder.references(message.references.as_slice());
    }
    builder.write_to_vec().expect("writing to a Vec cannot fail")
}

/// Build the MIME tree of a message body.
///
/// Input: the message. The text (with its HTML alternative, if any, and
/// its calendar alternative, if any, last so calendar-aware clients pick
/// it) comes first; inline images are grouped with it in
/// `multipart/related` so mail clients resolve `cid:` references; regular
/// attachments follow in `multipart/mixed`. Returns the root part.
fn body_of(message: &OutgoingMessage) -> MimePart<'_> {
    let mut alternatives = vec![MimePart::new("text/plain", message.text.as_str())];
    if let Some(html) = &message.html {
        alternatives.push(MimePart::new("text/html", html.as_str()));
    }
    if let Some(calendar) = &message.calendar {
        let content_type = ContentType::new("text/calendar")
            .attribute("method", calendar.method.as_str())
            .attribute("charset", "UTF-8");
        alternatives.push(MimePart::new(content_type, calendar.ics.as_str()));
    }
    let mut body = if alternatives.len() == 1 {
        alternatives.remove(0)
    } else {
        MimePart::new("multipart/alternative", alternatives)
    };
    let mut inline = Vec::new();
    let mut regular = Vec::new();
    for attachment in &message.attachments {
        let part = MimePart::new(attachment.mime.as_str(), attachment.data.as_slice());
        match &attachment.inline_cid {
            Some(cid) => inline.push(part.inline().cid(cid.as_str())),
            None => regular.push(part.attachment(attachment.filename.as_str())),
        }
    }
    if !inline.is_empty() {
        inline.insert(0, body);
        body = MimePart::new("multipart/related", inline);
    }
    if !regular.is_empty() {
        regular.insert(0, body);
        body = MimePart::new("multipart/mixed", regular);
    }
    body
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
        .filter(|email| seen.insert(rimu_model::mailbox_key(email)))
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
            attachments: Vec::new(),
            calendar: None,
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
    fn a_draft_copy_keeps_bcc_and_reads_back_with_it() {
        let raw = build_draft_message(&sample());
        let parsed = parse_message(&raw, &no_extract).unwrap();
        assert_eq!(parsed.bcc, vec![addr("", "secret@example.com"), addr("", "anna@example.com")]);
        let sent = build_message(&sample());
        assert!(parse_message(&sent, &no_extract).unwrap().bcc.is_empty());
    }

    #[test]
    fn bcc_is_delivered_but_never_written() {
        let message = sample();
        let raw = String::from_utf8(build_message(&message)).unwrap();
        assert!(!raw.to_lowercase().contains("secret@example.com"));
        // Check header lines only: random MIME boundaries are hex and may contain "bcc" by chance.
        assert!(!raw.lines().any(|line| line.to_lowercase().starts_with("bcc:")));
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

    #[test]
    fn attachments_and_inline_images_survive_the_round_trip() {
        let message = OutgoingMessage {
            html: Some("<p>Chart: <img src=\"cid:chart1\"></p>".into()),
            attachments: vec![
                OutgoingAttachment {
                    filename: "chart.png".into(),
                    mime: "image/png".into(),
                    data: vec![0x89, b'P', b'N', b'G', 0, 1, 2, 3],
                    inline_cid: Some("chart1".into()),
                },
                OutgoingAttachment {
                    filename: "отчёт.pdf".into(),
                    mime: "application/pdf".into(),
                    data: b"%PDF-1.4 binary \x00\xff".to_vec(),
                    inline_cid: None,
                },
            ],
            ..sample()
        };
        let raw = build_message(&message);
        let text = String::from_utf8_lossy(&raw);
        assert!(text.contains("multipart/mixed") && text.contains("multipart/related"), "{text}");

        let seen = std::sync::Mutex::new(Vec::new());
        let extract = |data: &[u8], mime: &str, name: Option<&str>| {
            seen.lock().unwrap().push((mime.to_string(), name.map(String::from), data.to_vec()));
            None
        };
        let parsed = parse_message(&raw, &extract).unwrap();
        let pdf = parsed.attachments.iter().find(|a| a.mime == "application/pdf").unwrap();
        assert_eq!(pdf.filename.as_deref(), Some("отчёт.pdf"));
        assert!(!pdf.inline);
        let seen = seen.lock().unwrap();
        let pdf_bytes = &seen.iter().find(|(mime, _, _)| mime == "application/pdf").unwrap().2;
        assert_eq!(pdf_bytes, b"%PDF-1.4 binary \x00\xff", "binary data is intact");
        assert!(text.contains("Content-ID: <chart1>"), "{text}");
    }
}
