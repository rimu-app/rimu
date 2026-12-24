//! The body of a message that is only in the TNEF stream.

use rimu_extract::{decode_by_meta_charset, extract_text, html_to_text, Limits};

use super::compressed_rtf;
use super::rtf_html;
use super::stream::{RawHtml, RawMessage};
use super::text::{charset_of, first_known};
use crate::display::DisplayBody;

/// The body to show for a message.
///
/// Input: the message. In this order: its HTML body, the HTML its formatted
/// body was made from, its plain text, and the text of its formatted body.
/// Blank ones are passed over. Returns `None` when there is none.
pub(super) fn body_of(message: &RawMessage<'_>) -> Option<DisplayBody> {
    let code_page = first_known(&[message.oem_code_page, message.message_code_page]);
    let html = message.html.map(|html| match html {
        RawHtml::Bytes(bytes) => decode_html(bytes, message),
        RawHtml::Text(text) => text.decode(code_page),
    });
    if let Some(html) = html.filter(|html| shows_something(html)) {
        return Some(DisplayBody::Html(html));
    }
    let rtf = message.compressed_rtf.and_then(compressed_rtf::unpack);
    let html = rtf.as_deref().and_then(rtf_html::html_of);
    if let Some(html) = html.filter(|html| shows_something(html)) {
        return Some(DisplayBody::Html(html));
    }
    let text = message.text.map(|text| text.decode(code_page)).filter(|text| !text.trim().is_empty());
    text.or_else(|| extract_text(&rtf?, "application/rtf", None, &Limits::default())).map(DisplayBody::Text)
}

/// Whether a message has a formatted body that cannot be unpacked.
///
/// Input: the message. Returns false for one without a formatted body, and
/// for one whose formatted body is only blank.
pub(super) fn is_damaged(message: &RawMessage<'_>) -> bool {
    message.compressed_rtf.is_some_and(|rtf| compressed_rtf::unpack(rtf).is_none())
}

/// The text of an HTML body stored as bytes.
///
/// Inputs: the bytes and their message. The charset is the one the message
/// names for its HTML, else the one the HTML names, else UTF-8 when the
/// bytes are valid in it, else the message's code page. Returns the HTML.
fn decode_html(bytes: &[u8], message: &RawMessage<'_>) -> String {
    let end = bytes.iter().rposition(|&byte| byte != 0).map_or(0, |last| last + 1);
    let bytes = &bytes[..end];
    if let Some(charset) = message.internet_code_page.and_then(charset_of) {
        return charset.decode(bytes).into_owned();
    }
    decode_by_meta_charset(bytes).unwrap_or_else(|| match std::str::from_utf8(bytes) {
        Ok(text) => text.to_string(),
        Err(_) => first_known(&[message.message_code_page, message.oem_code_page]).decode(bytes).into_owned(),
    })
}

/// Whether an HTML body has text or a picture.
///
/// Input: the HTML. Returns false for one that would show as a blank page.
fn shows_something(html: &str) -> bool {
    !html_to_text(html).trim().is_empty() || html.to_ascii_lowercase().contains("<img")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tnef::text::RawText;

    #[test]
    fn html_is_read_in_the_charset_it_is_in() {
        let html = |bytes: &'static [u8], internet, message| {
            let message = RawMessage {
                html: Some(RawHtml::Bytes(bytes)),
                internet_code_page: internet,
                message_code_page: message,
                ..Default::default()
            };
            body_of(&message)
        };
        let expected = |text: &str| Some(DisplayBody::Html(text.to_string()));
        assert_eq!(html(b"<p>\xd1\xf7\xb8\xf2</p>\0", Some(1251), None), expected("<p>Счёт</p>"));
        assert_eq!(html(b"<p>\xd1\xf7\xb8\xf2</p>", None, Some(1251)), expected("<p>Счёт</p>"));
        assert_eq!(html(b"<p>caf\xc3\xa9</p>", None, Some(1251)), expected("<p>café</p>"));
        let meta = "<meta charset=windows-1251><p>";
        assert_eq!(html(b"<meta charset=windows-1251><p>\xd1", None, None), expected(&format!("{meta}С")));
        assert_eq!(html(b"<p>&nbsp;</p>", None, None), None);
        assert_eq!(html(b"<IMG src=\"cid:a\">", None, None), expected("<IMG src=\"cid:a\">"));
    }

    #[test]
    fn the_formatted_body_gives_its_html_or_else_its_text() {
        let stored = |rtf: &str| {
            let mut bytes = 0u32.to_le_bytes().to_vec();
            bytes.extend((rtf.len() as u32).to_le_bytes());
            bytes.extend(b"MELA\0\0\0\0");
            bytes.extend(rtf.as_bytes());
            bytes
        };
        let html = stored("{\\rtf1\\ansi\\fromhtml1 {\\*\\htmltag64 <b>}Hi}");
        let plain = stored("{\\rtf1\\ansi Hi\\par there}");
        let text = Some(RawText::CodePage(b"Hi\r\nthere\0"));
        let body = |rtf, text| body_of(&RawMessage { compressed_rtf: Some(rtf), text, ..Default::default() });
        assert_eq!(body(&html, text), Some(DisplayBody::Html("<b>Hi".into())));
        assert_eq!(body(&plain, text), Some(DisplayBody::Text("Hi\r\nthere".into())));
        assert_eq!(body(&plain, None), Some(DisplayBody::Text("Hi\nthere".into())));
        assert_eq!(body(&plain, Some(RawText::CodePage(b" \r\n"))), Some(DisplayBody::Text("Hi\nthere".into())));
        assert_eq!(body(b"junk", None), None);
    }
}
