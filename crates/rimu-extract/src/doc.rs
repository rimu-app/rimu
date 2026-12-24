//! Text of a Word 97-2003 document (MS-DOC), read through its piece table.

use crate::cfb::{u16_at, u32_at, units, CompoundFile};
use crate::legacy::Sink;
use encoding_rs::WINDOWS_1252;

/// The first file format version with the piece table where it is read here.
const WORD_97: u16 = 0x00C1;
/// Set in the header of an encrypted or obfuscated document.
const ENCRYPTED: u16 = 0x0100;
/// Set when the table stream is `1Table` and not `0Table`.
const SECOND_TABLE: u16 = 0x0200;
/// Set in a piece's position when it holds one byte per character.
const COMPRESSED: u32 = 0x4000_0000;
/// The most fields nested in one another that are followed.
const MAX_FIELDS: usize = 64;

/// Which parts of the fields around the current character are instructions.
#[derive(Default)]
struct Fields {
    /// One entry per open field: `true` while its instruction is read.
    open: Vec<bool>,
}

impl Fields {
    /// Pass one character of the document on, leaving out field instructions
    /// (such as `HYPERLINK "…"`) and keeping their results.
    ///
    /// Inputs: the character and the output.
    fn push(&mut self, c: char, sink: &mut Sink) {
        match c {
            '\u{13}' if self.open.len() < MAX_FIELDS => self.open.push(true),
            '\u{14}' => {
                if let Some(last) = self.open.last_mut() {
                    *last = false;
                }
            }
            '\u{15}' => {
                self.open.pop();
            }
            // The end of a table cell or row.
            '\u{07}' if !self.open.contains(&true) => sink.push('\t'),
            other if !self.open.contains(&true) => sink.push(other),
            _ => {
                sink.take();
            }
        }
    }
}

/// Append the text of a Word document: the body, then footnotes, headers,
/// comments and text boxes, in the order the file numbers them.
///
/// Inputs: the compound file, its `WordDocument` stream and the output.
/// Returns `None` for a document that is encrypted, older than Word 97 or
/// broken before its text is found.
pub(crate) fn read(file: &CompoundFile<'_>, document: &[u8], sink: &mut Sink) -> Option<()> {
    let flags = u16_at(document, 0x0A)?;
    if u16_at(document, 0)? != 0xA5EC || u16_at(document, 2)? < WORD_97 || flags & ENCRYPTED != 0 {
        return None;
    }
    let table = file.stream(if flags & SECOND_TABLE != 0 { "1Table" } else { "0Table" })?;
    let start = usize::try_from(u32_at(document, 0x1A2)?).ok()?;
    let length = usize::try_from(u32_at(document, 0x1A6)?).ok()?;
    let plc = piece_table(table.get(start..start.checked_add(length)?)?)?;
    // n + 1 character positions of 4 bytes, then n descriptors of 8 bytes.
    let count = plc.len().checked_sub(4)? / 12;
    let mut fields = Fields::default();
    for index in 0..count {
        if sink.is_full() {
            break;
        }
        let chars = u32_at(plc, (index + 1) * 4)?.saturating_sub(u32_at(plc, index * 4)?);
        let position = u32_at(plc, (count + 1) * 4 + index * 8 + 2)?;
        piece(document, position, usize::try_from(chars).ok()?, &mut fields, sink);
    }
    Some(())
}

/// Find the piece table behind the formatting runs that precede it.
///
/// Input: the `Clx` structure. Returns the table, or `None` if it is not there.
fn piece_table(clx: &[u8]) -> Option<&[u8]> {
    let mut at = 0;
    while *clx.get(at)? == 0x01 {
        at += 3 + usize::from(u16_at(clx, at + 1)?);
    }
    if *clx.get(at)? != 0x02 {
        return None;
    }
    let length = usize::try_from(u32_at(clx, at + 1)?).ok()?;
    clx.get(at + 5..(at + 5).checked_add(length)?)
}

/// Append one piece of the text.
///
/// Inputs: the `WordDocument` stream, the piece's stored position (with the
/// flag for one byte per character), its length in characters, the field
/// state and the output. A piece outside the stream is read as far as it goes.
fn piece(document: &[u8], position: u32, chars: usize, fields: &mut Fields, sink: &mut Sink) {
    let compressed = position & COMPRESSED != 0;
    let offset = position & (COMPRESSED - 1);
    let (offset, width) = if compressed { (offset / 2, 1) } else { (offset, 2) };
    let Some(rest) = usize::try_from(offset).ok().and_then(|at| document.get(at..)) else { return };
    let bytes = &rest[..rest.len().min(chars.saturating_mul(width))];
    if compressed {
        for byte in bytes {
            if sink.is_full() {
                break;
            }
            let (decoded, _) = WINDOWS_1252.decode_without_bom_handling(std::slice::from_ref(byte));
            decoded.chars().for_each(|c| fields.push(c, sink));
        }
    } else {
        for c in char::decode_utf16(units(bytes)) {
            if sink.is_full() {
                break;
            }
            fields.push(c.unwrap_or(char::REPLACEMENT_CHARACTER), sink);
        }
    }
}
