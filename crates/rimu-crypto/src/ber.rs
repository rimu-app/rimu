//! A small reader for BER, the encoding of CMS objects in mail.
//!
//! The `der` crate reads DER only: every length known in advance. Mail
//! programs that write a CMS object while they encrypt (Outlook, OpenSSL's
//! streaming mode) use BER's other forms: a length left open and closed by
//! an end marker, and a byte string split into pieces. This reader takes
//! both, and only what an encrypted S/MIME body needs: it walks elements,
//! it does not decode values.

/// How deep elements may nest. A CMS object nests about ten deep; this
/// bounds the work on a hostile one.
const MAX_DEPTH: usize = 24;

/// The class bits of the tag of a universal type.
pub(crate) const UNIVERSAL: u8 = 0;
/// The class bits of a context-specific tag (`[0]`, `[1]`, …).
pub(crate) const CONTEXT: u8 = 2;

/// The universal tag numbers used here.
pub(crate) const INTEGER: u8 = 2;
pub(crate) const OCTET_STRING: u8 = 4;
pub(crate) const OBJECT_IDENTIFIER: u8 = 6;
pub(crate) const SEQUENCE: u8 = 16;
pub(crate) const SET: u8 = 17;

/// One BER element.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Element<'a> {
    /// The tag's class: [`UNIVERSAL`], [`CONTEXT`], or 1 and 3 for the two
    /// classes CMS does not use.
    pub class: u8,
    /// Whether the element is made of other elements.
    pub constructed: bool,
    /// The tag number, 0 to 30.
    pub number: u8,
    /// The element's contents, without its header and, for an open length,
    /// without the end marker.
    pub content: &'a [u8],
    /// The whole element as it stands in the input.
    pub raw: &'a [u8],
    /// Whether the length was written in advance (DER's way).
    pub definite: bool,
}

impl<'a> Element<'a> {
    /// Whether the element is of a universal type.
    ///
    /// Input: the tag number. Returns true when class and number match.
    pub(crate) fn is(&self, number: u8) -> bool {
        self.class == UNIVERSAL && self.number == number
    }

    /// Whether the element carries a context tag.
    ///
    /// Input: the number in the brackets. Returns true for `[number]`.
    pub(crate) fn is_context(&self, number: u8) -> bool {
        self.class == CONTEXT && self.number == number
    }

    /// The elements this one is made of.
    ///
    /// Returns them in order, or `None` when the element is not
    /// constructed or its contents are not well-formed elements.
    pub(crate) fn children(&self) -> Option<Vec<Element<'a>>> {
        if !self.constructed {
            return None;
        }
        let mut rest = self.content;
        let mut children = Vec::new();
        while !rest.is_empty() {
            let (child, after) = read_at(rest, 1)?;
            children.push(child);
            rest = after;
        }
        Some(children)
    }

    /// The bytes of a byte string, whole or in pieces.
    ///
    /// Returns the contents of a primitive element, or the joined contents
    /// of the pieces of a constructed one (pieces may themselves be in
    /// pieces); `None` when a piece is not a byte string.
    pub(crate) fn octets(&self) -> Option<Vec<u8>> {
        let mut out = Vec::with_capacity(self.content.len());
        self.append_octets(&mut out, 0)?;
        Some(out)
    }

    /// Add this byte string's bytes to a buffer.
    ///
    /// Inputs: the buffer and how deep in pieces this element sits.
    /// Returns `None` when the pieces nest too deep or are not byte
    /// strings.
    fn append_octets(&self, out: &mut Vec<u8>, depth: usize) -> Option<()> {
        if !self.constructed {
            out.extend_from_slice(self.content);
            return Some(());
        }
        if depth >= MAX_DEPTH {
            return None;
        }
        for piece in self.children()? {
            if !piece.is(OCTET_STRING) {
                return None;
            }
            piece.append_octets(out, depth + 1)?;
        }
        Some(())
    }
}

/// Read the element at the start of some bytes.
///
/// Input: the bytes. Returns the element and what follows it, or `None`
/// when the bytes do not start with a well-formed element.
pub(crate) fn read(input: &[u8]) -> Option<(Element<'_>, &[u8])> {
    read_at(input, 0)
}

/// Read the element at the start of some bytes, at a nesting depth.
///
/// Inputs: the bytes and the depth of the element. Returns as [`read`];
/// `None` too when an open length nests deeper than [`MAX_DEPTH`].
fn read_at(input: &[u8], depth: usize) -> Option<(Element<'_>, &[u8])> {
    let (&identifier, after_identifier) = input.split_first()?;
    let number = identifier & 0x1F;
    if number == 0x1F {
        // A tag number over 30 takes more bytes; CMS has none.
        return None;
    }
    let (class, constructed) = (identifier >> 6, identifier & 0x20 != 0);
    let (&first, after_first) = after_identifier.split_first()?;
    // An element over `content_len` bytes that start `header_len` bytes in.
    let element = |header_len: usize, content_len: usize, trailer_len: usize, definite: bool| Element {
        class,
        constructed,
        number,
        content: &input[header_len..header_len + content_len],
        raw: &input[..header_len + content_len + trailer_len],
        definite,
    };
    if first == 0x80 {
        // An open length: elements follow until two zero bytes.
        if !constructed || depth >= MAX_DEPTH {
            return None;
        }
        let mut rest = after_first;
        loop {
            if rest.starts_with(&[0, 0]) {
                let content_len = after_first.len() - rest.len();
                return Some((element(2, content_len, 2, false), &rest[2..]));
            }
            let (_, after) = read_at(rest, depth + 1)?;
            rest = after;
        }
    }
    let (len, body) = if first < 0x80 {
        (usize::from(first), after_first)
    } else {
        let count = usize::from(first & 0x7F);
        if count > std::mem::size_of::<usize>() || after_first.len() < count {
            return None;
        }
        let len = after_first[..count].iter().fold(0usize, |len, &byte| (len << 8) | usize::from(byte));
        (len, &after_first[count..])
    };
    if body.len() < len {
        return None;
    }
    Some((element(input.len() - body.len(), len, 0, true), &body[len..]))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_lengths_written_in_advance() {
        let (element, rest) = read(&[0x30, 0x03, 0x02, 0x01, 0x05, 0xFF]).unwrap();
        assert!(element.is(SEQUENCE) && element.constructed && element.definite);
        assert_eq!(element.raw, [0x30, 0x03, 0x02, 0x01, 0x05]);
        assert_eq!(rest, [0xFF]);
        let children = element.children().unwrap();
        assert_eq!(children.len(), 1);
        assert!(children[0].is(INTEGER));
        assert_eq!(children[0].content, [0x05]);
        // A two-byte length.
        let mut long = vec![0x04, 0x82, 0x01, 0x00];
        long.extend(std::iter::repeat_n(7u8, 256));
        let (element, rest) = read(&long).unwrap();
        assert_eq!(element.content.len(), 256);
        assert!(rest.is_empty());
    }

    #[test]
    fn reads_open_lengths_and_strings_in_pieces() {
        // [0] { OCTET STRING in two pieces, one of them in pieces itself }, all open-ended.
        let bytes = [
            0xA0, 0x80, 0x24, 0x80, 0x04, 0x02, b'a', b'b', 0x24, 0x80, 0x04, 0x01, b'c', 0x00, 0x00, 0x04, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x09,
        ];
        let (element, rest) = read(&bytes).unwrap();
        assert!(element.is_context(0) && !element.definite);
        assert_eq!(rest, [0x09]);
        assert_eq!(element.raw.len(), bytes.len() - 1);
        let children = element.children().unwrap();
        assert_eq!(children.len(), 1);
        assert_eq!(children[0].octets().unwrap(), b"abc");
    }

    #[test]
    fn malformed_input_gives_none() {
        assert!(read(&[]).is_none());
        assert!(read(&[0x30]).is_none());
        assert!(read(&[0x30, 0x05, 0x00]).is_none(), "shorter than its length");
        assert!(read(&[0x1F, 0x81, 0x00]).is_none(), "a long tag number");
        assert!(read(&[0x04, 0x80, 0x00, 0x00]).is_none(), "an open length on a primitive");
        assert!(read(&[0x30, 0x80, 0x02, 0x01, 0x05]).is_none(), "no end marker");
        assert!(read(&[0x04, 0x89, 1, 1, 1, 1, 1, 1, 1, 1, 1]).is_none(), "a length too large to hold");
        // Pieces that are not byte strings.
        let (element, _) = read(&[0x24, 0x03, 0x02, 0x01, 0x05]).unwrap();
        assert!(element.octets().is_none());
        // Nesting beyond the limit.
        let mut deep = Vec::new();
        for _ in 0..40 {
            deep.extend_from_slice(&[0x30, 0x80]);
        }
        deep.extend(std::iter::repeat_n(0u8, 80));
        assert!(read(&deep).is_none());
    }
}
