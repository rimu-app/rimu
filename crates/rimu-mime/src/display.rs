//! Getting the parts of a message that are shown to the reader.

use mail_parser::PartKind;

use crate::charset::part_text;
use crate::files::message_files;
use crate::ids::normalize_content_id;
use crate::text::honest_name;
use crate::unwrapped::with_message;

/// The body of a message as it should be displayed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DisplayBody {
    /// An HTML body, exactly as sent. It is hostile input: pass it through
    /// the sanitizer before showing it.
    Html(String),
    /// A plain-text body.
    Text(String),
}

/// An image or other part referenced from the HTML body by `cid:`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InlinePart {
    /// Lower-cased MIME type, e.g. `image/png`.
    pub mime: String,
    /// The decoded bytes.
    pub data: Vec<u8>,
}

/// A file attached to a message, with its bytes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AttachmentData {
    /// File name; a neutral default when the part has none.
    pub filename: String,
    /// Lower-cased MIME type.
    pub mime: String,
    /// The decoded bytes.
    pub data: Vec<u8>,
}

/// Extract one regular attachment.
///
/// Inputs: the raw message and the attachment's position among the
/// non-inline attachments, counted as [`crate::parse_message`] lists them.
/// Returns the file, named as it is listed (without control characters and
/// marks that turn the text around), or `None` when there is no such
/// attachment.
pub fn attachment_data(raw: &[u8], index: usize) -> Option<AttachmentData> {
    with_message(raw, |msg| {
        let file = message_files(msg).into_iter().filter(|file| !file.inline).nth(index)?;
        Some(data_of(&file.part))
    })
}

/// Extract one attachment, inline ones included.
///
/// Inputs: the raw message and the attachment's position in the
/// `attachments` of [`crate::parse_message`], which is also its position in
/// the store. Returns the file, or `None` when there is no such attachment.
pub fn listed_attachment_data(raw: &[u8], position: usize) -> Option<AttachmentData> {
    with_message(raw, |msg| {
        let file = message_files(msg).into_iter().nth(position)?;
        Some(data_of(&file.part))
    })
}

/// The listed name, the type and the decoded bytes of an attachment part.
fn data_of(part: &mail_parser::MessagePart<'_>) -> AttachmentData {
    AttachmentData {
        filename: part.attachment_name().and_then(honest_name).unwrap_or_else(|| "attachment".into()),
        mime: mime_of(part),
        data: part.decoded().into_owned(),
    }
}

/// The lower-cased MIME type of a part.
///
/// Input: the part. Returns `type/subtype`, or `application/octet-stream`
/// when the part declares none.
fn mime_of(part: &mail_parser::MessagePart<'_>) -> String {
    part.content_type()
        .map(|ct| match ct.subtype() {
            Some(sub) => format!("{}/{}", ct.ctype(), sub),
            None => ct.ctype().to_string(),
        })
        .unwrap_or_else(|| "application/octet-stream".to_string())
        .to_lowercase()
}

/// Pick the body to display.
///
/// Input: the raw message. The HTML alternative is preferred; a message with
/// only plain text yields text. A body in several pieces, as Apple Mail
/// sends it around a photo and mailing lists around their footer, is put
/// together in order; a piece of plain text among HTML becomes HTML. A
/// message that is nothing but files yields an empty text. Returns `None`
/// for input that is not a message or has nothing in it.
pub fn display_body(raw: &[u8]) -> Option<DisplayBody> {
    with_message(raw, |msg| {
        if msg.html_body().any(|part| is_html(&part)) {
            return Some(DisplayBody::Html(whole_html(msg)?));
        }
        let text: Vec<String> = msg.text_body().filter_map(|part| part_text(&part)).map(|t| t.into_owned()).collect();
        if text.is_empty() && message_files(msg).is_empty() {
            return None;
        }
        Some(DisplayBody::Text(text.join("\n")))
    })
}

/// Whether a part is HTML. Input: the part.
fn is_html(part: &mail_parser::MessagePart<'_>) -> bool {
    match part.kind() {
        PartKind::Html => true,
        PartKind::Text | PartKind::Binary | PartKind::InlineBinary | PartKind::Message(_) | PartKind::Multipart => {
            false
        }
    }
}

/// The texts of a message's HTML body as one HTML text.
///
/// Input: the message. A single one is returned exactly as sent. Of several,
/// the blank ones are left out; HTML documents simply follow each other,
/// which every HTML parser reads as one. Returns `None` when no text can be
/// read.
fn whole_html(msg: &mail_parser::Message<'_>) -> Option<String> {
    let mut whole: Option<String> = None;
    for part in msg.html_body() {
        let Some(text) = part_text(&part) else { continue };
        let html = if is_html(&part) { text.into_owned() } else { text_as_html(&text) };
        match &mut whole {
            None => whole = Some(html),
            Some(_) if is_blank_html(&html) => {}
            Some(whole) => {
                whole.push('\n');
                whole.push_str(&html);
            }
        }
    }
    whole
}

/// Whether HTML shows neither text nor a picture. Input: the HTML.
fn is_blank_html(html: &str) -> bool {
    !html.to_ascii_lowercase().contains("<img") && rimu_extract::html_to_text(html).trim().is_empty()
}

/// Plain text as HTML that looks the same. Input: the text.
fn text_as_html(text: &str) -> String {
    let escaped = text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;");
    format!("<div>{}</div>", escaped.trim_end().replace("\r\n", "\n").replace('\n', "<br>\n"))
}

/// Find the part an inline image reference (`cid:`) names.
///
/// Inputs: the raw message and the content id from the reference, with or
/// without angle brackets. The part is, in this order, the one whose
/// `Content-ID` is exactly the id, the first whose `Content-ID` differs from
/// it only in letter case (some senders and gateways change the case on one
/// side), or the first whose `Content-Location` is the id (a few senders
/// name the part that way and give it no `Content-ID`). Returns the part's
/// type and bytes, or `None` if no part matches. The type is the declared
/// one, except that a part declared as something other than an image whose
/// bytes are an image is reported as that image (see `sniff_image`).
pub fn inline_part(raw: &[u8], content_id: &str) -> Option<InlinePart> {
    let wanted = normalize_content_id(content_id);
    with_message(raw, |msg| {
        let id_of = |part: &mail_parser::MessagePart<'_>| part.content_id().map(normalize_content_id);
        let part = msg
            .parts()
            .find(|part| id_of(part).as_deref() == Some(wanted.as_str()))
            .or_else(|| msg.parts().find(|part| id_of(part).is_some_and(|id| id.eq_ignore_ascii_case(&wanted))))
            .or_else(|| msg.parts().find(|part| part.content_location().map(str::trim) == Some(wanted.as_str())))?;
        let data = part.decoded().into_owned();
        let declared = mime_of(&part);
        let mime =
            if declared.starts_with("image/") { declared } else { sniff_image(&data).map_or(declared, str::to_string) };
        Some(InlinePart { mime, data })
    })
}

/// What tells the bytes of an inline image from those of others.
///
/// Inputs: as for [`inline_part`]. Returns a digest, or `None` if no part
/// matches.
pub fn inline_part_digest(raw: &[u8], content_id: &str) -> Option<String> {
    inline_part(raw, content_id).map(|part| blake3::hash(&part.data).to_hex().to_string())
}

/// Recognise an image by the signature at the start of its bytes.
///
/// Input: the decoded bytes of a part. Some mail programs send an inline
/// image as `application/octet-stream`; the reader shows only images, so such
/// a part needs its real type. Only raster formats with a fixed signature are
/// recognised (PNG, JPEG, GIF, WebP, BMP, TIFF, HEIC and AVIF); text formats
/// such as SVG are not guessed. Returns the MIME type, or `None` when the
/// bytes start like none of them.
pub(crate) fn sniff_image(data: &[u8]) -> Option<&'static str> {
    if data.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some("image/png")
    } else if data.starts_with(b"\xff\xd8\xff") {
        Some("image/jpeg")
    } else if data.starts_with(b"GIF87a") || data.starts_with(b"GIF89a") {
        Some("image/gif")
    } else if data.len() >= 12 && data.starts_with(b"RIFF") && &data[8..12] == b"WEBP" {
        Some("image/webp")
    } else if data.starts_with(b"II*\0") || data.starts_with(b"MM\0*") {
        Some("image/tiff")
    } else if data.len() >= 12 && &data[4..8] == b"ftyp" {
        match &data[8..12] {
            b"heic" | b"heix" | b"mif1" | b"msf1" => Some("image/heic"),
            b"avif" | b"avis" => Some("image/avif"),
            _ => None,
        }
    } else if data.len() >= 10 && data.starts_with(b"BM") && data[6..10] == [0, 0, 0, 0] {
        Some("image/bmp")
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{build_message, OutgoingAttachment, OutgoingMessage};

    /// A message with text, HTML and one inline image.
    fn rich() -> Vec<u8> {
        build_message(&OutgoingMessage {
            message_id: "m@x".into(),
            text: "plain version".into(),
            html: Some("<p>html <img src=\"cid:pic1\"> version</p>".into()),
            attachments: vec![OutgoingAttachment {
                filename: "pic.png".into(),
                mime: "image/png".into(),
                data: vec![1, 2, 3, 4],
                inline_cid: Some("pic1".into()),
            }],
            ..Default::default()
        })
    }

    /// A file is saved under the name that was listed, not under one that
    /// hides its ending.
    #[test]
    fn a_file_is_saved_under_the_name_it_is_listed_with() {
        let raw = "Content-Type: application/octet-stream\r\n\
            Content-Disposition: attachment; filename*=utf-8''invoice%E2%80%AEfdp.exe\r\n\r\nx";
        let listed = crate::parse_message(raw.as_bytes(), &crate::no_extract).unwrap();
        let file = attachment_data(raw.as_bytes(), 0).unwrap();
        assert_eq!(file.filename, "invoicefdp.exe");
        assert_eq!(listed.attachments[0].filename.as_deref(), Some("invoicefdp.exe"));
    }

    #[test]
    fn html_is_preferred_over_text() {
        let body = display_body(&rich()).unwrap();
        assert!(matches!(&body, DisplayBody::Html(html) if html.contains("<img src=\"cid:pic1\">")), "{body:?}");
    }

    #[test]
    fn a_text_only_message_yields_text() {
        let body = display_body(b"Subject: hi\r\n\r\njust text\r\n").unwrap();
        assert!(matches!(&body, DisplayBody::Text(text) if text.trim() == "just text"), "{body:?}");
        assert_eq!(display_body(b""), None);
    }

    #[test]
    fn attachments_are_extracted_by_position_skipping_inline_parts() {
        let raw = build_message(&OutgoingMessage {
            message_id: "m@x".into(),
            text: "see files".into(),
            html: Some("<img src=\"cid:p\">see files".into()),
            attachments: vec![
                OutgoingAttachment {
                    filename: "pic.png".into(),
                    mime: "image/png".into(),
                    data: vec![9],
                    inline_cid: Some("p".into()),
                },
                OutgoingAttachment {
                    filename: "a.txt".into(),
                    mime: "text/plain".into(),
                    data: b"first".to_vec(),
                    inline_cid: None,
                },
                OutgoingAttachment {
                    filename: "b.pdf".into(),
                    mime: "application/pdf".into(),
                    data: b"%PDF".to_vec(),
                    inline_cid: None,
                },
            ],
            ..Default::default()
        });
        let listed = crate::parse_message(&raw, &crate::no_extract).unwrap();
        let regular: Vec<_> = listed.attachments.iter().filter(|a| !a.inline).collect();
        assert_eq!(regular.len(), 2);
        let second = attachment_data(&raw, 1).unwrap();
        assert_eq!(
            (second.filename.as_str(), second.mime.as_str(), second.data.as_slice()),
            ("b.pdf", "application/pdf", &b"%PDF"[..])
        );
        assert_eq!(attachment_data(&raw, 0).unwrap().data, b"first");
        // By their position in the parsed message.
        for (position, attachment) in listed.attachments.iter().enumerate() {
            let data = listed_attachment_data(&raw, position).unwrap();
            let name = attachment.filename.as_deref().unwrap_or("attachment");
            assert_eq!((data.filename.as_str(), &data.mime), (name, &attachment.mime));
            assert_eq!(data.data.len() as u64, attachment.size);
        }
        assert_eq!(listed_attachment_data(&raw, listed.attachments.len()), None);
        assert_eq!(attachment_data(&raw, 2), None);
    }

    #[test]
    fn inline_parts_are_found_by_content_id() {
        let part = inline_part(&rich(), "<pic1>").unwrap();
        assert_eq!((part.mime.as_str(), part.data.as_slice()), ("image/png", &[1u8, 2, 3, 4][..]));
        assert_eq!(inline_part(&rich(), "pic1").unwrap().data, vec![1, 2, 3, 4]);
        assert_eq!(inline_part(&rich(), "other"), None);
    }

    /// A related message whose one inline part has the given headers and base64 body.
    fn related(part_headers: &str, base64: &str) -> Vec<u8> {
        format!(
            "From: a@x\r\nSubject: s\r\nMIME-Version: 1.0\r\n\
             Content-Type: multipart/related; boundary=\"b\"\r\n\r\n\
             --b\r\nContent-Type: text/html\r\n\r\n<p>hi</p>\r\n\
             --b\r\n{part_headers}Content-Transfer-Encoding: base64\r\n\r\n{base64}\r\n--b--\r\n"
        )
        .into_bytes()
    }

    /// A 1 px PNG, base64.
    const PNG: &str =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";

    #[test]
    fn an_image_sent_as_a_generic_file_is_served_as_the_image_it_is() {
        let raw = related(
            "Content-Type: application/octet-stream; name=\"image001.png\"\r\nContent-ID: <image001.png@01DB>\r\n",
            PNG,
        );
        assert_eq!(inline_part(&raw, "image001.png@01DB").unwrap().mime, "image/png");
        // Bytes that are no image keep the declared type, whatever the name says.
        let fake = related(
            "Content-Type: application/octet-stream; name=\"image001.png\"\r\nContent-ID: <f@x>\r\n",
            "PGh0bWw+",
        );
        assert_eq!(inline_part(&fake, "f@x").unwrap().mime, "application/octet-stream");
    }

    #[test]
    fn image_bytes_are_recognised_by_their_signature() {
        for (bytes, mime) in [
            (&b"\x89PNG\r\n\x1a\n...."[..], Some("image/png")),
            (&b"\xff\xd8\xff\xe0...."[..], Some("image/jpeg")),
            (&b"GIF89a...."[..], Some("image/gif")),
            (&b"GIF87a...."[..], Some("image/gif")),
            (&b"RIFF\x10\0\0\0WEBPVP8 "[..], Some("image/webp")),
            (&b"BM\x10\0\0\0\0\0\0\0"[..], Some("image/bmp")),
            (&b"II*\0\x08\0\0\0"[..], Some("image/tiff")),
            (&b"MM\0*\0\0\0\x08"[..], Some("image/tiff")),
            (&b"\0\0\0\x18ftypheic\0\0\0\0"[..], Some("image/heic")),
            (&b"\0\0\0\x1cftypavif\0\0\0\0"[..], Some("image/avif")),
            (&b"<svg onload=x>"[..], None),
            (&b"RIFF\x10\0\0\0WAVEfmt "[..], None),
            (&b""[..], None),
        ] {
            assert_eq!(sniff_image(bytes), mime, "{bytes:?}");
        }
    }

    #[test]
    fn a_content_id_matches_whatever_its_letter_case() {
        let raw = related("Content-Type: image/png\r\nContent-ID: <Image001.PNG@01DB>\r\n", PNG);
        assert_eq!(inline_part(&raw, "image001.png@01db").unwrap().mime, "image/png");
    }

    #[test]
    fn an_exact_content_id_wins_over_one_that_differs_in_case() {
        let raw = String::from(
            "From: a@x\r\nMIME-Version: 1.0\r\nContent-Type: multipart/related; boundary=\"b\"\r\n\r\n\
             --b\r\nContent-Type: text/html\r\n\r\n<p>hi</p>\r\n\
             --b\r\nContent-Type: image/gif\r\nContent-ID: <A>\r\n\r\nGIF89a-upper\r\n\
             --b\r\nContent-Type: image/gif\r\nContent-ID: <a>\r\n\r\nGIF89a-lower\r\n--b--\r\n",
        );
        assert!(inline_part(raw.as_bytes(), "a").unwrap().data.starts_with(b"GIF89a-lower"));
        assert!(inline_part(raw.as_bytes(), "A").unwrap().data.starts_with(b"GIF89a-upper"));
    }

    #[test]
    fn an_image_is_found_by_its_content_location_when_no_content_id_matches() {
        let raw = related("Content-Type: image/png\r\nContent-Location: image001.png\r\n", PNG);
        assert_eq!(inline_part(&raw, "image001.png").unwrap().mime, "image/png");
        assert_eq!(inline_part(&raw, "image002.png"), None);
    }
}
