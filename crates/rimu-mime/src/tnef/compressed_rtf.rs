//! Taking apart the compressed RTF body of Outlook mail ([MS-OXRTFCP]).

use super::reader::Reader;

/// The most bytes of RTF unpacked from one body. A compressed one can be
/// about eight times smaller than what it unpacks to.
const MAX_RTF_BYTES: usize = 8 * 1024 * 1024;
/// The mark of a compressed body, "LZFu".
const COMPRESSED: u32 = 0x7546_5A4C;
/// The mark of a body that is stored as it is, "MELA".
const UNCOMPRESSED: u32 = 0x414C_454D;
/// The size of the window references point into.
const WINDOW: usize = 4096;
/// What the window starts with: text most RTF files hold.
const PRESET: &[u8] = b"{\\rtf1\\ansi\\mac\\deff0\\deftab720{\\fonttbl;}{\\f0\\fnil \\froman \\fswiss \
\\fmodern \\fscript \\fdecor MS Sans SerifSymbolArialTimes New RomanCourier{\\colortbl\\red0\\green0\\blue0\r\n\
\\par \\pard\\plain\\f0\\fs20\\b\\i\\u\\tab\\tx";

/// Unpack a compressed RTF body.
///
/// Input: the property's bytes. The checksum is not compared, and a body cut
/// off at its end gives what came before. Returns the RTF, or `None` when
/// the bytes are no such body or the RTF would be larger than
/// [`MAX_RTF_BYTES`].
pub(super) fn unpack(bytes: &[u8]) -> Option<Vec<u8>> {
    let mut reader = Reader::new(bytes);
    let _packed_size = reader.u32()?;
    let size = reader.len()?;
    let kind = reader.u32()?;
    let _checksum = reader.u32()?;
    if size > MAX_RTF_BYTES {
        return None;
    }
    match kind {
        UNCOMPRESSED => {
            let rest = reader.rest();
            Some(rest[..size.min(rest.len())].to_vec())
        }
        COMPRESSED => inflate(reader),
        // The mark comes from the input: any other one is no RTF body.
        _ => None,
    }
}

/// The text unpacked so far and the window over its end.
struct Unpacked {
    /// The last [`WINDOW`] bytes written, as a ring.
    window: [u8; WINDOW],
    /// Where the next byte goes in the window.
    at: usize,
    /// All the text.
    text: Vec<u8>,
}

impl Unpacked {
    /// No text yet, and the window as every body starts with it.
    fn new() -> Self {
        let mut window = [b' '; WINDOW];
        window[..PRESET.len()].copy_from_slice(PRESET);
        Self { window, at: PRESET.len(), text: Vec::new() }
    }

    /// Write one byte.
    fn put(&mut self, byte: u8) {
        self.window[self.at] = byte;
        self.at = (self.at + 1) % WINDOW;
        self.text.push(byte);
    }

    /// Write a run of the window again, which may reach into itself.
    ///
    /// Inputs: where the run starts in the window and its length.
    fn repeat(&mut self, from: usize, len: usize) {
        for step in 0..len {
            self.put(self.window[(from + step) % WINDOW]);
        }
    }
}

/// Undo the compression: runs of eight items, each a byte or a reference to
/// earlier text, announced by the bits of a control byte.
///
/// Input: the reader at the first control byte. Returns the text up to the
/// closing reference (one to the place being written) or the end of the
/// input, or `None` past [`MAX_RTF_BYTES`].
fn inflate(mut reader: Reader<'_>) -> Option<Vec<u8>> {
    let mut out = Unpacked::new();
    while let Some(control) = reader.u8() {
        for bit in 0..8 {
            if control & (1 << bit) == 0 {
                let Some(byte) = reader.u8() else { return Some(out.text) };
                out.put(byte);
            } else {
                let (Some(high), Some(low)) = (reader.u8(), reader.u8()) else { return Some(out.text) };
                let reference = usize::from(u16::from_be_bytes([high, low]));
                let from = reference >> 4;
                if from == out.at {
                    return Some(out.text);
                }
                out.repeat(from, (reference & 0xF) + 2);
            }
            if out.text.len() > MAX_RTF_BYTES {
                return None;
            }
        }
    }
    Some(out.text)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The first example of [MS-OXRTFCP] (section 3.1).
    const EXAMPLE: &[u8] = b"\x2d\0\0\0\x2b\0\0\0LZFu\xf1\xc5\xc7\xa7\x03\0\x0a\0\
rcpg125B2\x0a\xf3 hel\x09\0 bw\x05\xb0ld}\x0a\x80\x0f\xa0";

    #[test]
    fn the_example_of_the_specification_unpacks() {
        assert_eq!(PRESET.len(), 207);
        assert_eq!(unpack(EXAMPLE).unwrap(), b"{\\rtf1\\ansi\\ansicpg1252\\pard hello world}\r\n");
    }

    #[test]
    fn a_reference_may_reach_into_the_text_it_writes() {
        // The second example: "{\rtf1 WXYZWXYZWXYZWXYZWXYZ}".
        let bytes = b"\x1a\0\0\0\x1c\0\0\0LZFu\xe2\xd4KQA\0\x04 WXYZ\rn}\x01\x0e\xb0";
        assert_eq!(unpack(bytes).unwrap(), b"{\\rtf1 WXYZWXYZWXYZWXYZWXYZ}");
    }

    #[test]
    fn a_stored_body_is_copied() {
        assert_eq!(unpack(b"\x10\0\0\0\x04\0\0\0MELA\0\0\0\0{\\r}junk").unwrap(), b"{\\r}");
        assert_eq!(unpack(b"\x10\0\0\0\x40\0\0\0MELA\0\0\0\0{\\r}").unwrap(), b"{\\r}");
    }

    #[test]
    fn a_cut_off_body_gives_its_start_and_other_bytes_nothing() {
        for len in 0..EXAMPLE.len() {
            let unpacked = unpack(&EXAMPLE[..len]);
            assert_eq!(unpacked.is_some(), len >= 16, "{len}");
        }
        assert_eq!(unpack(b"\x10\0\0\0\x04\0\0\0ABCD\0\0\0\0{\\r}"), None);
        assert_eq!(unpack(b"\x10\0\0\0\xff\xff\xff\xffMELA\0\0\0\0{\\r}"), None);
    }

    #[test]
    fn a_body_that_unpacks_to_too_much_is_refused() {
        // Seventeen bytes for every two, from right behind the place being
        // written.
        let mut bytes = b"\0\0\0\0\0\0\0\0LZFu\0\0\0\0".to_vec();
        let mut at = PRESET.len();
        for _ in 0..MAX_RTF_BYTES / (17 * 8) + 1 {
            let references = (0..8).flat_map(|index| {
                let from = (at + index * 17 + 1) % WINDOW;
                ((from << 4 | 0xF) as u16).to_be_bytes()
            });
            bytes.extend(std::iter::once(0xFF).chain(references));
            at = (at + 8 * 17) % WINDOW;
        }
        assert!(unpack(&bytes[..1_000]).is_some());
        assert!(unpack(&bytes).is_none());
    }
}
