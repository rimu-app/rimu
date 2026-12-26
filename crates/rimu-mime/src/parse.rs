//! Conversion of raw message bytes into a [`ParsedMessage`].

use std::borrow::Cow;

use mail_parser::{AddressList, Message, PartKind, TextList};
use rimu_model::{message_id_as_kept, Address, ParsedAttachment, ParsedMessage};

use crate::charset::{extractor_bytes, part_text};
use crate::files::{message_files, MessageFile};
use crate::ids::{normalize_content_id, synthetic_message_id};
use crate::stray_tags::without_stray_tags;
use crate::text::{honest_name, is_html_document, preview_of, truncate_chars};
use crate::unwrapped::with_message;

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

/// What a message's body text is wanted for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum BodyUse {
    /// To be listed, searched and quoted: cut at [`MAX_BODY_CHARS`], and an
    /// HTML document sent as plain text is read as HTML.
    Reading,
    /// To be edited again: whole, and plain text exactly as written.
    Editing,
}

impl BodyUse {
    /// The most characters of body text to keep.
    ///
    /// Returns `None` when all of it is kept.
    fn cap(self) -> Option<usize> {
        match self {
            BodyUse::Reading => Some(MAX_BODY_CHARS),
            BodyUse::Editing => None,
        }
    }

    /// The body text a plain-text part stands for.
    ///
    /// Input: the part's text. Returns it as written, except that for
    /// reading an HTML document some senders put there
    /// ([`is_html_document`]) is converted like an HTML part.
    fn plain_text(self, text: Cow<'_, str>) -> BodyText {
        match self {
            BodyUse::Reading if is_html_document(&text) => BodyText::Converted(rimu_extract::html_to_text(&text)),
            BodyUse::Reading | BodyUse::Editing => BodyText::AsWritten(text.into_owned()),
        }
    }
}

/// The text of one body part.
#[derive(Debug)]
enum BodyText {
    /// Plain text as it was sent, in which tags may be left.
    AsWritten(String),
    /// Text made from HTML, which has no tags left: what looks like one was
    /// written out (`&lt;p&gt;`) to be read.
    Converted(String),
}

impl BodyText {
    /// The text as the list preview shows it, white space aside.
    fn for_preview(&self) -> Cow<'_, str> {
        match self {
            BodyText::AsWritten(text) => without_stray_tags(text),
            BodyText::Converted(text) => Cow::Borrowed(text),
        }
    }

    /// The text as the body has it.
    fn as_str(&self) -> &str {
        match self {
            BodyText::AsWritten(text) | BodyText::Converted(text) => text,
        }
    }
}

/// Parse one raw message.
///
/// Inputs: the raw RFC 5322 bytes and a callback that turns attachment bytes
/// into text. A plain-text part that is really an HTML document gives its
/// text without the tags; the preview leaves out the tags of any other
/// plain text too, which `body_text` keeps. A missing `Message-ID` is
/// replaced by a synthetic id derived from the header block, so copies of
/// the same message still share an id.
/// The files inside a `winmail.dat` are listed in its place, and its body is
/// the message's when there is no other.
/// Returns `None` only for input that is not a message at all.
pub fn parse_message(raw: &[u8], extract: Extractor<'_>) -> Option<ParsedMessage> {
    parse_for(raw, extract, BodyUse::Reading)
}

/// Parse one raw message without cutting or converting its plain text.
///
/// Inputs as for [`parse_message`]. Meant for turning a stored message back
/// into something editable, where a long text must stay whole; the search
/// index uses [`parse_message`], which caps the body at [`MAX_BODY_CHARS`]
/// and takes the tags off an HTML document sent as plain text. Returns the
/// same fields, with `body_text` complete and plain text as it was written,
/// tags included.
pub fn parse_message_uncapped(raw: &[u8], extract: Extractor<'_>) -> Option<ParsedMessage> {
    parse_for(raw, extract, BodyUse::Editing)
}

/// Parse one raw message for one use of its body text.
///
/// Inputs: the raw bytes, the attachment text extractor, and what the body
/// text is for. Returns `None` only for input that is not a message at all.
fn parse_for(raw: &[u8], extract: Extractor<'_>, body_use: BodyUse) -> Option<ParsedMessage> {
    with_message(raw, |msg| Some(parsed_form(msg, raw, extract, body_use)))
}

/// Turn a parsed MIME structure into Rimu's model.
///
/// Inputs: the structure, the raw bytes as they came (an id is made from
/// their header when the message has none), the attachment text extractor,
/// and what the body text is for. Returns the message.
fn parsed_form(msg: &Message<'_>, raw: &[u8], extract: Extractor<'_>, body_use: BodyUse) -> ParsedMessage {
    let body_cap = body_use.cap();
    let message_id = match msg.message_id().map(message_id_as_kept) {
        Some(id) if !id.is_empty() => id,
        Some(_) | None => synthetic_message_id(raw),
    };

    let mut body_text = String::new();
    let mut preview = String::new();
    for part in msg.text_body() {
        // HTML-only bodies go through Rimu's own converter: mail-parser's
        // keeps conditional comments (`<!--[if mso]>`), which newsletters are full of.
        let text = match part.kind() {
            PartKind::Text => part_text(&part).map(|text| body_use.plain_text(text)),
            PartKind::Html => part_text(&part).map(|html| BodyText::Converted(rimu_extract::html_to_text(&html))),
            PartKind::Binary | PartKind::InlineBinary | PartKind::Message(_) | PartKind::Multipart => None,
        };
        let Some(text) = text else { continue };
        add_to_preview(&mut preview, &text.for_preview());
        if !body_text.is_empty() {
            body_text.push('\n');
        }
        body_text.push_str(text.as_str());
        if body_cap.is_some_and(|cap| body_text.len() > cap * 4) {
            break;
        }
    }
    if let Some(cap) = body_cap {
        truncate_chars(&mut body_text, cap);
    }

    let mut budget = ExtractionBudget::per_message();
    let attachments: Vec<ParsedAttachment> =
        message_files(msg).iter().map(|file| attachment_of(file, extract, &mut budget)).collect();

    ParsedMessage {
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
        preview,
        body_text,
        has_html: has_html_part(msg),
        attachments,
    }
}

/// Add the text of one more body part to a list preview.
///
/// Inputs: the preview so far, at most [`PREVIEW_CHARS`] characters, and
/// the part's text, of which as much is added as still fits, after a space
/// ([`preview_of`]). Returns nothing.
fn add_to_preview(preview: &mut String, text: &str) {
    let gap = usize::from(!preview.is_empty());
    let more = preview_of(text, PREVIEW_CHARS.saturating_sub(preview.chars().count() + gap));
    if !more.is_empty() {
        if gap > 0 {
            preview.push(' ');
        }
        preview.push_str(&more);
    }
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
/// the non-empty ids in header order, as Rimu keeps them
/// ([`rimu_model::message_id_as_kept`]).
fn id_list(value: Option<TextList<'_>>) -> Vec<String> {
    let Some(list) = value else { return Vec::new() };
    list.iter()
        .flat_map(|chunk| chunk.split_whitespace())
        .map(message_id_as_kept)
        .filter(|id| !id.is_empty())
        .collect()
}

/// Convert a parsed address header into owned [`Address`]es.
///
/// Input: the header's address value, if present. Groups are flattened and
/// e-mail addresses are tidied as Rimu keeps them
/// ([`rimu_model::mailbox_as_kept`]): the domain and an ASCII local part
/// lower-cased, a local part with a character outside ASCII as written,
/// since `Rémi@` and `rémi@` are two mailboxes and a reply must go to,
/// and be sent from, the one that was written. Returns the addresses in
/// header order.
fn addresses(list: Option<AddressList<'_>>) -> Vec<Address> {
    let Some(list) = list else { return Vec::new() };
    list.mailboxes()
        .map(|m| Address {
            name: m.name().and_then(honest_name),
            email: m.address().map(rimu_model::mailbox_as_kept).filter(|s| !s.is_empty()),
        })
        .filter(|a| a.name.is_some() || a.email.is_some())
        .collect()
}

/// Describe one attachment part, extracting its text.
///
/// Inputs: the file, the text extractor and what is left of the message's
/// extraction budget (the text is cut to it, and the extractor is not called
/// once it is spent; the name is kept). A nested message becomes a
/// `message/rfc822` attachment whose text is its subject and body (not its
/// own attachments), charged to the budget as it is collected. A body is
/// transfer-decoded only when it is handed to the extractor; its size is
/// measured without decoding.
fn attachment_of(
    file: &MessageFile<'_>,
    extract: Extractor<'_>,
    budget: &mut ExtractionBudget,
) -> ParsedAttachment {
    let MessageFile { part, inline } = file;
    let mime = part
        .content_type()
        .map(|ct| match ct.subtype() {
            Some(sub) => format!("{}/{}", ct.ctype(), sub),
            None => ct.ctype().to_string(),
        })
        .unwrap_or_else(|| "application/octet-stream".to_string())
        .to_lowercase();
    let filename = part.attachment_name().and_then(honest_name);
    let content_id = part.content_id().map(normalize_content_id).filter(|s| !s.is_empty());

    match part.kind() {
        PartKind::Message(nested) => {
            let subject = nested.subject().unwrap_or_default().to_string();
            let text = budget.nested(&subject, nested.text_bodies());
            ParsedAttachment {
                filename: filename.or_else(|| honest_name(&format!("{subject}.eml"))),
                mime: "message/rfc822".to_string(),
                size: part.decoded_len() as u64,
                content_id,
                inline: *inline,
                text,
            }
        }
        PartKind::Text | PartKind::Html | PartKind::Binary | PartKind::InlineBinary | PartKind::Multipart => {
            let size = part.decoded_len();
            ParsedAttachment {
                text: budget.extract(extract, size, || extractor_bytes(part), &mime, filename.as_deref()),
                filename,
                mime,
                size: size as u64,
                content_id,
                inline: *inline,
            }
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
    /// Behavior: only an attachment `rimu_extract` has a format for is
    /// decoded and handed to the extractor, and only while characters are
    /// left, one of the remaining files is free and its size fits the
    /// remaining bytes (a smaller one later may still fit); it then uses up
    /// one file and its size. Any other attachment costs nothing and is
    /// never decoded.
    /// Inputs: the extractor, the attachment's decoded size, a closure that
    /// decodes it, its MIME type and file name. Returns the text, cut to the
    /// characters left, or `None`.
    fn extract<'d>(
        &mut self,
        extract: Extractor<'_>,
        len: usize,
        data: impl FnOnce() -> Cow<'d, [u8]>,
        mime: &str,
        filename: Option<&str>,
    ) -> Option<String> {
        if self.chars == 0 || !rimu_extract::is_supported(mime, filename) || self.files == 0 || len > self.bytes {
            return None;
        }
        self.files -= 1;
        self.bytes -= len;
        self.keep(extract(&data(), mime, filename)?)
    }

    /// Collect an attached message's text within the budget.
    ///
    /// Behavior: once the characters are spent nothing is read; otherwise
    /// the text is collected only up to what is left (and at most
    /// [`MAX_BODY_CHARS`]), see [`nested_text`], and uses that up.
    /// Inputs: the attached message's subject and its text bodies, read
    /// lazily. Returns the text, or `None` when no characters were left.
    fn nested<'b>(&mut self, subject: &str, bodies: impl Iterator<Item = Cow<'b, str>>) -> Option<String> {
        if self.chars == 0 {
            return None;
        }
        self.keep(nested_text(subject, bodies, MAX_BODY_CHARS.min(self.chars)))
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

/// The text of an attached message: its subject and its text bodies, one
/// per line, cut to `limit` characters.
///
/// Behavior: no further body is read once the text already holds `limit`
/// characters (judged from its length, at most four bytes a character), so
/// a message with many bodies costs no more than the limit needs.
/// Inputs: the subject, the text bodies (read lazily) and the most
/// characters to keep. Returns the text.
fn nested_text<'b>(subject: &str, mut bodies: impl Iterator<Item = Cow<'b, str>>, limit: usize) -> String {
    let mut text = subject.to_string();
    while text.len() < limit.saturating_mul(4) {
        let Some(body) = bodies.next() else { break };
        text.push('\n');
        text.push_str(&body);
    }
    truncate_chars(&mut text, limit);
    text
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

    /// Parse a message whose only part is plain text.
    ///
    /// Input: the body. Returns the message as it is listed.
    fn plain(body: &str) -> ParsedMessage {
        let raw = format!("Subject: x\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n{body}\r\n");
        parse_message(raw.as_bytes(), &no_extract).unwrap()
    }

    #[test]
    fn an_html_document_sent_as_plain_text_loses_its_tags() {
        for body in [
            "<html>A login event has been detected on your account.<br>Was it you?</html>",
            "<!DOCTYPE html>\r\n<HTML><HEAD><style>p { color: red }</style></HEAD>\r\n\
             <BODY><p>A login event has been detected on your account.</p><p>Was it you?</p></BODY></HTML>",
            "\r\n\r\n  <html lang=\"en\"><p>A login event has been detected on your account.</p>Was it you?</html>",
            "\u{FEFF}<html>A login event has been detected on your account.<br>Was it you?</html>",
        ] {
            let msg = plain(body);
            assert_eq!(msg.preview, "A login event has been detected on your account. Was it you?", "{body:?}");
            assert!(!msg.body_text.contains('<') && !msg.body_text.contains("color"), "{:?}", msg.body_text);
            assert!(!msg.has_html, "the part is still declared as plain text");
        }
    }

    #[test]
    fn html_in_the_plain_part_beside_an_html_part_loses_its_tags() {
        let raw = "Subject: x\r\nContent-Type: multipart/alternative; boundary=\"b\"\r\n\r\n\
--b\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\
<html>A login event has been detected on your account</html>\r\n\
--b\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<html><b>A login event</b> has been detected on your account</html>\r\n--b--\r\n";
        let msg = parse_message(raw.as_bytes(), &no_extract).unwrap();
        assert_eq!(msg.preview, "A login event has been detected on your account");
        assert!(!msg.body_text.contains('<'), "{:?}", msg.body_text);
        assert!(msg.has_html);
    }

    #[test]
    fn plain_text_that_is_no_html_document_stays_as_written() {
        for body in ["Start the page with <html> and end it with </html>.", "<htmlish> is not a tag, 1 < 2 &amp; so on"]
        {
            let msg = plain(body);
            assert_eq!(msg.body_text.trim_end(), body);
            assert_eq!(msg.preview, body);
        }
    }

    #[test]
    fn a_preview_leaves_out_tags_left_in_plain_text() {
        let body = "<link rel=stylesheet href=https://cdn.example.com/css/font-face.css>\r\n\r\nThe Weekly\r\n\
https://click.example.com/?qs=1\r\n\r\nWrite to <editor@example.com>";
        let msg = plain(body);
        assert_eq!(msg.preview, "The Weekly https://click.example.com/?qs=1 Write to <editor@example.com>");
        assert_eq!(
            msg.body_text.trim_end().replace('\r', ""),
            body.replace('\r', ""),
            "the text itself stays as written"
        );
    }

    #[test]
    fn a_preview_keeps_tags_an_html_part_shows_as_text() {
        let raw = "Subject: x\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<p>Write &lt;p class=&quot;x&quot;&gt;Hi&lt;/p&gt;</p>\r\n";
        let msg = parse_message(raw.as_bytes(), &no_extract).unwrap();
        assert_eq!(msg.preview, "Write <p class=\"x\">Hi</p>");
    }

    /// A whole document says the same whichever type it was sent as: what
    /// looks like a tag in its text was written out to be read.
    #[test]
    fn a_document_sent_as_plain_text_keeps_the_tags_it_shows() {
        let document = "<html><body><p>Use &lt;title&gt;Quarterly figures&lt;/title&gt; and &lt;br&gt; \
                        today.</p></body></html>";
        for mime in ["text/html", "text/plain"] {
            let raw = format!("Subject: x\r\nContent-Type: {mime}; charset=utf-8\r\n\r\n{document}\r\n");
            let msg = parse_message(raw.as_bytes(), &no_extract).unwrap();
            assert_eq!(msg.preview, "Use <title>Quarterly figures</title> and <br> today.", "{mime}");
            assert_eq!(msg.body_text.trim(), msg.preview, "{mime}");
            let source = parse_message_uncapped(raw.as_bytes(), &no_extract).unwrap().body_text;
            assert_eq!(source.trim_end() == document, mime == "text/plain", "{mime}: {source:?}");
        }
    }

    #[test]
    fn a_preview_joins_the_text_parts_within_its_limit() {
        let raw = |first: &str| {
            format!(
                "Subject: x\r\nContent-Type: multipart/mixed; boundary=\"b\"\r\n\r\n\
--b\r\nContent-Type: text/plain\r\n\r\n{first}\r\n--b\r\nContent-Type: text/plain\r\n\r\n<br>two words\r\n--b--\r\n"
            )
        };
        let preview = |first: &str| parse_message(raw(first).as_bytes(), &no_extract).unwrap().preview;
        assert_eq!(preview("One"), "One two words");
        assert_eq!(preview(""), "two words");
        assert_eq!(preview(&"a".repeat(195)), format!("{} two", "a".repeat(195)));
        assert_eq!(preview(&"a".repeat(PREVIEW_CHARS)), "a".repeat(PREVIEW_CHARS));
    }

    #[test]
    fn the_uncapped_parse_keeps_an_html_document_as_the_user_typed_it() {
        let body = "<html>\r\n<p>My page &amp; yours</p>\r\n</html>";
        let raw = format!("Subject: x\r\n\r\n{body}\r\n");
        let msg = parse_message_uncapped(raw.as_bytes(), &no_extract).unwrap();
        assert_eq!(msg.body_text.trim_end(), body);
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
        assert!(a.message_id.starts_with("rimu-"));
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

    /// Attachments without an extractor (images, audio) neither use up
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
        assert!(budget.extract(&extract, 6, || Cow::Owned(vec![0; 6]), "text/plain", None).is_some());
        assert!(
            budget.extract(&extract, 6, || unreachable!("not decoded"), "text/plain", None).is_none(),
            "6 bytes do not fit in 4"
        );
        assert!(budget.extract(&extract, 4, || Cow::Owned(vec![0; 4]), "text/plain", None).is_some());
        assert!(
            budget.extract(&extract, 1, || unreachable!("not decoded"), "text/plain", None).is_none(),
            "nothing left"
        );
        assert_eq!(counting.calls(), 2);
    }

    /// An attachment is decoded only when it goes to the extractor: not once
    /// the text is spent, and not when `rimu_extract` has no format for it.
    #[test]
    fn attachments_are_decoded_only_for_the_extractor() {
        let counting = Counting::new(1);
        let extract = |data: &[u8], mime: &str, name: Option<&str>| counting.extract(data, mime, name);
        let mut budget = ExtractionBudget { files: 10, bytes: 100, chars: 1 };
        assert!(budget.extract(&extract, 3, || unreachable!("not decoded"), "image/jpeg", Some("a.jpg")).is_none());
        assert!(budget
            .extract(&extract, 3, || unreachable!("not decoded"), "application/x-gzip", Some("a.gz"))
            .is_none());
        assert!(budget.extract(&extract, 3, || Cow::Owned(vec![1; 3]), "text/plain", None).is_some());
        assert!(
            budget.extract(&extract, 3, || unreachable!("not decoded"), "text/plain", None).is_none(),
            "text spent"
        );
        assert_eq!(counting.calls(), 1);
    }

    /// Images are not handed to the extractor, yet keep their
    /// name and their decoded size.
    #[test]
    fn unsupported_attachments_keep_name_and_size_without_the_extractor() {
        let raw = many_attachments(3, "image/jpeg", "jpg", "jpegbytes");
        let raw = raw.replace(
            "Content-Disposition: attachment",
            "Content-Transfer-Encoding: base64\r\nContent-Disposition: attachment",
        );
        let raw = raw.replace("jpegbytes", "AAECAwQ=");
        let counting = Counting::new(5);
        let extract = |data: &[u8], mime: &str, name: Option<&str>| counting.extract(data, mime, name);
        let msg = parse_message(raw.as_bytes(), &extract).unwrap();
        assert_eq!(counting.calls(), 0);
        assert_eq!(msg.attachments.len(), 3);
        assert!(msg.attachments.iter().all(|a| a.size == 5 && a.text.is_none()), "{:?}", msg.attachments);
        assert!(msg.attachments.iter().enumerate().all(|(i, a)| a.filename == Some(format!("a{i}.jpg"))));
    }

    /// A message/rfc822 part holding `inner`, with `subject`.
    fn attached_message(subject: &str, inner: &str) -> String {
        format!("--b\r\nContent-Type: message/rfc822\r\n\r\nSubject: {subject}\r\n{inner}\r\n")
    }

    /// Ordinary forwarded mail keeps its attached message's text.
    #[test]
    fn forwarded_message_text_is_indexed() {
        let mut raw = String::from("Subject: Fwd\r\nContent-Type: multipart/mixed; boundary=\"b\"\r\n\r\n--b\r\nContent-Type: text/plain\r\n\r\nfyi\r\n");
        raw.push_str(&attached_message("Quarterly plan", "\r\nthe plan is attached below"));
        raw.push_str("--b--\r\n");
        let msg = parse_message(raw.as_bytes(), &no_extract).unwrap();
        assert_eq!(msg.attachments.len(), 1);
        assert_eq!(msg.attachments[0].text.as_deref(), Some("Quarterly plan\nthe plan is attached below"));
    }

    /// A chain of attached messages thousands deep parses without
    /// overflowing the stack, and only the first level's text is collected
    /// (an attached message's own attachments are not read).
    #[test]
    fn deeply_nested_attached_messages_stop_early() {
        let depth = 5_000;
        let mut inner = String::from("Subject: bottom\r\n\r\ndeepest words\r\n");
        for level in (0..depth).rev() {
            inner = format!(
                "Subject: level {level}\r\nContent-Type: multipart/mixed; boundary=\"b{level}\"\r\n\r\n\
                 --b{level}\r\nContent-Type: text/plain\r\n\r\ntext of level {level}\r\n\
                 --b{level}\r\nContent-Type: message/rfc822\r\n\r\n{inner}\r\n--b{level}--\r\n"
            );
        }
        let started = std::time::Instant::now();
        let msg = parse_message(inner.as_bytes(), &no_extract).unwrap();
        assert!(started.elapsed() < std::time::Duration::from_secs(10), "{:?}", started.elapsed());
        assert_eq!(msg.attachments.len(), 1);
        let text = msg.attachments[0].text.as_deref().unwrap();
        assert!(text.starts_with("level 1\ntext of level 1"), "{text}");
        assert!(!text.contains("level 2") && !text.contains("deepest"), "{text}");
    }

    /// Thousands of small attached messages share the character budget:
    /// text is collected until it is spent, and every one keeps its name.
    /// (mail-parser stops at 10,000 parts, two for each of these.)
    #[test]
    fn many_attached_messages_share_the_text_budget() {
        let count = 4_000;
        let body = "y".repeat(100);
        let mut raw = String::from("Subject: many\r\nContent-Type: multipart/mixed; boundary=\"b\"\r\n\r\n--b\r\nContent-Type: text/plain\r\n\r\nsee\r\n");
        for index in 0..count {
            raw.push_str(&attached_message(&format!("m{index}"), &format!("\r\n{body}")));
        }
        raw.push_str("--b--\r\n");
        let msg = parse_message(raw.as_bytes(), &no_extract).unwrap();
        assert_eq!(msg.attachments.len(), count);
        assert!(msg.attachments.iter().enumerate().all(|(i, a)| a.filename == Some(format!("m{i}.eml"))));
        let total: usize = msg.attachments.iter().filter_map(|a| a.text.as_ref()).map(|t| t.chars().count()).sum();
        assert_eq!(total, MAX_ATTACHMENT_TEXT_CHARS);
        assert!(msg.attachments.last().unwrap().text.is_none());
    }

    /// A name cannot turn the text after it around to look like another one.
    #[test]
    fn names_lose_the_characters_that_reverse_them() {
        let raw = "From: \"Bank\u{202E}knaB\u{202C}\" <a@x.io>\r\nTo: \u{2066}\u{2069} <b@x.io>\r\n\
                   Content-Type: multipart/mixed; boundary=\"b\"\r\n\r\n--b\r\nContent-Type: application/pdf\r\n\
                   Content-Disposition: attachment; filename=\"invoice\u{202E}fdp.exe\"\r\n\r\nx\r\n--b\r\n\
                   Content-Type: message/rfc822\r\n\r\nSubject: a\u{202E}b\r\n\r\nHi\r\n--b--\r\n";
        let msg = parse_message(raw.as_bytes(), &no_extract).unwrap();
        assert_eq!(msg.from[0].name.as_deref(), Some("BankknaB"));
        assert_eq!(msg.to[0].name, None);
        let names: Vec<_> = msg.attachments.iter().map(|a| a.filename.as_deref()).collect();
        assert_eq!(names, [Some("invoicefdp.exe"), Some("ab.eml")]);
        // Marks and joiners belong to the way names are written.
        assert_eq!(honest_name("علی\u{200C}رضا").as_deref(), Some("علی\u{200C}رضا"));
    }

    /// An attached message's text is collected only up to what is left of
    /// the budget, and not at all once it is spent.
    #[test]
    fn attached_message_text_is_cut_to_the_budget_while_collected() {
        let bodies = ["first part", "second part", "third"].into_iter().map(Cow::Borrowed);
        assert_eq!(nested_text("Subject", bodies, 12), "Subject\nfirs");
        let bodies = std::iter::once(Cow::Borrowed("abcdefgh")).chain(std::iter::from_fn(|| unreachable!("not read")));
        assert_eq!(nested_text("S", bodies, 2), "S\n", "no body is read once the limit is reached");
        let mut spent = ExtractionBudget { files: 1, bytes: 1, chars: 0 };
        assert_eq!(spent.nested("Subject", std::iter::from_fn(|| unreachable!("not read"))), None);
        let mut budget = ExtractionBudget { files: 1, bytes: 1, chars: 5 };
        assert_eq!(budget.nested("Subject", std::iter::empty()), Some("Subje".to_string()));
        assert_eq!(budget.chars, 0);
    }
}
