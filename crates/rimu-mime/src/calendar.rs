//! Finding the iCalendar part of a received meeting invitation.
//!
//! An invitation carries its event as a `text/calendar` part, usually as
//! the last alternative of a `multipart/alternative` body (Outlook, Apple
//! Mail, Fastmail), often also as an `invite.ics` attachment (Google). This
//! module only finds and decodes the bytes; reading them is
//! `rimu-calendar`'s job. Only the message's own parts count: a forwarded
//! message attached as `message/rfc822` is not looked into.

use std::borrow::Cow;

use mail_parser::{MessagePart, PartKind};

use crate::charset::part_text;
use crate::files::message_files;
use crate::unwrapped::with_message;

/// The largest calendar part accepted, in decoded bytes. A larger part is
/// skipped as if it were not there (the reader then shows it as a plain
/// attachment).
pub const MAX_CALENDAR_BYTES: usize = 1024 * 1024;

/// A calendar file among a message's regular attachments.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CalendarAttachment {
    /// Its position among the regular attachments, counted as
    /// [`crate::attachment_data`] counts them.
    pub index: usize,
    /// Its decoded bytes (text parts converted from their charset to
    /// UTF-8).
    pub data: Vec<u8>,
}

/// The iCalendar bytes of an invitation.
///
/// Input: the raw message. The part is, in this order, the first
/// `text/calendar` part of the message in any position (a body alternative
/// or an attachment), else the first part of type `application/ics` or
/// whose file name ends in `.ics` (any case). Parts over
/// [`MAX_CALENDAR_BYTES`] are skipped. Returns the decoded bytes (a text
/// part converted from its charset to UTF-8, as `mail-parser` does it), or
/// `None` when the message has no such part or is not a message.
pub fn invitation_calendar(raw: &[u8]) -> Option<Vec<u8>> {
    with_message(raw, |msg| {
        let root = msg.root();
        let leaves = || root.parts().filter(is_leaf).filter(|part| part.decoded_len() <= MAX_CALENDAR_BYTES);
        let part = leaves().find(is_text_calendar).or_else(|| leaves().find(is_calendar_file))?;
        Some(calendar_bytes(&part))
    })
}

/// The calendar files among a message's regular attachments.
///
/// Input: the raw message. A calendar file is a `text/calendar` or
/// `application/ics` part, or one whose file name ends in `.ics` (any
/// case); one over [`MAX_CALENDAR_BYTES`] is left out. Returns them with
/// their positions in [`crate::attachment_data`]'s numbering, in order;
/// empty when there are none or the input is not a message.
pub fn calendar_attachments(raw: &[u8]) -> Vec<CalendarAttachment> {
    let found = with_message(raw, |msg| {
        let files = message_files(msg)
            .into_iter()
            .filter(|file| !file.inline)
            .map(|file| file.part)
            .enumerate()
            .filter(|(_, part)| is_calendar_file(part) && part.decoded_len() <= MAX_CALENDAR_BYTES)
            .map(|(index, part)| CalendarAttachment { index, data: calendar_bytes(&part) })
            .collect();
        Some(files)
    });
    found.unwrap_or_default()
}

/// Whether a part has a body of its own (not a container or a nested
/// message). Input: the part. Returns true for text and binary parts.
fn is_leaf(part: &MessagePart<'_>) -> bool {
    match part.kind() {
        PartKind::Text | PartKind::Html | PartKind::Binary | PartKind::InlineBinary => true,
        PartKind::Multipart | PartKind::Message(_) => false,
    }
}

/// Whether a part is declared `text/calendar` (any case). Input: the part.
fn is_text_calendar(part: &MessagePart<'_>) -> bool {
    part.content_type().is_some_and(|ct| {
        ct.ctype().eq_ignore_ascii_case("text") && ct.subtype().is_some_and(|sub| sub.eq_ignore_ascii_case("calendar"))
    })
}

/// Whether a part is a calendar file: `text/calendar`, `application/ics`,
/// or a file name ending in `.ics` (any case). Input: the part.
fn is_calendar_file(part: &MessagePart<'_>) -> bool {
    let application_ics = part.content_type().is_some_and(|ct| {
        ct.ctype().eq_ignore_ascii_case("application")
            && ct.subtype().is_some_and(|sub| sub.eq_ignore_ascii_case("ics"))
    });
    let ics_name = part.attachment_name().is_some_and(|name| name.trim().to_ascii_lowercase().ends_with(".ics"));
    is_text_calendar(part) || application_ics || ics_name
}

/// The bytes of a calendar part. Input: the part. Returns a text part's
/// text (transfer-decoded and converted from its charset to UTF-8), any
/// other part's transfer-decoded bytes.
fn calendar_bytes(part: &MessagePart<'_>) -> Vec<u8> {
    match part_text(part) {
        Some(Cow::Borrowed(text)) => text.as_bytes().to_vec(),
        Some(Cow::Owned(text)) => text.into_bytes(),
        None => part.decoded().into_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{build_message, OutgoingAttachment, OutgoingCalendar, OutgoingMessage};

    /// A tiny calendar with one event of the given UID.
    fn ics(uid: &str) -> String {
        format!("BEGIN:VCALENDAR\r\nMETHOD:REQUEST\r\nBEGIN:VEVENT\r\nUID:{uid}\r\nSUMMARY:Plan ü\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n")
    }

    /// A message whose body is `content_type` with `body`, wrapped in
    /// `multipart/alternative` after a plain-text part, and `extra` parts
    /// in a `multipart/mixed` around it when given.
    fn invitation(calendar_type: &str, transfer: &str, body: &str, extra: &str) -> Vec<u8> {
        let alternative = format!(
            "Content-Type: multipart/alternative; boundary=\"alt\"\r\n\r\n--alt\r\n\
             Content-Type: text/plain; charset=utf-8\r\n\r\nYou are invited.\r\n--alt\r\n\
             Content-Type: {calendar_type}\r\nContent-Transfer-Encoding: {transfer}\r\n\r\n{body}\r\n--alt--\r\n"
        );
        let body = if extra.is_empty() {
            alternative
        } else {
            format!("Content-Type: multipart/mixed; boundary=\"mix\"\r\n\r\n--mix\r\n{alternative}{extra}--mix--\r\n")
        };
        format!("From: a@example.com\r\nTo: b@example.com\r\nSubject: Invitation\r\nMessage-ID: <i@x>\r\n{body}")
            .into_bytes()
    }

    /// An attachment part (for the `extra` of [`invitation`]).
    fn attachment(content_type: &str, name: &str, body: &str) -> String {
        format!(
            "--mix\r\nContent-Type: {content_type}; name=\"{name}\"\r\n\
             Content-Disposition: attachment; filename=\"{name}\"\r\n\r\n{body}\r\n"
        )
    }

    #[test]
    fn the_calendar_alternative_is_found_and_decoded() {
        let raw = invitation("text/calendar; method=REQUEST; charset=utf-8", "8bit", &ics("u1"), "");
        assert_eq!(trimmed(invitation_calendar(&raw).unwrap()), ics("u1").trim_end());
    }

    #[test]
    fn a_base64_calendar_in_another_charset_comes_out_as_utf8() {
        // "Plan ü" in ISO-8859-1, base64-encoded.
        let latin1: Vec<u8> = ics("u2").chars().map(|c| c as u32 as u8).collect();
        let encoded = base64(&latin1);
        let raw = invitation("text/calendar; charset=iso-8859-1; method=REQUEST", "base64", &encoded, "");
        let found = String::from_utf8(invitation_calendar(&raw).unwrap()).unwrap();
        assert!(found.contains("SUMMARY:Plan ü"), "{found}");
    }

    #[test]
    fn an_ics_attachment_counts_when_there_is_no_text_calendar_part() {
        let extra = attachment("application/octet-stream", "Invite.ICS", &ics("u3"));
        let raw = invitation("text/html; charset=utf-8", "8bit", "<p>hi</p>", &extra);
        assert!(String::from_utf8(invitation_calendar(&raw).unwrap()).unwrap().contains("UID:u3"));
        let extra = attachment("application/ics", "event", &ics("u4"));
        let raw = invitation("text/html; charset=utf-8", "8bit", "<p>hi</p>", &extra);
        assert!(String::from_utf8(invitation_calendar(&raw).unwrap()).unwrap().contains("UID:u4"));
    }

    #[test]
    fn the_text_calendar_part_comes_before_an_earlier_ics_file() {
        let raw = format!(
            "From: a@example.com\r\nContent-Type: multipart/mixed; boundary=\"mix\"\r\n\r\n--mix\r\n\
             Content-Type: text/plain\r\n\r\nhi\r\n{}--mix\r\nContent-Type: text/calendar\r\n\r\n{}\r\n--mix--\r\n",
            attachment("application/octet-stream", "old.ics", &ics("file")),
            ics("part")
        );
        assert!(String::from_utf8(invitation_calendar(raw.as_bytes()).unwrap()).unwrap().contains("UID:part"));
    }

    #[test]
    fn a_message_without_a_calendar_or_with_an_oversized_one_has_none() {
        let raw = invitation("text/html; charset=utf-8", "8bit", "<p>hi</p>", "");
        assert_eq!(invitation_calendar(&raw), None);
        let big = format!("{}X-PAD:{}\r\n", ics("u5"), "a".repeat(MAX_CALENDAR_BYTES));
        let raw = invitation("text/calendar", "8bit", &big, "");
        assert_eq!(invitation_calendar(&raw), None);
        assert!(calendar_attachments(&raw).is_empty());
        assert_eq!(invitation_calendar(b""), None);
    }

    #[test]
    fn a_forwarded_message_is_not_looked_into() {
        let raw = format!(
            "From: a@example.com\r\nContent-Type: multipart/mixed; boundary=\"mix\"\r\n\r\n--mix\r\n\
             Content-Type: text/plain\r\n\r\nsee below\r\n--mix\r\nContent-Type: message/rfc822\r\n\r\n\
             From: b@example.com\r\nSubject: inner\r\nContent-Type: text/calendar\r\n\r\n{}\r\n--mix--\r\n",
            ics("inner")
        );
        assert_eq!(invitation_calendar(raw.as_bytes()), None);
    }

    #[test]
    fn calendar_attachments_are_numbered_like_attachment_data() {
        let extra = format!(
            "{}{}{}",
            attachment("application/pdf", "agenda.pdf", "%PDF"),
            attachment("text/calendar", "invite.ics", &ics("u6")),
            attachment("text/plain", "notes.txt", "notes"),
        );
        let raw = invitation("text/calendar; method=REQUEST", "8bit", &ics("u6"), &extra);
        let found = calendar_attachments(&raw);
        let indexes: Vec<usize> = found.iter().map(|a| a.index).collect();
        for CalendarAttachment { index, data } in &found {
            assert_eq!(crate::attachment_data(&raw, *index).unwrap().data, *data);
        }
        let names: Vec<String> = indexes.iter().map(|i| crate::attachment_data(&raw, *i).unwrap().filename).collect();
        assert!(names.contains(&"invite.ics".to_string()), "{names:?}");
        assert!(!names.contains(&"agenda.pdf".to_string()), "{names:?}");
    }

    #[test]
    fn a_built_reply_carries_its_calendar_as_the_last_alternative() {
        let reply = ics("reply-uid").replace("METHOD:REQUEST", "METHOD:REPLY");
        let message = OutgoingMessage {
            message_id: "r@x".into(),
            text: "Accepted: Plan".into(),
            html: Some("<p>Accepted: Plan</p>".into()),
            calendar: Some(OutgoingCalendar { method: "REPLY".into(), ics: reply.clone() }),
            attachments: vec![OutgoingAttachment {
                filename: "a.txt".into(),
                mime: "text/plain".into(),
                data: b"x".to_vec(),
                inline_cid: None,
            }],
            ..Default::default()
        };
        let raw = build_message(&message);
        assert_eq!(trimmed(invitation_calendar(&raw).unwrap()), reply.trim_end());
        // mail-parser lists an alternative that is neither text nor HTML
        // among the attachments, so the reader would show it as one.
        assert_eq!(calendar_attachments(&raw).len(), 1);

        let parsed = mail_parser::MessageParser::new().parse(&raw[..]).unwrap();
        let alternative = parsed
            .root()
            .parts()
            .find(|part| part.content_type().is_some_and(|ct| ct.subtype() == Some("alternative")))
            .unwrap();
        let types: Vec<String> = alternative
            .children()
            .map(|child| {
                let ct = child.content_type().unwrap();
                format!("{}/{}", ct.ctype(), ct.subtype().unwrap_or_default())
            })
            .collect();
        assert_eq!(types, ["text/plain", "text/html", "text/calendar"]);
        let calendar = alternative.children().last().unwrap();
        let ct = calendar.content_type().unwrap();
        assert_eq!(ct.attribute("method"), Some("REPLY"));
        assert!(ct.attribute("charset").is_some_and(|c| c.eq_ignore_ascii_case("utf-8")));
        assert!(calendar.content_disposition().is_none(), "not an attachment");

        let text_only = OutgoingMessage { html: None, attachments: Vec::new(), ..message };
        let raw = String::from_utf8(build_message(&text_only)).unwrap();
        assert!(raw.contains("multipart/alternative"), "{raw}");
        assert_eq!(trimmed(invitation_calendar(raw.as_bytes()).unwrap()), reply.trim_end());
    }

    /// Found calendar bytes as text without trailing line breaks.
    fn trimmed(data: Vec<u8>) -> String {
        String::from_utf8(data).unwrap().trim_end().to_string()
    }

    /// Standard base64 of `data`, in one line.
    fn base64(data: &[u8]) -> String {
        const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let mut out = String::new();
        for chunk in data.chunks(3) {
            let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
            let n = (u32::from(b[0]) << 16) | (u32::from(b[1]) << 8) | u32::from(b[2]);
            for i in 0..4 {
                if i <= chunk.len() {
                    out.push(ALPHABET[((n >> (18 - 6 * i)) & 63) as usize] as char);
                } else {
                    out.push('=');
                }
            }
        }
        out
    }
}
