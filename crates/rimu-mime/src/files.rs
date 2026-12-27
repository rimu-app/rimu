//! Which parts of a message are its files, and which of them the reader sees
//! in the text.
//!
//! Mail programs disagree on both. Apple Mail and the iPhone send photos and
//! documents between two pieces of text, marked `inline` and without a
//! `Content-ID`; RFC 8621 counts such a photo as a piece of the body. Rimu
//! shows text and HTML only, so a file nothing in the HTML refers to would
//! not be seen at all. It is therefore a regular attachment here, whatever
//! its headers say about the place it wants.

use std::cell::OnceCell;
use std::collections::HashSet;

use mail_parser::{Message, MessagePart, PartKind};

use crate::charset::part_text;
use crate::ids::normalize_content_id;
use crate::text::honest_name;

/// The longest address looked for in the HTML, in bytes. Longer ones are
/// pictures written into the HTML (`data:`), not names of parts.
const MAX_REFERENCE: usize = 2_000;

/// A file of a message.
#[derive(Clone, Copy)]
pub(crate) struct MessageFile<'m> {
    /// The part.
    pub part: MessagePart<'m>,
    /// Whether it is marked inline and the HTML body shows it, so that it is
    /// not listed for the reader.
    pub inline: bool,
}

/// The files of a message, in the order of their parts.
///
/// Input: the message. These are all parts but the containers, the texts of
/// the body, a nameless image without a `Content-ID` (a signature logo, a
/// tracking pixel) and the signature half of a `multipart/signed`
/// (`signature.asc`, `smime.p7s`), which the reader shows as a mark on the
/// sender instead. The position in this list is the one an attachment is
/// stored and asked for by. Returns the files.
pub(crate) fn message_files<'m>(msg: &'m Message<'_>) -> Vec<MessageFile<'m>> {
    let shown = OnceCell::new();
    msg.root()
        .parts()
        .filter(|part| part.is_attachment() || is_media_in_body(part))
        .filter(is_file)
        .map(|part| {
            let inline = part.is_inline() && shown.get_or_init(|| References::of(msg)).name(&part);
            MessageFile { part, inline }
        })
        .collect()
}

/// Whether a part is a picture, a sound or a film among the texts of the
/// body, which `mail-parser` does not count as an attachment. Input: the
/// part.
fn is_media_in_body(part: &MessagePart<'_>) -> bool {
    match part.kind() {
        PartKind::Binary | PartKind::InlineBinary => part
            .content_type()
            .is_some_and(|ct| ["image", "audio", "video"].iter().any(|media| ct.ctype().eq_ignore_ascii_case(media))),
        PartKind::Text | PartKind::Html | PartKind::Message(_) | PartKind::Multipart => false,
    }
}

/// Whether a part is listed as a file: not a nameless image without a
/// `Content-ID` and not a signature. Input: the part.
fn is_file(part: &MessagePart<'_>) -> bool {
    if crate::signed::is_signature_part(part) {
        return false;
    }
    match part.kind() {
        PartKind::Message(_) => true,
        PartKind::Text | PartKind::Html | PartKind::Binary | PartKind::InlineBinary | PartKind::Multipart => {
            part.attachment_name().and_then(honest_name).is_some()
                || part.content_id().map(normalize_content_id).is_some_and(|id| !id.is_empty())
                || !part.content_type().is_some_and(|ct| ct.ctype().eq_ignore_ascii_case("image"))
        }
    }
}

/// What the HTML of a message may refer to.
///
/// The HTML is read once, however many files there are to look up.
struct References {
    /// Every piece of the HTML that can be an address: what stands between
    /// quotes, and what stands between those, spaces and parentheses (an
    /// attribute without quotes, a CSS `url()`). In lower case, with `%40`
    /// and the like decoded.
    pieces: HashSet<String>,
}

impl References {
    /// Read the HTML body. Input: the message.
    fn of(msg: &Message<'_>) -> Self {
        let mut pieces = HashSet::new();
        let ends = |c: char| c.is_whitespace() || matches!(c, '"' | '\'' | '<' | '>' | '(' | ')');
        for part in msg.html_body() {
            match part.kind() {
                PartKind::Html => {
                    let html = part_text(&part).unwrap_or_default();
                    for piece in html.split(['"', '\'']).chain(html.split(ends)) {
                        if piece.len() <= MAX_REFERENCE {
                            pieces.insert(as_reference(&piece.replace("&amp;", "&")));
                            if let Some((_, value)) = piece.split_once('=') {
                                pieces.insert(as_reference(value));
                            }
                        }
                    }
                }
                PartKind::Text
                | PartKind::Binary
                | PartKind::InlineBinary
                | PartKind::Message(_)
                | PartKind::Multipart => {}
            }
        }
        Self { pieces }
    }

    /// Whether the HTML names a part, by its `Content-ID` or its
    /// `Content-Location`, in any letter case.
    ///
    /// Input: the part.
    fn name(&self, part: &MessagePart<'_>) -> bool {
        let id = part.content_id().map(normalize_content_id).filter(|id| !id.is_empty());
        let location = part.content_location().filter(|location| !location.trim().is_empty());
        id.is_some_and(|id| self.pieces.contains(&as_reference(&format!("cid:{id}"))))
            || location.is_some_and(|location| {
                // `inline_part` looks a `cid:` up by the location as well.
                self.pieces.contains(&as_reference(location))
                    || self.pieces.contains(&as_reference(&format!("cid:{}", location.trim())))
            })
    }
}

/// An address in the form [`References`] compares. Input: the address.
fn as_reference(address: &str) -> String {
    percent_decoded(address.trim()).to_lowercase()
}

/// Text with its `%XX` sequences decoded.
///
/// Input: the text. A `%` that starts no such sequence stays, and bytes that
/// are no UTF-8 are replaced. Returns the text.
fn percent_decoded(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut at = 0;
    while at < bytes.len() {
        let digit = |place: usize| bytes.get(place).and_then(|byte| char::from(*byte).to_digit(16));
        match (bytes[at], digit(at + 1), digit(at + 2)) {
            (b'%', Some(high), Some(low)) => {
                out.push((high * 16 + low) as u8);
                at += 3;
            }
            (byte, _, _) => {
                out.push(byte);
                at += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

#[cfg(test)]
mod tests {
    use crate::{attachment_data, display_body, listed_attachment_data, no_extract, parse_message, DisplayBody};

    /// A `multipart/mixed` message of these parts, each with its headers.
    fn mixed(parts: &[&str]) -> Vec<u8> {
        let mut raw = String::from(
            "From: a@x\r\nMessage-ID: <1@x>\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n",
        );
        for part in parts {
            raw.push_str(&format!("--b\r\n{part}\r\n"));
        }
        raw.push_str("--b--\r\n");
        raw.into_bytes()
    }

    const HELLO: &str = "Content-Type: text/plain\r\n\r\nLook at this";
    const SENT_FROM: &str = "Content-Type: text/plain\r\n\r\nSent from my iPhone";
    const PHOTO: &str = "Content-Type: image/jpeg; name=IMG_1.jpeg\r\n\
        Content-Disposition: inline; filename=IMG_1.jpeg\r\nContent-Transfer-Encoding: base64\r\n\r\n/9j/";
    const PDF: &str = "Content-Type: application/pdf; name=a.pdf\r\n\
        Content-Disposition: inline; filename=a.pdf\r\n\r\n%PDF-1.4";
    const NOTE: &str = "Content-Type: application/pdf; name=b.pdf\r\n\
        Content-Disposition: attachment; filename=b.pdf\r\n\r\n%PDF-1.5";

    /// The names of the files listed for the reader and of those shown in
    /// the text; every listed one can be opened by its position.
    fn files(raw: &[u8]) -> (Vec<String>, Vec<String>) {
        let parsed = parse_message(raw, &no_extract).unwrap();
        for (position, file) in parsed.attachments.iter().enumerate() {
            let data = listed_attachment_data(raw, position).unwrap();
            assert_eq!((Some(&data.filename), &data.mime), (file.filename.as_ref(), &file.mime));
        }
        let (shown, listed): (Vec<_>, Vec<_>) = parsed.attachments.into_iter().partition(|file| file.inline);
        for (index, file) in listed.iter().enumerate() {
            assert_eq!(Some(attachment_data(raw, index).unwrap().filename), file.filename);
        }
        assert_eq!(attachment_data(raw, listed.len()), None);
        let names = |files: Vec<rimu_model::ParsedAttachment>| files.into_iter().filter_map(|f| f.filename).collect();
        (names(listed), names(shown))
    }

    #[test]
    fn photos_and_documents_between_texts_are_listed() {
        for parts in [&[HELLO, PHOTO, SENT_FROM][..], &[PHOTO, SENT_FROM], &[HELLO, PHOTO], &[PHOTO]] {
            assert_eq!(files(&mixed(parts)).0, ["IMG_1.jpeg"], "{parts:?}");
        }
        assert_eq!(files(&mixed(&[HELLO, PDF, PHOTO, SENT_FROM, NOTE])).0, ["a.pdf", "IMG_1.jpeg", "b.pdf"]);
    }

    #[test]
    fn a_message_that_is_only_a_photo_opens() {
        let body = display_body(&mixed(&[PHOTO]));
        assert_eq!(body, Some(DisplayBody::Text(String::new())));
    }

    #[test]
    fn a_picture_the_html_shows_is_not_listed_and_any_other_is() {
        let picture = |id: &str| format!("Content-Type: image/png; name={id}.png\r\nContent-ID: <{id}@X>\r\n\r\nx");
        let html = "Content-Type: text/html\r\n\r\n<img src=\"cid:One@x\"><b style=\"background:url(CID:two%40x)\">";
        let raw = String::from_utf8(mixed(&[html, &picture("one"), &picture("two"), &picture("three")])).unwrap();
        let (listed, shown) = files(raw.replace("multipart/mixed", "multipart/related").as_bytes());
        assert_eq!((listed, shown), (vec!["three.png".into()], vec!["one.png".to_string(), "two.png".into()]));
    }

    #[test]
    fn a_picture_shown_by_its_location_is_not_listed() {
        let html = "Content-Type: text/html\r\n\r\n<img src=\"http://x/a.png\">";
        let picture = "Content-Type: image/png; name=a.png\r\nContent-Location: http://x/a.png\r\n\
            Content-Disposition: inline\r\n\r\nx";
        assert_eq!(files(&mixed(&[html, picture])).1, ["a.png"]);
    }

    /// The files of an attached message stay inside it.
    #[test]
    fn an_attached_message_is_one_file() {
        let inner =
            String::from_utf8(mixed(&[HELLO, PHOTO])).unwrap().replace("=b\r\n", "=c\r\n").replace("--b", "--c");
        let attached =
            format!("Content-Type: message/rfc822; name=m.eml\r\nContent-Disposition: inline\r\n\r\n{inner}");
        assert_eq!(files(&mixed(&[HELLO, &attached])).0, ["m.eml"]);
    }

    /// Text after a photo is part of what is shown, in HTML too.
    #[test]
    fn every_text_of_the_body_is_shown() {
        let html = |text: &str| format!("Content-Type: text/html\r\n\r\n<html><body><p>{text}</p></body></html>");
        let shown = |parts: &[&str]| match display_body(&mixed(parts)) {
            Some(DisplayBody::Html(html)) => html,
            other @ (Some(DisplayBody::Text(_)) | None) => panic!("{other:?}"),
        };
        let both = shown(&[&html("Before"), PHOTO, &html("After")]);
        assert!(both.contains("Before") && both.contains("After"), "{both}");
        let footer = shown(&[&html("Before"), "Content-Type: text/plain\r\n\r\na <b> & c\r\nd"]);
        assert!(footer.contains("Before") && footer.contains("a &lt;b&gt; &amp; c<br>"), "{footer}");
        let first = shown(&["Content-Type: text/plain\r\n\r\nIntro", &html("After")]);
        assert!(first.find("Intro") < first.find("After") && first.contains("After"), "{first}");
        // A blank second text changes nothing.
        let one = "Content-Type: text/html\r\n\r\n<p>Only</p>";
        assert_eq!(
            shown(&[one, PHOTO, "Content-Type: text/html\r\n\r\n<html><body><br></body></html>"]),
            "<p>Only</p>"
        );
    }
}
