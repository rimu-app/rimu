//! Reading a message with the files of its `winmail.dat` in place of it.
//!
//! Every function of this crate that reads a message's parts goes through
//! [`with_message`]. The parts, their order and with it the position each
//! attachment is asked for by are therefore the same everywhere, and nobody
//! needs to know that a file came out of a TNEF stream. The raw message is
//! never changed: a signature is checked over the bytes that were sent
//! (`signed.rs` and `encrypted.rs` read those), and the message is stored,
//! exported and shown as its source the way it came.

use mail_builder::headers::content_type::ContentType;
use mail_parser::{Message, MessageParser, MessagePart, PartKind};

use crate::charset::part_text;
use crate::entity_writer::{leaf, multipart};
use crate::signed::with_body_entity;
use crate::tnef::{unpack, Unpacked, MAX_TNEF_BYTES};

/// The name Outlook and Exchange give the file.
const TNEF_NAME: &str = "winmail.dat";
/// The most such files taken apart in one message; mail has one.
const MAX_TNEF_PARTS: usize = 8;

/// Parse a message and read something from it.
///
/// Inputs: the raw message and what to read. When the message has a
/// `winmail.dat` that can be read, the files in it are parts of the message
/// in its place, and so is the body in it when the message has none of its
/// own. A `winmail.dat` that cannot be read or adds nothing stays as it is;
/// one that is read only in part stays behind the files found in it.
/// Returns what was read, or `None` for input that is not a message.
pub(crate) fn with_message<T>(raw: &[u8], read: impl FnOnce(&Message<'_>) -> Option<T>) -> Option<T> {
    let msg = MessageParser::new().parse(raw)?;
    match unwrapped(raw, &msg) {
        Some(rewritten) => read(&MessageParser::new().parse(&rewritten)?),
        None => read(&msg),
    }
}

/// Where the body of a TNEF stream goes.
enum BodyPlace<'m> {
    /// Nowhere: the message has its own.
    Taken,
    /// Next to the files.
    WithFiles,
    /// In place of this blank text part.
    InPlaceOf(MessagePart<'m>),
}

/// Where the body of a TNEF stream goes in a message.
///
/// Input: the message. Some senders put an empty text part in front of the
/// `winmail.dat`; it counts as no body.
fn body_place<'m>(msg: &'m Message<'_>) -> BodyPlace<'m> {
    let mut bodies = msg.text_body().chain(msg.html_body()).filter(MessagePart::is_text);
    let Some(first) = bodies.next() else { return BodyPlace::WithFiles };
    let is_only_one = bodies.all(|part| part.id() == first.id());
    let is_blank = match first.kind() {
        PartKind::Text => part_text(&first).is_some_and(|text| text.trim().is_empty()),
        PartKind::Html | PartKind::Binary | PartKind::InlineBinary | PartKind::Message(_) | PartKind::Multipart => {
            false
        }
    };
    if is_only_one && is_blank {
        BodyPlace::InPlaceOf(first)
    } else {
        BodyPlace::Taken
    }
}

/// Whether an attachment is declared as a TNEF stream.
///
/// Input: the part. Returns true for the types `application/ms-tnef` and
/// `application/vnd.ms-tnef` and for the name `winmail.dat` with any type
/// (gateways often send `application/octet-stream`), ignoring case.
fn is_tnef(part: &MessagePart<'_>) -> bool {
    part.is_content_type("application", "ms-tnef")
        || part.is_content_type("application", "vnd.ms-tnef")
        || part.attachment_name().is_some_and(|name| name.trim().eq_ignore_ascii_case(TNEF_NAME))
}

/// Write a message again with the files of its `winmail.dat`.
///
/// Inputs: the raw message and its parsed form. Only the message's own parts
/// are looked at, not those of a message attached to it, which is saved and
/// forwarded as it came. Returns the new message, or `None` when nothing
/// changes.
fn unwrapped(raw: &[u8], msg: &Message<'_>) -> Option<Vec<u8>> {
    let mut wrapped = msg
        .root()
        .parts()
        .filter(|part| part.is_attachment() && !part.is_message() && is_tnef(part))
        .filter(|part| part.decoded_len() <= MAX_TNEF_BYTES)
        .take(MAX_TNEF_PARTS)
        .peekable();
    wrapped.peek()?;
    let mut place = body_place(msg);
    // The parts to replace, each with the entity that takes its place.
    let mut replaced: Vec<(MessagePart<'_>, Vec<u8>)> = Vec::new();
    for part in wrapped {
        let stream = part.decoded();
        let wants_body = !matches!(place, BodyPlace::Taken);
        let Some(Unpacked { body, mut files, complete }) = unpack(&stream, wants_body) else { continue };
        if let Some(body) = body {
            match std::mem::replace(&mut place, BodyPlace::Taken) {
                BodyPlace::InPlaceOf(blank) => replaced.push((blank, body)),
                BodyPlace::WithFiles | BodyPlace::Taken => files.insert(0, body),
            }
        }
        if !complete {
            files.push(kept(&part, &stream));
        }
        replaced.push((part, multipart("mixed", &files)));
    }
    if replaced.is_empty() {
        return None;
    }
    if let [(part, entity)] = replaced.as_slice() {
        if part.parent().is_none() {
            return Some(with_body_entity(raw, entity));
        }
    }
    replaced.sort_by_key(|(part, _)| part.offset_header());
    let mut out = Vec::with_capacity(raw.len() + raw.len() / 8);
    let mut copied = 0;
    for (part, entity) in &replaced {
        out.extend_from_slice(raw.get(copied..part.offset_header() as usize)?);
        out.extend_from_slice(entity);
        copied = part.offset_end() as usize;
    }
    out.extend_from_slice(raw.get(copied..)?);
    Some(out)
}

/// A `winmail.dat` that stays, as an entity of its own.
///
/// Inputs: the part and its decoded bytes. Returns an attachment with the
/// same name and bytes.
fn kept(part: &MessagePart<'_>, stream: &[u8]) -> Vec<u8> {
    let name = part.attachment_name().unwrap_or(TNEF_NAME);
    let disposition = ContentType::new("attachment").attribute("filename", name);
    leaf(&ContentType::new("application/ms-tnef"), Some(&disposition), None, stream)
}
