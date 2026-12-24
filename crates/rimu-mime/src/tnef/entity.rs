//! Writing what a TNEF stream holds as ordinary MIME entities.

use std::collections::HashSet;

use mail_builder::headers::address::Address;
use mail_builder::headers::content_type::ContentType;
use mail_builder::headers::date::Date;
use mail_builder::headers::text::Text;
use mail_parser::Charset;

use super::body::body_of;
use super::stream::{Content, RawFile, RawMessage, RawPerson};
use super::text::{first_known, RawText};
use crate::display::DisplayBody;
use crate::entity_writer::{leaf, multipart, write_field};
use crate::text::honest_name;

/// The most characters of a file name; the ending is kept.
const MAX_NAME_CHARS: usize = 255;
/// The most characters of a name's ending that is kept.
const MAX_ENDING_CHARS: usize = 16;
/// The most characters of a MIME type or a content id; longer ones are
/// dropped.
const MAX_TOKEN_CHARS: usize = 255;
/// The name of a file that has none.
const NAMELESS_FILE: &str = "attachment";
/// The type of a file whose type is not given.
const UNKNOWN_TYPE: &str = "application/octet-stream";
/// Seconds between the years 1601 and 1970.
const SECONDS_TO_1970: i64 = 11_644_473_600;
/// The first second after the year 9999, the last one a header can hold.
const END_OF_YEAR_9999: i64 = 253_402_300_800;

/// A file of a message, converted.
struct File<'a> {
    /// Its name, never empty.
    name: String,
    /// Its MIME type.
    mime: String,
    /// The id HTML refers to it by.
    content_id: Option<String>,
    /// What it holds.
    content: &'a Content<'a>,
}

/// The body and the files of a message, each written as a MIME entity.
pub(super) struct Entities {
    /// The body with the pictures it shows, if the message has one and it
    /// was asked for.
    pub body: Option<Vec<u8>>,
    /// Every other file, in order, each marked as an attachment.
    pub files: Vec<Vec<u8>>,
}

/// Write a message's body and files as MIME entities.
///
/// Inputs: the message and whether its body is wanted. A file the HTML body
/// refers to by its content id goes with the body; without the body it is
/// an attachment like the others. Returns the entities.
pub(super) fn entities_of(message: &RawMessage<'_>, wants_body: bool) -> Entities {
    let code_page = charset_of(message);
    let files = message.files.iter().filter_map(|file| convert(file, code_page));
    let attached = |file: File<'_>| written(&file, "attachment");
    let utf8 = |kind: &'static str| ContentType::new(kind).attribute("charset", "utf-8");
    match wants_body.then(|| body_of(message)).flatten() {
        Some(DisplayBody::Html(html)) => {
            let lower = html.to_ascii_lowercase();
            let references = content_references(&lower);
            let is_shown = |file: &File<'_>| {
                file.content_id.as_ref().is_some_and(|id| references.contains(id.to_ascii_lowercase().as_str()))
            };
            let (shown, others): (Vec<_>, Vec<_>) = files.partition(is_shown);
            let page = leaf(&utf8("text/html"), None, None, html.as_bytes());
            let body = if shown.is_empty() {
                page
            } else {
                let pictures = shown.iter().map(|file| written(file, "inline"));
                multipart("related", &std::iter::once(page).chain(pictures).collect::<Vec<_>>())
            };
            Entities { body: Some(body), files: others.into_iter().map(attached).collect() }
        }
        Some(DisplayBody::Text(text)) => Entities {
            body: Some(leaf(&utf8("text/plain"), None, None, text.as_bytes())),
            files: files.map(attached).collect(),
        },
        None => Entities { body: None, files: files.map(attached).collect() },
    }
}

/// The content ids an HTML body refers to.
///
/// Input: the HTML in lower case. It is read once, however many files there
/// are to look up. Returns what follows each `cid:`, up to the end of the
/// attribute or of the CSS `url()` it is in.
fn content_references(html: &str) -> HashSet<&str> {
    let ends = |c: char| c.is_whitespace() || matches!(c, '"' | '\'' | '<' | '>' | '(' | ')');
    html.split("cid:").skip(1).filter_map(|rest| rest.split(ends).next()).filter(|id| !id.is_empty()).collect()
}

/// Write a file as a MIME entity.
///
/// Inputs: the file and its disposition: `inline` for a picture the HTML
/// body shows, else `attachment`. Returns the entity.
fn written(file: &File<'_>, disposition: &'static str) -> Vec<u8> {
    let content_type = ContentType::new(file.mime.as_str());
    let disposition = ContentType::new(disposition).attribute("filename", file.name.as_str());
    let entity = |data: &[u8]| leaf(&content_type, Some(&disposition), file.content_id.as_deref(), data);
    match file.content {
        Content::Bytes(bytes) => entity(bytes),
        Content::Message(message) => entity(&message_bytes(message)),
    }
}

/// Convert what the stream says about a file.
///
/// Inputs: the file and the charset of its strings. The name is the long
/// one when there is one, without the characters every other attachment's
/// name loses too; a message without a name is called by its subject.
/// Returns the file, or `None` for one that holds nothing.
fn convert<'a>(file: &'a RawFile<'a>, code_page: Charset) -> Option<File<'a>> {
    let content = file.content.as_ref()?;
    let decode = |text: Option<RawText<'_>>| text.map(|text| text.decode(code_page));
    let named = [file.long_name, file.short_name, file.transport_name, file.title, file.display_name]
        .into_iter()
        .find_map(|name| decode(name).and_then(|name| honest_name(&name)));
    let (name, mime) = match content {
        Content::Bytes(_) => {
            let mime = decode(file.mime).and_then(|mime| usable_type(&mime));
            (named.unwrap_or_else(|| NAMELESS_FILE.to_string()), mime.unwrap_or_else(|| UNKNOWN_TYPE.to_string()))
        }
        Content::Message(message) => {
            let subject = || message.subject.and_then(|subject| honest_name(&subject.decode(charset_of(message))));
            let name = named.or_else(subject).unwrap_or_else(|| NAMELESS_FILE.to_string());
            let has_ending = name.to_ascii_lowercase().ends_with(".eml");
            (if has_ending { name } else { format!("{name}.eml") }, "message/rfc822".to_string())
        }
    };
    let content_id = decode(file.content_id).and_then(|id| usable_id(&id));
    Some(File { name: shortened(name), mime, content_id, content })
}

/// The charset of a message's strings that are not Unicode. Input: the
/// message.
fn charset_of(message: &RawMessage<'_>) -> Charset {
    first_known(&[message.oem_code_page, message.message_code_page])
}

/// A file name of at most [`MAX_NAME_CHARS`] characters.
///
/// Input: the name. A longer one is cut before its ending. Returns the name.
fn shortened(name: String) -> String {
    let len = name.chars().count();
    if len <= MAX_NAME_CHARS {
        return name;
    }
    let ending = name.rfind('.').map(|dot| &name[dot..]).filter(|ending| ending.chars().count() <= MAX_ENDING_CHARS);
    let ending = ending.unwrap_or_default();
    let stem: String = name.chars().take(MAX_NAME_CHARS - ending.chars().count()).collect();
    format!("{stem}{ending}")
}

/// A file's MIME type, if it can be used as it is.
///
/// Input: the type the stream names. Returns it in lower case, or `None`
/// for anything that is not `type/subtype`, and for a multipart or a kind of
/// message other than `message/rfc822`: those say how a part is built, and
/// here they would be read as more parts.
fn usable_type(mime: &str) -> Option<String> {
    let mime = mime.trim().to_ascii_lowercase();
    let is_token = |text: &str| {
        !text.is_empty() && text.bytes().all(|byte| byte.is_ascii_alphanumeric() || b"!#$&-^_.+".contains(&byte))
    };
    let (kind, subtype) = mime.split_once('/')?;
    let is_structure = kind == "multipart" || (kind == "message" && subtype != "rfc822");
    (is_token(kind) && is_token(subtype) && mime.len() <= MAX_TOKEN_CHARS && !is_structure).then_some(mime)
}

/// A content id, if it can stand in a header.
///
/// Input: the id the stream names. Returns it without angle brackets, or
/// `None` when nothing is left or it holds white space, brackets, control
/// characters or letters outside ASCII.
fn usable_id(id: &str) -> Option<String> {
    let id = id.trim().trim_start_matches('<').trim_end_matches('>');
    let is_usable = id.bytes().all(|byte| byte.is_ascii_graphic() && byte != b'<' && byte != b'>');
    (!id.is_empty() && is_usable && id.len() <= MAX_TOKEN_CHARS).then(|| id.to_string())
}

/// Write a message found inside a stream as a message file.
///
/// Input: the message. The header holds what the stream says about it: the
/// subject, the date, the sender and the recipients. Returns the file.
fn message_bytes(message: &RawMessage<'_>) -> Vec<u8> {
    let code_page = charset_of(message);
    let mut out = Vec::new();
    if let Some(subject) = message.subject.and_then(|subject| honest_name(&subject.decode(code_page))) {
        write_field(&mut out, "Subject", &Text::new(subject));
    }
    if let Some(date) = message.sent_at.and_then(unix_seconds) {
        write_field(&mut out, "Date", &Date::new(date));
    }
    let sender = [&message.represented, &message.sender].into_iter().find_map(|person| address_of(person, code_page));
    if let Some(sender) = sender {
        write_field(&mut out, "From", &sender);
    }
    for (name, kind) in [("To", 1), ("Cc", 2)] {
        let people: Vec<Address<'_>> = message
            .recipients
            .iter()
            .filter(|recipient| recipient.kind == Some(kind))
            .filter_map(|recipient| address_of(&recipient.person, code_page))
            .collect();
        if !people.is_empty() {
            write_field(&mut out, name, &Address::new_list(people));
        }
    }
    out.extend_from_slice(b"MIME-Version: 1.0\r\n");
    let Entities { body, files } = entities_of(message, true);
    let body = body.unwrap_or_else(|| leaf(&ContentType::new("text/plain"), None, None, b""));
    if files.is_empty() {
        out.extend(body);
    } else {
        out.extend(multipart("mixed", &std::iter::once(body).chain(files).collect::<Vec<_>>()));
    }
    out
}

/// A person for an address field.
///
/// Inputs: the person and the charset of the strings. An address of another
/// kind than an internet one (Exchange has its own) is left out. Returns
/// `None` when neither a name nor an address is left.
fn address_of(person: &RawPerson<'_>, code_page: Charset) -> Option<Address<'static>> {
    let decode = |text: Option<RawText<'_>>| text.and_then(|text| honest_name(&text.decode(code_page)));
    let email = [person.smtp, person.address].into_iter().find_map(|address| {
        decode(address).filter(|address| address.contains('@') && !address.contains([' ', '<', '>', ',', '/']))
    });
    let name = decode(person.name);
    if name.is_none() && email.is_none() {
        return None;
    }
    Some(Address::new_address(name, email.unwrap_or_default()))
}

/// Convert a Windows time to Unix seconds.
///
/// Input: 100-nanosecond steps since the year 1601. Returns `None` for a
/// time before 1970 or after the year 9999.
fn unix_seconds(time: u64) -> Option<i64> {
    let seconds = i64::try_from(time / 10_000_000).ok()? - SECONDS_TO_1970;
    (0..END_OF_YEAR_9999).contains(&seconds).then_some(seconds)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn types_and_ids_that_could_break_a_header_are_dropped() {
        assert_eq!(usable_type(" Image/PNG "), Some("image/png".into()));
        assert_eq!(usable_type("application/vnd.ms-excel"), Some("application/vnd.ms-excel".into()));
        assert_eq!(usable_type("message/rfc822"), Some("message/rfc822".into()));
        for mime in ["", "image", "image/", "/png", "a/b/c", "a/b; x=\"y\"", "a/b\r\nX: y", "multipart/mixed"] {
            assert_eq!(usable_type(mime), None, "{mime:?}");
        }
        assert_eq!(usable_type("message/partial"), None);
        assert_eq!(usable_id("<image001.png@01DB>"), Some("image001.png@01DB".into()));
        for id in ["", "<>", "a b", "a>\r\nX: y", "é", "a<b"] {
            assert_eq!(usable_id(id), None, "{id:?}");
        }
    }

    #[test]
    fn references_to_pictures_are_found_whole() {
        let html = "<img src=\"cid:a10@x\"><td style=\"background:url(cid:b)\"><img src=cid:c alt=''>cid: acid:<p>";
        assert_eq!(content_references(html), HashSet::from(["a10@x", "b", "c"]));
    }

    #[test]
    fn a_long_name_keeps_its_ending() {
        let name = shortened(format!("{}.docx", "я".repeat(400)));
        assert_eq!(name.chars().count(), MAX_NAME_CHARS);
        assert!(name.ends_with("я.docx"));
        assert_eq!(shortened(format!("a.{}", "b".repeat(400))).chars().count(), MAX_NAME_CHARS);
        assert_eq!(shortened("a.txt".into()), "a.txt");
    }

    #[test]
    fn times_a_header_cannot_hold_are_dropped() {
        assert_eq!(unix_seconds(116_444_736_000_000_000), Some(0));
        assert_eq!(unix_seconds(134_340_000_000_000_000), Some(1_789_526_400));
        assert_eq!(unix_seconds(0), None);
        assert_eq!(unix_seconds(u64::MAX), None);
    }
}
