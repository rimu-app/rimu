//! Text of an Excel 5-2003 workbook (MS-XLS): sheet names and cell strings.
//! Numbers and dates are not read, as for `.xlsx`.

use crate::cfb::u16_at;
use crate::legacy::Sink;
use crate::text::decode_bytes;

/// Start of the workbook or of a sheet; names the file format version.
const BOF: u16 = 0x0809;
/// Present in an encrypted workbook.
const FILE_PASS: u16 = 0x002F;
/// A sheet's name and place.
const BOUND_SHEET: u16 = 0x0085;
/// The table of the strings cells share.
const SHARED_STRINGS: u16 = 0x00FC;
/// The rest of a record too long for one.
const CONTINUE: u16 = 0x003C;
/// A cell holding its own string.
const LABEL: u16 = 0x0204;
/// A cell holding its own formatted string.
const RICH_STRING: u16 = 0x00D6;
/// The string result of a formula.
const STRING: u16 = 0x0207;
/// The version number of Excel 97 and later.
const BIFF8: u16 = 0x0600;

/// Append the text of a workbook stream.
///
/// Behavior: record types not listed above are skipped, as the format has
/// hundreds of them. A cut-off stream gives the text before the cut.
/// Inputs: the stream and the output. Returns `None` for an encrypted
/// workbook.
pub(crate) fn read(stream: &[u8], sink: &mut Sink) -> Option<()> {
    let mut unicode = true;
    let mut at = 0;
    while !sink.is_full() {
        let Some((kind, body, next)) = record(stream, at) else { break };
        at = next;
        match kind {
            BOF => unicode = u16_at(body, 0).is_none_or(|version| version == BIFF8),
            FILE_PASS => return None,
            BOUND_SHEET => short_string(body.get(6..).unwrap_or_default(), unicode, 1, sink),
            LABEL | RICH_STRING => short_string(body.get(6..).unwrap_or_default(), unicode, 2, sink),
            STRING => short_string(body, unicode, 2, sink),
            SHARED_STRINGS => {
                let mut parts = vec![body];
                while let Some((CONTINUE, more, next)) = record(stream, at) {
                    parts.push(more);
                    at = next;
                }
                shared_strings(Parts { parts, part: 0, at: 0 }, sink);
            }
            // The record types are an open set; the others hold no text read here.
            _ => {}
        }
    }
    Some(())
}

/// The record at an offset.
///
/// Inputs: the stream and the offset. Returns its type, its body and the
/// offset of the next record, or `None` at the end or at a cut-off record.
fn record(stream: &[u8], at: usize) -> Option<(u16, &[u8], usize)> {
    let kind = u16_at(stream, at)?;
    let end = at + 4 + usize::from(u16_at(stream, at + 2)?);
    Some((kind, stream.get(at + 4..end)?, end))
}

/// Append a string held within one record.
///
/// Inputs: the bytes from the string's length on, whether it is a BIFF8
/// string (a flag byte, then 8 or 16 bits per character) or an older one in
/// a code page, how many bytes the length takes (1 or 2) and the output. A
/// cut-off string is left out.
fn short_string(body: &[u8], unicode: bool, length_bytes: usize, sink: &mut Sink) {
    let length = if length_bytes == 1 { body.first().map(|&n| u16::from(n)) } else { u16_at(body, 0) };
    let Some(length) = length.map(usize::from) else { return };
    let text = if unicode {
        let mut parts = Parts { parts: vec![body.get(length_bytes..).unwrap_or_default()], part: 0, at: 0 };
        parts.byte().and_then(|flags| parts.chars(length, flags & 1 != 0))
    } else {
        body.get(length_bytes..length_bytes + length).map(decode_bytes)
    };
    if let Some(text) = text {
        sink.line(&text);
    }
}

/// Append every string of the shared string table.
///
/// Inputs: the table's record and its continuations, and the output. Stops at
/// the declared count, at the end of the bytes or when the output is full.
fn shared_strings(mut parts: Parts<'_>, sink: &mut Sink) {
    let Some(count) = parts.u32_after_total() else { return };
    for _ in 0..count {
        if sink.is_full() {
            break;
        }
        let Some(text) = shared_string(&mut parts) else { break };
        sink.line(&text);
    }
}

/// Read one string of the shared string table, skipping its formatting.
///
/// Input: the reader. Returns the string, or `None` at the end.
fn shared_string(parts: &mut Parts<'_>) -> Option<String> {
    let length = usize::from(parts.u16()?);
    let flags = parts.byte()?;
    let runs = if flags & 0x08 != 0 { usize::from(parts.u16()?) } else { 0 };
    let extension = if flags & 0x04 != 0 { usize::try_from(parts.u32()?).ok()? } else { 0 };
    let text = parts.chars(length, flags & 1 != 0)?;
    parts.skip(runs.saturating_mul(4).saturating_add(extension))?;
    Some(text)
}

/// Reads a value that runs over a record and its continuations.
struct Parts<'a> {
    /// The bodies, in order.
    parts: Vec<&'a [u8]>,
    /// The body being read.
    part: usize,
    /// The position in it.
    at: usize,
}

impl Parts<'_> {
    /// The next byte.
    ///
    /// Returns `None` at the end of the last body.
    fn byte(&mut self) -> Option<u8> {
        loop {
            let body = self.parts.get(self.part)?;
            if let Some(&byte) = body.get(self.at) {
                self.at += 1;
                return Some(byte);
            }
            self.part += 1;
            self.at = 0;
        }
    }

    /// The next little-endian `u16`, or `None` at the end.
    fn u16(&mut self) -> Option<u16> {
        Some(u16::from_le_bytes([self.byte()?, self.byte()?]))
    }

    /// The next little-endian `u32`, or `None` at the end.
    fn u32(&mut self) -> Option<u32> {
        Some(u32::from_le_bytes([self.byte()?, self.byte()?, self.byte()?, self.byte()?]))
    }

    /// The table's count of distinct strings, which follows its count of
    /// uses. Returns `None` at the end.
    fn u32_after_total(&mut self) -> Option<u32> {
        self.u32()?;
        self.u32()
    }

    /// Pass over bytes.
    ///
    /// Input: how many. Returns `None` if fewer are left.
    fn skip(&mut self, mut count: usize) -> Option<()> {
        while count > 0 {
            let left = self.parts.get(self.part)?.len() - self.at;
            let step = left.min(count);
            self.at += step;
            count -= step;
            if count > 0 {
                self.part += 1;
                self.at = 0;
            }
        }
        Some(())
    }

    /// The characters of a BIFF8 string. Where they run into a continuation,
    /// that starts with a new flag byte for the width of the rest.
    ///
    /// Inputs: the number of characters and whether they start out as 16 bit.
    /// Returns the string, or `None` if it is cut off.
    fn chars(&mut self, count: usize, mut wide: bool) -> Option<String> {
        let mut units = Vec::new();
        for _ in 0..count {
            if self.at >= self.parts.get(self.part)?.len() {
                self.part += 1;
                self.at = 0;
                wide = self.byte()? & 1 != 0;
            }
            units.push(if wide { self.u16()? } else { u16::from(self.byte()?) });
        }
        Some(String::from_utf16_lossy(&units))
    }
}
