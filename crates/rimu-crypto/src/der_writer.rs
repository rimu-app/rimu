//! Writing DER, the encoding of the CMS objects Rimu makes itself: a tag, a
//! length written in advance, and the contents.

use crate::ber::{OBJECT_IDENTIFIER, OCTET_STRING, SEQUENCE};

/// The bit of a tag that says an element is made of other elements.
pub(crate) const CONSTRUCTED: u8 = 0x20;
/// The class bits of a context-specific tag, in their place in the tag.
const CONTEXT_BITS: u8 = 0x80;

/// Write one element.
///
/// Inputs: the tag byte and the contents in pieces, which are joined.
/// Returns the element.
pub(crate) fn element(tag: u8, pieces: &[&[u8]]) -> Vec<u8> {
    let len: usize = pieces.iter().map(|piece| piece.len()).sum();
    let mut out = Vec::with_capacity(len + 2 + std::mem::size_of::<usize>());
    out.push(tag);
    if len < 0x80 {
        out.push(len as u8);
    } else {
        // The number of length bytes, then the length without leading zeros.
        let bytes = len.to_be_bytes();
        let bytes = &bytes[len.leading_zeros() as usize / 8..];
        out.push(0x80 | bytes.len() as u8);
        out.extend_from_slice(bytes);
    }
    for piece in pieces {
        out.extend_from_slice(piece);
    }
    out
}

/// Write a sequence.
///
/// Input: its members, each a whole element. Returns the sequence.
pub(crate) fn sequence(members: &[&[u8]]) -> Vec<u8> {
    element(SEQUENCE | CONSTRUCTED, members)
}

/// Write a byte string.
///
/// Input: the bytes. Returns the element.
pub(crate) fn octets(bytes: &[u8]) -> Vec<u8> {
    element(OCTET_STRING, &[bytes])
}

/// Write an object identifier.
///
/// Input: the identifier's encoded bytes. Returns the element.
pub(crate) fn identifier(bytes: &[u8]) -> Vec<u8> {
    element(OBJECT_IDENTIFIER, &[bytes])
}

/// Write an element made of other elements under a context tag.
///
/// Inputs: the number in the brackets (0 to 30) and the members, each a
/// whole element. Returns `[number]` with the members in it.
pub(crate) fn context(number: u8, members: &[&[u8]]) -> Vec<u8> {
    element(CONTEXT_BITS | CONSTRUCTED | number, members)
}

/// Write a byte string under a context tag that replaces its own.
///
/// Inputs: the number in the brackets (0 to 30) and the bytes. Returns the
/// element.
pub(crate) fn context_octets(number: u8, bytes: &[u8]) -> Vec<u8> {
    element(CONTEXT_BITS | number, &[bytes])
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ber;

    #[test]
    fn lengths_are_written_the_shortest_way_and_read_back() {
        for (len, header) in [
            (0, &[0x04, 0x00][..]),
            (127, &[0x04, 0x7F]),
            (128, &[0x04, 0x81, 0x80]),
            (255, &[0x04, 0x81, 0xFF]),
            (256, &[0x04, 0x82, 0x01, 0x00]),
            (65_536, &[0x04, 0x83, 0x01, 0x00, 0x00]),
        ] {
            let written = octets(&vec![7; len]);
            assert_eq!(&written[..header.len()], header);
            let (read, rest) = ber::read(&written).unwrap();
            assert!(read.definite && read.content.len() == len && rest.is_empty(), "{len}");
        }
    }

    #[test]
    fn elements_nest() {
        let written = context(2, &[&sequence(&[&identifier(&[0x2A]), &context_octets(0, b"ab")])]);
        assert_eq!(written, [0xA2, 0x09, 0x30, 0x07, 0x06, 0x01, 0x2A, 0x80, 0x02, b'a', b'b']);
    }
}
