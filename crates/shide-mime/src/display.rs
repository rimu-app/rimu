//! Getting the parts of a message that are shown to the reader.

use mail_parser::{MessageParser, PartKind};

use crate::ids::normalize_message_id;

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

/// Pick the body to display.
///
/// Input: the raw message. The HTML alternative is preferred; a message with
/// only plain text yields text. Returns `None` for input that is not a
/// message or has no body at all.
pub fn display_body(raw: &[u8]) -> Option<DisplayBody> {
    let msg = MessageParser::new().parse(raw)?;
    let has_html = msg.html_body().any(|part| match part.kind() {
        PartKind::Html => true,
        PartKind::Text | PartKind::Binary | PartKind::InlineBinary | PartKind::Message(_) | PartKind::Multipart => {
            false
        }
    });
    if has_html {
        return msg.body_html(0).map(|html| DisplayBody::Html(html.into_owned()));
    }
    let text: Vec<String> = msg.text_bodies().map(|t| t.into_owned()).collect();
    if text.is_empty() {
        return None;
    }
    Some(DisplayBody::Text(text.join("\n")))
}

/// Find the part with a given `Content-ID`.
///
/// Inputs: the raw message and the content id, with or without angle
/// brackets. Returns the part's type and bytes, or `None` if no part has that
/// id.
pub fn inline_part(raw: &[u8], content_id: &str) -> Option<InlinePart> {
    let wanted = normalize_message_id(content_id);
    let msg = MessageParser::new().parse(raw)?;
    let part =
        msg.parts().find(|part| part.content_id().map(normalize_message_id).as_deref() == Some(wanted.as_str()))?;
    let mime = part
        .content_type()
        .map(|ct| match ct.subtype() {
            Some(sub) => format!("{}/{}", ct.ctype(), sub),
            None => ct.ctype().to_string(),
        })
        .unwrap_or_else(|| "application/octet-stream".to_string())
        .to_lowercase();
    Some(InlinePart { mime, data: part.decoded().into_owned() })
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
    fn inline_parts_are_found_by_content_id() {
        let part = inline_part(&rich(), "<pic1>").unwrap();
        assert_eq!((part.mime.as_str(), part.data.as_slice()), ("image/png", &[1u8, 2, 3, 4][..]));
        assert_eq!(inline_part(&rich(), "pic1").unwrap().data, vec![1, 2, 3, 4]);
        assert_eq!(inline_part(&rich(), "other"), None);
    }
}
