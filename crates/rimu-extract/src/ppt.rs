//! Text of a PowerPoint 97-2003 presentation (MS-PPT): slides and notes.

use crate::cfb::{u16_at, u32_at, units, CompoundFile};
use crate::legacy::Sink;

/// A run of 16-bit text.
const TEXT_CHARS: u16 = 0x0FA0;
/// A run of text holding the low byte of each character.
const TEXT_BYTES: u16 = 0x0FA8;
/// A master slide, whose text is the template's "Click to edit" prompts.
const MAIN_MASTER: u16 = 0x03F8;
/// The token of the `Current User` stream of an encrypted presentation.
const ENCRYPTED_TOKEN: u32 = 0xF3D1_C4DF;

/// Append the text of a presentation.
///
/// Behavior: the records are walked in one flat pass (a container's header is
/// stepped over, so there is no recursion). Text left in the file by earlier
/// saves is read too. A cut-off stream gives the text before the cut.
/// Inputs: the compound file, its `PowerPoint Document` stream and the
/// output. Returns `None` for an encrypted presentation.
pub(crate) fn read(file: &CompoundFile<'_>, stream: &[u8], sink: &mut Sink) -> Option<()> {
    let token = file.stream("Current User").and_then(|user| u32_at(&user, 12));
    if token == Some(ENCRYPTED_TOKEN) {
        return None;
    }
    let mut at = 0;
    while !sink.is_full() {
        let (Some(version), Some(kind), Some(length)) =
            (u16_at(stream, at), u16_at(stream, at + 2), u32_at(stream, at + 4))
        else {
            break;
        };
        let body_start = at + 8;
        let end = body_start.saturating_add(usize::try_from(length).ok()?);
        if version & 0x000F == 0x000F && kind != MAIN_MASTER {
            at = body_start;
            continue;
        }
        let body = stream.get(body_start..end.min(stream.len())).unwrap_or_default();
        match kind {
            TEXT_CHARS => {
                char::decode_utf16(units(body)).for_each(|c| sink.push(c.unwrap_or(char::REPLACEMENT_CHARACTER)));
                sink.push('\n');
            }
            TEXT_BYTES => {
                body.iter().for_each(|&byte| sink.push(char::from(byte)));
                sink.push('\n');
            }
            // The record types are an open set; the others hold no slide text.
            _ => {}
        }
        at = end;
    }
    Some(())
}
