//! Reading little-endian numbers and byte runs from untrusted bytes.

/// A place in some bytes that only moves forward.
///
/// Every read checks what is left first, so a length taken from the input
/// can never reach past its end, and nothing is copied or allocated.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) struct Reader<'a> {
    /// The bytes not read yet.
    rest: &'a [u8],
}

impl<'a> Reader<'a> {
    /// A reader at the start of some bytes.
    pub(super) fn new(bytes: &'a [u8]) -> Self {
        Self { rest: bytes }
    }

    /// The bytes not read yet.
    pub(super) fn rest(&self) -> &'a [u8] {
        self.rest
    }

    /// The next `len` bytes.
    ///
    /// Input: how many. Returns `None`, and stays where it is, when fewer
    /// are left.
    pub(super) fn take(&mut self, len: usize) -> Option<&'a [u8]> {
        let (taken, rest) = self.rest.split_at_checked(len)?;
        self.rest = rest;
        Some(taken)
    }

    /// The next `len` bytes of a value that is padded to a multiple of four.
    ///
    /// Input: the length without the padding, which is skipped. Padding cut
    /// off by the end of the input is no error. Returns `None` when fewer
    /// than `len` bytes are left.
    pub(super) fn take_padded(&mut self, len: usize) -> Option<&'a [u8]> {
        let taken = self.take(len)?;
        let padding = (4 - len % 4) % 4;
        self.rest = self.rest.get(padding..).unwrap_or_default();
        Some(taken)
    }

    /// The next `N` bytes as an array, or `None` when fewer are left.
    fn array<const N: usize>(&mut self) -> Option<[u8; N]> {
        self.take(N)?.try_into().ok()
    }

    /// The next byte, or `None` at the end.
    pub(super) fn u8(&mut self) -> Option<u8> {
        self.array().map(u8::from_le_bytes)
    }

    /// The next 16-bit number, or `None` when it is cut off.
    pub(super) fn u16(&mut self) -> Option<u16> {
        self.array().map(u16::from_le_bytes)
    }

    /// The next 32-bit number, or `None` when it is cut off.
    pub(super) fn u32(&mut self) -> Option<u32> {
        self.array().map(u32::from_le_bytes)
    }

    /// The next 32-bit number as a length, or `None` when it is cut off.
    pub(super) fn len(&mut self) -> Option<usize> {
        usize::try_from(self.u32()?).ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_stop_at_the_end_without_moving() {
        let mut reader = Reader::new(&[1, 2, 0, 3, 0, 0, 0, 9]);
        assert_eq!(reader.u8(), Some(1));
        assert_eq!(reader.u16(), Some(2));
        assert_eq!(reader.u32(), Some(3));
        assert_eq!(reader.u16(), None);
        assert_eq!(reader.take(usize::MAX), None);
        assert_eq!(reader.take_padded(usize::MAX), None);
        assert_eq!(reader.rest(), [9]);
        assert_eq!(reader.take_padded(1), Some(&[9][..]), "cut off padding is no error");
        assert_eq!(reader.u8(), None);
    }
}
