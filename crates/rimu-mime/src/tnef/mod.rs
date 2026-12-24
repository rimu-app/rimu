//! Reading `winmail.dat`: the format (TNEF, [MS-OXTNEF]) in which Outlook
//! and Exchange can wrap the attachments and the formatted body of a message.
//!
//! The stream is untrusted: sizes, counts and nesting are limited, a length
//! is compared with what is there before it is used, and damage ends the
//! reading at that place instead of failing. What was found is written as
//! ordinary MIME parts, so everything that reads mail finds it there (see
//! `unwrapped.rs`).

mod body;
mod compressed_rtf;
mod entity;
mod props;
mod reader;
mod rtf_html;
mod stream;
mod text;

/// The largest stream that is read, in decoded bytes. A larger one stays
/// one file.
pub(crate) const MAX_TNEF_BYTES: usize = 64 * 1024 * 1024;

/// What a TNEF stream holds, written as MIME entities.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Unpacked {
    /// The body with the pictures it shows; `None` when it was not asked
    /// for or there is none.
    pub body: Option<Vec<u8>>,
    /// Each file, marked as an attachment, in the order of the stream.
    pub files: Vec<Vec<u8>>,
    /// Whether that is all the stream holds for the reader. False when it
    /// or the wanted body is damaged, when it holds more than is read, and
    /// when an attachment is there without its bytes.
    pub complete: bool,
}

/// Take a TNEF stream apart.
///
/// Inputs: the stream and whether the message lacks a body of its own, so
/// that the one in the stream is wanted. A message attached inside becomes
/// an `.eml` file. Returns what it holds, or `None` for bytes that are not
/// such a stream, that are too many, or that hold no file and no wanted
/// body.
pub(crate) fn unpack(bytes: &[u8], wants_body: bool) -> Option<Unpacked> {
    if bytes.len() > MAX_TNEF_BYTES {
        return None;
    }
    let message = stream::read_stream(bytes)?;
    let entity::Entities { body, files } = entity::entities_of(&message, wants_body);
    if body.is_none() && files.is_empty() {
        return None;
    }
    let is_body_lost = wants_body && body.is_none() && body::is_damaged(&message);
    let complete = message.complete && !is_body_lost;
    Some(Unpacked { body, files, complete })
}
