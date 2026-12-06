//! Conversion of raw message bytes into a [`ParsedMessage`].

use mail_parser::{AddressList, Message, MessageParser, MessagePart, PartKind, TextList};
use rimu_model::{Address, ParsedAttachment, ParsedMessage};

use crate::ids::{normalize_message_id, synthetic_message_id};
use crate::text::{preview_of, truncate_chars};

/// Maximum characters of body text kept per message.
pub const MAX_BODY_CHARS: usize = 100_000;
/// Maximum characters of extracted attachment text kept per message, across
/// all attachments. Bounds index-writer memory for mail with many PDFs.
pub const MAX_ATTACHMENT_TEXT_CHARS: usize = 200_000;
/// Maximum characters of the list preview.
pub const PREVIEW_CHARS: usize = 200;

/// Callback that extracts text from an attachment: `(bytes, mime, filename)`.
pub type Extractor<'a> = &'a (dyn Fn(&[u8], &str, Option<&str>) -> Option<String> + Sync);

/// An extractor that never extracts anything.
///
/// Inputs are ignored. Always returns `None`.
pub fn no_extract(_: &[u8], _: &str, _: Option<&str>) -> Option<String> {
    None
}

/// Parse one raw message.
///
/// Inputs: the raw RFC 5322 bytes and a callback that turns attachment bytes
/// into text. A missing `Message-ID` is replaced by a synthetic id derived
/// from the header block, so copies of the same message still share an id.
/// Returns `None` only for input that is not a message at all.
pub fn parse_message(raw: &[u8], extract: Extractor<'_>) -> Option<ParsedMessage> {
    parse_with_cap(raw, extract, Some(MAX_BODY_CHARS))
}

/// Parse one raw message without cutting its body text.
///
/// Inputs as for [`parse_message`]. Meant for turning a stored message back
/// into something editable, where a long text must stay whole; the search
/// index uses [`parse_message`], which caps the body at [`MAX_BODY_CHARS`].
/// Returns the same fields, with `body_text` complete.
pub fn parse_message_uncapped(raw: &[u8], extract: Extractor<'_>) -> Option<ParsedMessage> {
    parse_with_cap(raw, extract, None)
}

/// Parse one raw message, optionally capping the body text.
///
/// Inputs: the raw bytes, the attachment text extractor, and the most
/// characters of body text to keep (`None` keeps all of it). Returns `None`
/// only for input that is not a message at all.
fn parse_with_cap(raw: &[u8], extract: Extractor<'_>, body_cap: Option<usize>) -> Option<ParsedMessage> {
    let msg = MessageParser::new().parse(raw)?;
    let message_id = match msg.message_id().map(normalize_message_id) {
        Some(id) if !id.is_empty() => id,
        Some(_) | None => synthetic_message_id(raw),
    };

    let mut body_text = String::new();
    for part in msg.text_body() {
        // HTML-only bodies go through Rimu's own converter: mail-parser's
        // keeps conditional comments (`<!--[if mso]>`), which newsletters are full of.
        let text = match part.kind() {
            PartKind::Text => part.text().map(|t| t.into_owned()),
            PartKind::Html => part.text().map(|html| rimu_extract::html_to_text(&html)),
            PartKind::Binary | PartKind::InlineBinary | PartKind::Message(_) | PartKind::Multipart => None,
        };
        let Some(text) = text else { continue };
        if !body_text.is_empty() {
            body_text.push('\n');
        }
        body_text.push_str(&text);
        if body_cap.is_some_and(|cap| body_text.len() > cap * 4) {
            break;
        }
    }
    if let Some(cap) = body_cap {
        truncate_chars(&mut body_text, cap);
    }

    let mut attachments: Vec<ParsedAttachment> =
        msg.attachments().filter_map(|part| attachment_of(&part, extract)).collect();
    cap_attachment_text(&mut attachments, MAX_ATTACHMENT_TEXT_CHARS);

    Some(ParsedMessage {
        message_id,
        in_reply_to: id_list(msg.in_reply_to()),
        references: id_list(msg.references()),
        date: msg.date().filter(|d| d.is_valid()).map(|d| d.to_timestamp()),
        subject: msg.subject().unwrap_or_default().trim().to_string(),
        from: addresses(msg.from()),
        to: addresses(msg.to()),
        cc: addresses(msg.cc()),
        bcc: addresses(msg.bcc()),
        reply_to: addresses(msg.reply_to()),
        preview: preview_of(&body_text, PREVIEW_CHARS),
        body_text,
        has_html: has_html_part(&msg),
        attachments,
    })
}

/// Whether any body part of `msg` is HTML.
///
/// Input: the parsed message. Returns true when at least one HTML body exists.
fn has_html_part(msg: &Message<'_>) -> bool {
    msg.html_body().any(|part| match part.kind() {
        PartKind::Html => true,
        PartKind::Text | PartKind::Binary | PartKind::InlineBinary | PartKind::Message(_) | PartKind::Multipart => {
            false
        }
    })
}

/// Read a header holding one or more message ids.
///
/// Input: the parsed `In-Reply-To` or `References` value, if present. Returns
/// the normalized, non-empty ids in header order.
fn id_list(value: Option<TextList<'_>>) -> Vec<String> {
    let Some(list) = value else { return Vec::new() };
    list.iter()
        .flat_map(|chunk| chunk.split_whitespace())
        .map(normalize_message_id)
        .filter(|id| !id.is_empty())
        .collect()
}

/// Convert a parsed address header into owned [`Address`]es.
///
/// Input: the header's address value, if present. Groups are flattened and
/// e-mail addresses are lower-cased. Returns the addresses in header order.
fn addresses(list: Option<AddressList<'_>>) -> Vec<Address> {
    let Some(list) = list else { return Vec::new() };
    list.mailboxes()
        .map(|m| Address {
            name: m.name().map(|s| s.trim().to_string()).filter(|s| !s.is_empty()),
            email: m.address().map(|s| s.trim().to_lowercase()).filter(|s| !s.is_empty()),
        })
        .filter(|a| a.name.is_some() || a.email.is_some())
        .collect()
}

/// Describe one attachment part, extracting its text.
///
/// Inputs: the MIME part and the text extractor. Nameless images without a
/// `Content-ID` (signature logos, tracking pixels) are skipped and yield
/// `None`. Inline images that belong to the HTML body are not attachments at
/// all; the renderer resolves their `cid:` references from the raw message. A nested message becomes a `message/rfc822` attachment whose
/// text is its subject and body.
fn attachment_of(part: &MessagePart<'_>, extract: Extractor<'_>) -> Option<ParsedAttachment> {
    let mime = part
        .content_type()
        .map(|ct| match ct.subtype() {
            Some(sub) => format!("{}/{}", ct.ctype(), sub),
            None => ct.ctype().to_string(),
        })
        .unwrap_or_else(|| "application/octet-stream".to_string())
        .to_lowercase();
    let filename = part.attachment_name().map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
    let content_id = part.content_id().map(normalize_message_id).filter(|s| !s.is_empty());
    let inline = part.is_inline();

    match part.kind() {
        PartKind::Message(nested) => {
            let subject = nested.subject().unwrap_or_default().to_string();
            let mut text = subject.clone();
            for body in nested.text_bodies() {
                text.push('\n');
                text.push_str(&body);
            }
            truncate_chars(&mut text, MAX_BODY_CHARS);
            Some(ParsedAttachment {
                filename: filename.or_else(|| Some(format!("{subject}.eml"))),
                mime: "message/rfc822".to_string(),
                size: part.decoded_len() as u64,
                content_id,
                inline,
                text: Some(text),
            })
        }
        PartKind::Text | PartKind::Html | PartKind::Binary | PartKind::InlineBinary | PartKind::Multipart => {
            if filename.is_none() && content_id.is_none() && mime.starts_with("image/") {
                return None;
            }
            let data = part.decoded();
            Some(ParsedAttachment {
                text: extract(&data, &mime, filename.as_deref()),
                filename,
                mime,
                size: data.len() as u64,
                content_id,
                inline,
            })
        }
    }
}

/// Keep the combined attachment text within `budget` characters.
///
/// Inputs: the attachments to trim in place and the shared budget. Attachments
/// past the budget keep their name but lose their text. Returns nothing.
fn cap_attachment_text(attachments: &mut [ParsedAttachment], budget: usize) {
    let mut left = budget;
    for att in attachments {
        if let Some(text) = att.text.as_mut() {
            if left == 0 {
                att.text = None;
                continue;
            }
            truncate_chars(text, left);
            left -= text.chars().count();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const MULTIPART: &str = "Message-ID: <abc@example.com>\r\n\
In-Reply-To: <parent@example.com>\r\n\
References: <root@example.com> <parent@example.com>\r\n\
From: =?UTF-8?B?0JDQvdC90LA=?= <Anna@Example.com>\r\n\
To: bob@example.com, \"Carol C\" <carol@example.com>\r\n\
Cc: dave@example.com\r\n\
Subject: Invoice 42\r\n\
Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\
Content-Type: multipart/mixed; boundary=\"b\"\r\n\
\r\n\
--b\r\n\
Content-Type: text/html; charset=utf-8\r\n\
\r\n\
<p>Please find the <b>invoice</b> attached.</p>\r\n\
--b\r\n\
Content-Type: application/pdf; name=\"invoice-42.pdf\"\r\n\
Content-ID: <pdf@example.com>\r\n\
Content-Transfer-Encoding: base64\r\n\
\r\n\
JVBERi0xLjQK\r\n\
--b\r\n\
Content-Type: image/png\r\n\
Content-Disposition: inline\r\n\
Content-Transfer-Encoding: base64\r\n\
\r\n\
iVBORw0KGgo=\r\n\
--b--\r\n";

    #[test]
    fn parses_headers_body_and_attachments() {
        let extract = |data: &[u8], mime: &str, name: Option<&str>| {
            (mime == "application/pdf").then(|| {
                assert_eq!(data, b"%PDF-1.4\n");
                format!("{mime}|{}", name.unwrap_or("-"))
            })
        };
        let msg = parse_message(MULTIPART.as_bytes(), &extract).unwrap();
        assert_eq!(msg.message_id, "abc@example.com");
        assert_eq!(msg.in_reply_to, vec!["parent@example.com"]);
        assert_eq!(msg.references, vec!["root@example.com", "parent@example.com"]);
        assert_eq!(msg.subject, "Invoice 42");
        assert_eq!(msg.from[0].name.as_deref(), Some("Анна"));
        assert_eq!(msg.from[0].email.as_deref(), Some("anna@example.com"));
        assert_eq!(msg.to.len(), 2);
        assert_eq!(msg.cc[0].email.as_deref(), Some("dave@example.com"));
        assert_eq!(msg.date, Some(1_794_823_200));
        assert!(msg.body_text.contains("Please find the invoice attached."), "{}", msg.body_text);
        assert!(!msg.body_text.contains("<b>"));
        assert_eq!(msg.preview, "Please find the invoice attached.");
        assert!(msg.has_html);

        assert_eq!(msg.attachments.len(), 1, "{:?}", msg.attachments);
        let pdf = &msg.attachments[0];
        assert_eq!(pdf.filename.as_deref(), Some("invoice-42.pdf"));
        assert_eq!(pdf.text.as_deref(), Some("application/pdf|invoice-42.pdf"));
        assert_eq!(pdf.content_id.as_deref(), Some("pdf@example.com"));
        assert!(!pdf.inline);
    }

    #[test]
    fn html_only_body_drops_comments_styles_and_tags() {
        let raw = "Subject: News\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<html><head><style>p { color: red }</style></head><body>\
<!--[if mso]><v:roundrect xmlns:v=\"urn:schemas-microsoft-com:vml\">Outlook only</v:roundrect><![endif]-->\
<p>Hello &amp; welcome</p><!-- tracking --><p>Second line</p></body></html>\r\n";
        let msg = parse_message(raw.as_bytes(), &no_extract).unwrap();
        assert!(msg.has_html);
        assert_eq!(msg.preview, "Hello & welcome Second line");
        assert!(!msg.body_text.contains("roundrect") && !msg.body_text.contains("color"), "{}", msg.body_text);
    }

    #[test]
    fn the_uncapped_parse_keeps_a_long_body_the_index_parse_cuts() {
        let body = "a".repeat(150_000);
        let raw = format!("Subject: long\r\n\r\n{body}\r\n");
        let capped = parse_message(raw.as_bytes(), &no_extract).unwrap();
        assert_eq!(capped.body_text.chars().count(), MAX_BODY_CHARS);
        let full = parse_message_uncapped(raw.as_bytes(), &no_extract).unwrap();
        assert!(full.body_text.starts_with(&body) && full.body_text.trim_end() == body);
    }

    #[test]
    fn plain_text_message_has_no_html() {
        let msg = parse_message(b"Subject: hi\r\n\r\nhello world\r\n", &no_extract).unwrap();
        assert!(!msg.has_html);
        assert_eq!(msg.body_text.trim(), "hello world");
        assert!(msg.in_reply_to.is_empty() && msg.references.is_empty());
    }

    #[test]
    fn synthesizes_a_stable_message_id() {
        let a = parse_message(b"Subject: hi\r\n\r\nbody\r\n", &no_extract).unwrap();
        let b = parse_message(b"Subject: hi\r\n\r\nbody\r\n", &no_extract).unwrap();
        assert!(a.message_id.starts_with("shide-"), "the stored prefix from before the rename is kept");
        assert_eq!(a.message_id, b.message_id);
    }

    #[test]
    fn nested_message_becomes_attachment_with_text() {
        let text = "Message-ID: <outer@x>\r\nSubject: Fwd\r\nContent-Type: multipart/mixed; boundary=\"q\"\r\n\r\n\
--q\r\nContent-Type: text/plain\r\n\r\nsee below\r\n\
--q\r\nContent-Type: message/rfc822\r\n\r\nSubject: Inner topic\r\n\r\ninner body words\r\n--q--\r\n";
        let msg = parse_message(text.as_bytes(), &no_extract).unwrap();
        let att = &msg.attachments[0];
        assert_eq!(att.mime, "message/rfc822");
        assert!(att.text.as_deref().unwrap().contains("inner body words"));
        assert_eq!(att.filename.as_deref(), Some("Inner topic.eml"));
    }

    #[test]
    fn attachment_text_budget_is_shared() {
        let att = |t: &str| ParsedAttachment { text: Some(t.into()), ..Default::default() };
        let mut atts = vec![att("aaaa"), att("bbbb"), att("cccc")];
        cap_attachment_text(&mut atts, 6);
        let texts: Vec<Option<&str>> = atts.iter().map(|a| a.text.as_deref()).collect();
        assert_eq!(texts, vec![Some("aaaa"), Some("bb"), None]);
    }
}
