//! The text of a message part in the charset it was written in.
//!
//! `mail-parser` converts a part from the charset its `Content-Type`
//! declares. This module adds the cases it leaves out: an HTML part that
//! names its charset only inside the HTML, text in a charset `mail-parser`
//! knows but does not convert, and a text attachment handed on as bytes.

use std::borrow::Cow;

use mail_parser::{Charset, MessagePart, PartKind};

/// The charset a part's `Content-Type` declares.
///
/// Input: the part. Returns `None` when it declares none or an unknown one.
fn declared_charset(part: &MessagePart<'_>) -> Option<Charset> {
    Charset::from_label(part.content_type()?.attribute("charset")?.as_bytes())
}

/// The text of a text or HTML part.
///
/// Input: the part. The text is transfer-decoded and converted from the
/// declared charset. An HTML part that declares none is read in the one its
/// `<meta>` tag names (see [`rimu_extract::decode_by_meta_charset`]), and
/// any other part without one as UTF-8. Text in a charset that is not
/// converted (ISO-2022-KR, HZ-GB-2312) is read as UTF-8 as well, so its
/// Latin letters and links stay readable. Bytes that are not valid in the
/// charset become U+FFFD. Returns `None` for any other kind of part.
pub(crate) fn part_text<'m>(part: &MessagePart<'m>) -> Option<Cow<'m, str>> {
    if !part.is_text() {
        return None;
    }
    match declared_charset(part) {
        Some(Charset::Replacement) => Some(Charset::Utf8.decode_owned(part.decoded().into_owned()).into()),
        Some(_) => part.text(),
        None => match part.kind() {
            PartKind::Html => {
                rimu_extract::decode_by_meta_charset(&part.decoded()).map(Cow::Owned).or_else(|| part.text())
            }
            PartKind::Text | PartKind::Binary | PartKind::InlineBinary | PartKind::Message(_) | PartKind::Multipart => {
                part.text()
            }
        },
    }
}

/// The bytes of an attachment for the text extractor.
///
/// Input: the attachment's part. The extractor is not told the declared
/// charset and guesses one for text that is not UTF-8, so the text of a
/// part that declares one is converted to UTF-8 here. The bytes stay as
/// they are when the declaration says nothing (UTF-8, or the Latin charset
/// mail programs also write for text they did not look at), when they are
/// valid UTF-8 in spite of it, and for RTF, which names its own code page.
/// Returns the transfer-decoded bytes, converted or not.
pub(crate) fn extractor_bytes<'m>(part: &MessagePart<'m>) -> Cow<'m, [u8]> {
    let bytes = part.decoded();
    let Some(charset) = declared_charset(part).filter(|_| part.is_text()) else { return bytes };
    let says_nothing = matches!(charset, Charset::Utf8 | Charset::Windows1252 | Charset::Replacement);
    let is_utf8 = !bytes.is_ascii() && std::str::from_utf8(&bytes).is_ok();
    if says_nothing || is_utf8 || bytes.starts_with(b"{\\rtf") {
        return bytes;
    }
    Cow::Owned(charset.decode(&bytes).into_owned().into_bytes())
}
