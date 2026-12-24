//! The text in one `.iwa` file of an iWork document.
//!
//! The file is a row of Snappy blocks; unpacked, it is a row of objects,
//! each a protocol buffer behind a short header naming its type. Only text
//! storages (body, text boxes, notes, footnotes) and the string lists of
//! tables are read.

use crate::legacy::Sink;
use crate::snappy::{decompress, varint};

/// Object types of a text storage (`TSWP.StorageArchive`).
const STORAGE: [u64; 2] = [2001, 2005];
/// Object types of a table's list of values (`TST.TableDataList` and its parts).
const DATA_LIST: [u64; 2] = [6005, 6011];
/// The field of a storage and of a list entry that holds text.
const TEXT_FIELD: u64 = 3;
/// The most bytes one Snappy block may unpack to; iWork writes 64 KiB ones.
const MAX_BLOCK: usize = 16 * 1024 * 1024;

/// Unpack the blocks of a file.
///
/// Inputs: the file and the bytes still allowed for the document, which the
/// output is taken from. Returns what was unpacked before the end or the
/// first broken block.
fn unpack(data: &[u8], allowance: &mut usize) -> Vec<u8> {
    let mut out = Vec::new();
    let mut at = 0;
    // A block is a zero byte, its length in three bytes and the Snappy data.
    while let Some(&[0, low, middle, high]) = data.get(at..at + 4) {
        let end = at + 4 + usize::from(low) + (usize::from(middle) << 8) + (usize::from(high) << 16);
        let Some(block) = data.get(at + 4..end) else { break };
        let Some(bytes) = decompress(block, (*allowance).min(MAX_BLOCK)) else { break };
        *allowance -= bytes.len();
        out.extend(bytes);
        at = end;
    }
    out
}

/// A field of a protocol buffer message.
enum Value<'a> {
    /// A number.
    Number(u64),
    /// A string, a message or packed numbers.
    Bytes(&'a [u8]),
}

/// The next field of a message.
///
/// Inputs: the message and the position, which is moved past the field.
/// Returns the field number and value, or `None` at the end or at anything
/// broken. Fixed-width fields are passed over.
fn field<'a>(message: &'a [u8], at: &mut usize) -> Option<(u64, Value<'a>)> {
    loop {
        let key = varint(message, at)?;
        let value = match key & 7 {
            0 => Value::Number(varint(message, at)?),
            2 => {
                let length = usize::try_from(varint(message, at)?).ok()?;
                let bytes = message.get(*at..at.checked_add(length)?)?;
                *at += length;
                Value::Bytes(bytes)
            }
            width @ (1 | 5) => {
                *at = at.checked_add(if width == 1 { 8 } else { 4 })?;
                continue;
            }
            // Groups and unused wire types do not occur here: stop.
            _ => return None,
        };
        return Some((key >> 3, value));
    }
}

/// The type and length of each message of an object.
///
/// Input: the object's header (`ArchiveInfo`). Returns them in order.
fn message_infos(header: &[u8]) -> Vec<(u64, u64)> {
    let mut infos = Vec::new();
    let mut at = 0;
    while let Some((number, value)) = field(header, &mut at) {
        if let (2, Value::Bytes(info)) = (number, value) {
            let (mut kind, mut length) = (0, 0);
            let mut inner = 0;
            while let Some((number, value)) = field(info, &mut inner) {
                match (number, value) {
                    (1, Value::Number(n)) => kind = n,
                    (3, Value::Number(n)) => length = n,
                    // Protocol buffers may carry any other field.
                    _ => {}
                }
            }
            infos.push((kind, length));
        }
    }
    infos
}

/// Append each string in the text field of a message.
///
/// Inputs: the message and the output.
fn strings(message: &[u8], sink: &mut Sink) {
    let mut at = 0;
    while let Some((number, value)) = field(message, &mut at) {
        if let (TEXT_FIELD, Value::Bytes(text)) = (number, value) {
            if let Ok(text) = std::str::from_utf8(text) {
                sink.line(text);
            }
        }
    }
}

/// Append the strings of the entries of a table's value list.
///
/// Inputs: the list message and the output.
fn list_strings(list: &[u8], sink: &mut Sink) {
    let mut at = 0;
    while let Some((number, value)) = field(list, &mut at) {
        if let (TEXT_FIELD, Value::Bytes(entry)) = (number, value) {
            strings(entry, sink);
        }
    }
}

/// Append the text of one `.iwa` file.
///
/// Inputs: the file, the unpacked bytes still allowed for the document and
/// the output. A broken file gives what was read before the break.
pub(crate) fn read(data: &[u8], allowance: &mut usize, sink: &mut Sink) {
    let objects = unpack(data, allowance);
    let mut at = 0;
    while !sink.is_full() {
        let Some(header) = take(&objects, &mut at, None) else { return };
        for (kind, length) in message_infos(header) {
            let Some(message) = take(&objects, &mut at, Some(length)) else { return };
            if STORAGE.contains(&kind) {
                strings(message, sink);
            } else if DATA_LIST.contains(&kind) {
                list_strings(message, sink);
            }
        }
    }
}

/// Cut the next run of bytes off the objects.
///
/// Inputs: the bytes, the position (moved past the run) and the run's length,
/// or `None` to read the length in front of it. Returns `None` at the end or
/// past it.
fn take<'a>(data: &'a [u8], at: &mut usize, length: Option<u64>) -> Option<&'a [u8]> {
    let length = match length {
        Some(length) => length,
        None => varint(data, at)?,
    };
    let end = at.checked_add(usize::try_from(length).ok()?)?;
    let bytes = data.get(*at..end)?;
    *at = end;
    Some(bytes)
}
