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
/// Maximum attachments per message handed to the extractor, counting only
/// those it has a format for. Bounds parser work for mail with many PDFs
/// (each PDF parse may take up to 30 s).
const MAX_EXTRACTED_ATTACHMENTS: usize = 20;
/// Maximum bytes of attachments per message handed to the extractor,
/// together; the most one attachment may have (`Limits::max_input_bytes`).
const MAX_EXTRACTED_INPUT_BYTES: usize = 30 * 1024 * 1024;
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

    let mut budget = ExtractionBudget::per_message();
    let attachments: Vec<ParsedAttachment> =
        msg.attachments().filter_map(|part| attachment_of(&part, extract, &mut budget)).collect();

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
/// Inputs: the MIME part, the text extractor and what is left of the
/// message's extraction budget (the text is cut to it, and the extractor is
/// not called once it is spent; the name is kept). Nameless images without a
/// `Content-ID` (signature logos, tracking pixels) are skipped and yield
/// `None`. Inline images that belong to the HTML body are not attachments at
/// all; the renderer resolves their `cid:` references from the raw message. A nested message becomes a `message/rfc822` attachment whose
/// text is its subject and body.
fn attachment_of(
    part: &MessagePart<'_>,
    extract: Extractor<'_>,
    budget: &mut ExtractionBudget,
) -> Option<ParsedAttachment> {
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
            let text = budget.keep(text);
            Some(ParsedAttachment {
                filename: filename.or_else(|| Some(format!("{subject}.eml"))),
                mime: "message/rfc822".to_string(),
                size: part.decoded_len() as u64,
                content_id,
                inline,
                text,
            })
        }
        PartKind::Text | PartKind::Html | PartKind::Binary | PartKind::InlineBinary | PartKind::Multipart => {
            if filename.is_none() && content_id.is_none() && mime.starts_with("image/") {
                return None;
            }
            let data = part.decoded();
            Some(ParsedAttachment {
                text: budget.extract(extract, &data, &mime, filename.as_deref()),
                filename,
                mime,
                size: data.len() as u64,
                content_id,
                inline,
            })
        }
    }
}

/// What is left of one message's allowance for attachment text, shared by
/// its attachments in order.
#[derive(Debug, Clone, PartialEq, Eq)]
struct ExtractionBudget {
    /// Attachments with a known format the extractor may still be given.
    files: usize,
    /// Bytes the extractor may still be given, together.
    bytes: usize,
    /// Characters of attachment text still kept.
    chars: usize,
}

impl ExtractionBudget {
    /// The full allowance of one message.
    ///
    /// Returns [`MAX_EXTRACTED_ATTACHMENTS`] attachments,
    /// [`MAX_EXTRACTED_INPUT_BYTES`] bytes and [`MAX_ATTACHMENT_TEXT_CHARS`]
    /// characters.
    fn per_message() -> Self {
        Self { files: MAX_EXTRACTED_ATTACHMENTS, bytes: MAX_EXTRACTED_INPUT_BYTES, chars: MAX_ATTACHMENT_TEXT_CHARS }
    }

    /// Extract one attachment's text within the budget.
    ///
    /// Behavior: once the characters are spent the extractor is not called.
    /// An attachment `rimu_extract` has a format for also needs one of the
    /// remaining files and its size in remaining bytes, else it is skipped
    /// (a smaller one later may still fit); one without a format costs
    /// neither, since the extractor does no work for it.
    /// Inputs: the extractor, the attachment bytes, its MIME type and file
    /// name. Returns the text, cut to the characters left, or `None`.
    fn extract(&mut self, extract: Extractor<'_>, data: &[u8], mime: &str, filename: Option<&str>) -> Option<String> {
        if self.chars == 0 {
            return None;
        }
        if rimu_extract::is_supported(mime, filename) {
            if self.files == 0 || data.len() > self.bytes {
                return None;
            }
            self.files -= 1;
            self.bytes -= data.len();
        }
        self.keep(extract(data, mime, filename)?)
    }

    /// Keep as much of a text as the remaining characters allow.
    ///
    /// Input: the text. Returns it, cut to the characters left (which it
    /// uses up), or `None` when none were left.
    fn keep(&mut self, mut text: String) -> Option<String> {
        if self.chars == 0 {
            return None;
        }
        truncate_chars(&mut text, self.chars);
        self.chars -= text.chars().count();
        Some(text)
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
        let mut budget = ExtractionBudget { files: 10, bytes: 100, chars: 6 };
        let texts: Vec<Option<String>> = ["aaaa", "bbbb", "cccc"].iter().map(|t| budget.keep(t.to_string())).collect();
        assert_eq!(texts, vec![Some("aaaa".to_string()), Some("bb".to_string()), None]);
    }

    /// A message with `count` attachments of `mime`, named `a<n>.<ext>`,
    /// each holding the bytes `body`.
    fn many_attachments(count: usize, mime: &str, ext: &str, body: &str) -> String {
        let mut raw = String::from("Subject: many\r\nContent-Type: multipart/mixed; boundary=\"b\"\r\n\r\n");
        raw.push_str("--b\r\nContent-Type: text/plain\r\n\r\nsee attached\r\n");
        for index in 0..count {
            raw.push_str(&format!(
                "--b\r\nContent-Type: {mime}; name=\"a{index}.{ext}\"\r\n\
                 Content-Disposition: attachment; filename=\"a{index}.{ext}\"\r\n\r\n{body}\r\n"
            ));
        }
        raw.push_str("--b--\r\n");
        raw
    }

    /// Counts its calls and answers each with `text`.
    struct Counting {
        /// Calls so far.
        calls: std::sync::atomic::AtomicUsize,
        /// The text every call returns.
        text: String,
    }

    impl Counting {
        /// A counter at zero that answers with `chars` copies of `x`.
        fn new(chars: usize) -> Self {
            Self { calls: std::sync::atomic::AtomicUsize::new(0), text: "x".repeat(chars) }
        }

        /// The extractor callback.
        fn extract(&self, _: &[u8], _: &str, _: Option<&str>) -> Option<String> {
            self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Some(self.text.clone())
        }

        /// Calls so far.
        fn calls(&self) -> usize {
            self.calls.load(std::sync::atomic::Ordering::SeqCst)
        }
    }

    /// A mail with hundreds of small PDFs runs the extractor for at most
    /// [`MAX_EXTRACTED_ATTACHMENTS`] of them; every one keeps its name.
    #[test]
    fn extraction_stops_after_the_attachment_count() {
        let raw = many_attachments(300, "application/pdf", "pdf", "%PDF-1.4");
        let counting = Counting::new(10);
        let extract = |data: &[u8], mime: &str, name: Option<&str>| counting.extract(data, mime, name);
        let msg = parse_message(raw.as_bytes(), &extract).unwrap();
        assert_eq!(counting.calls(), MAX_EXTRACTED_ATTACHMENTS);
        assert_eq!(msg.attachments.len(), 300);
        assert!(msg.attachments.iter().enumerate().all(|(i, a)| a.filename == Some(format!("a{i}.pdf"))));
        assert_eq!(msg.attachments.iter().filter(|a| a.text.is_some()).count(), MAX_EXTRACTED_ATTACHMENTS);
    }

    /// Once the message's attachment text budget is spent, no further
    /// attachment is handed to the extractor.
    #[test]
    fn extraction_stops_when_the_text_budget_is_spent() {
        let raw = many_attachments(5, "text/plain", "txt", "hello");
        let counting = Counting::new(MAX_ATTACHMENT_TEXT_CHARS / 2 + 1);
        let extract = |data: &[u8], mime: &str, name: Option<&str>| counting.extract(data, mime, name);
        let msg = parse_message(raw.as_bytes(), &extract).unwrap();
        assert_eq!(counting.calls(), 2, "the second text used the rest of the budget");
        let total: usize = msg.attachments.iter().filter_map(|a| a.text.as_ref()).map(|t| t.chars().count()).sum();
        assert_eq!(total, MAX_ATTACHMENT_TEXT_CHARS);
        assert_eq!(msg.attachments.len(), 5, "names are kept");
    }

    /// Attachments without an extractor (images, archives) neither use up
    /// the count nor stop a later document from being read.
    #[test]
    fn unsupported_attachments_do_not_use_the_count() {
        let mut raw = many_attachments(MAX_EXTRACTED_ATTACHMENTS + 5, "image/jpeg", "jpg", "jpegbytes");
        raw.truncate(raw.len() - "--b--\r\n".len());
        raw.push_str(
            "--b\r\nContent-Type: text/plain; name=\"notes.txt\"\r\n\
                      Content-Disposition: attachment; filename=\"notes.txt\"\r\n\r\nnotes\r\n--b--\r\n",
        );
        let counting = Counting::new(5);
        let extract = |data: &[u8], mime: &str, name: Option<&str>| counting.extract(data, mime, name);
        let msg = parse_message(raw.as_bytes(), &extract).unwrap();
        let notes = msg.attachments.last().unwrap();
        assert_eq!(notes.filename.as_deref(), Some("notes.txt"));
        assert!(notes.text.is_some(), "the document after the photos is still read");
    }

    /// The input bytes handed to extractors are bounded per message: an
    /// attachment that does not fit what is left is skipped, a smaller later
    /// one still fits.
    #[test]
    fn extraction_input_bytes_are_bounded_per_message() {
        let counting = Counting::new(1);
        let extract = |data: &[u8], mime: &str, name: Option<&str>| counting.extract(data, mime, name);
        let mut budget = ExtractionBudget { files: 10, bytes: 10, chars: 100 };
        assert!(budget.extract(&extract, &[0; 6], "text/plain", None).is_some());
        assert!(budget.extract(&extract, &[0; 6], "text/plain", None).is_none(), "6 bytes do not fit in 4");
        assert!(budget.extract(&extract, &[0; 4], "text/plain", None).is_some());
        assert!(budget.extract(&extract, &[0; 1], "text/plain", None).is_none(), "nothing left");
        assert_eq!(counting.calls(), 2);
    }
}
