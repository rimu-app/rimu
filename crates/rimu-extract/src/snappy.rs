//! Decompression of one raw Snappy block, which iWork files are made of.
//!
//! Written here because it is a few lines and the input is hostile: the
//! output can never grow past the caller's cap.

/// Read a little-endian base-128 number.
///
/// Inputs: the bytes and the position, which is moved past the number.
/// Returns `None` if the number is cut off or longer than 64 bits.
pub(crate) fn varint(data: &[u8], at: &mut usize) -> Option<u64> {
    let mut value = 0;
    for shift in (0..64).step_by(7) {
        let byte = *data.get(*at)?;
        *at += 1;
        value |= u64::from(byte & 0x7F) << shift;
        if byte & 0x80 == 0 {
            return Some(value);
        }
    }
    None
}

/// Decompress a block.
///
/// Inputs: the block and the most bytes it may give. Returns the content, or
/// `None` if the block is broken or says it is larger than `cap`.
pub(crate) fn decompress(block: &[u8], cap: usize) -> Option<Vec<u8>> {
    let mut at = 0;
    let length = usize::try_from(varint(block, &mut at)?).ok().filter(|&length| length <= cap)?;
    let mut out = Vec::new();
    while at < block.len() {
        let tag = block[at];
        at += 1;
        match tag & 3 {
            0 => {
                let mut count = usize::from(tag >> 2);
                if count >= 60 {
                    count = little_endian(block, &mut at, count - 59)?;
                }
                let end = at.checked_add(count)?.checked_add(1)?;
                out.extend_from_slice(block.get(at..end)?);
                at = end;
            }
            1 => {
                let high = usize::from(tag >> 5) << 8;
                let offset = high | little_endian(block, &mut at, 1)?;
                copy(&mut out, offset, usize::from((tag >> 2) & 7) + 4, length)?;
            }
            2 => {
                let offset = little_endian(block, &mut at, 2)?;
                copy(&mut out, offset, usize::from(tag >> 2) + 1, length)?;
            }
            // The two bits have four values; this is the fourth.
            _ => {
                let offset = little_endian(block, &mut at, 4)?;
                copy(&mut out, offset, usize::from(tag >> 2) + 1, length)?;
            }
        }
        if out.len() > length {
            return None;
        }
    }
    (out.len() == length).then_some(out)
}

/// Read a little-endian number of a few bytes.
///
/// Inputs: the bytes, the position (moved past the number) and its width of
/// 1 to 4 bytes. Returns `None` if it is cut off.
fn little_endian(data: &[u8], at: &mut usize, width: usize) -> Option<usize> {
    let bytes = data.get(*at..at.checked_add(width)?)?;
    *at += width;
    Some(bytes.iter().rev().fold(0, |value, &byte| (value << 8) | usize::from(byte)))
}

/// Repeat bytes already written; the copy may run into its own output.
///
/// Inputs: the output, how far back to start, how many bytes and the length
/// the output may not pass. Returns `None` for a place before the start or
/// an output that would grow too long.
fn copy(out: &mut Vec<u8>, offset: usize, count: usize, length: usize) -> Option<()> {
    if offset == 0 || offset > out.len() || out.len() + count > length {
        return None;
    }
    let from = out.len() - offset;
    for index in from..from + count {
        out.push(out[index]);
    }
    Some(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Literals, copies that overlap their output and a long literal.
    #[test]
    fn literals_and_copies() {
        // "ab", then copy 6 from 2 back.
        let block = [8, 0b0000_0100, b'a', b'b', 0b0000_1001, 2];
        assert_eq!(decompress(&block, 100).unwrap(), b"abababab");
        let mut long = vec![100, 60 << 2, 99];
        long.extend([b'x'; 100]);
        assert_eq!(decompress(&long, 100).unwrap(), [b'x'; 100]);
    }

    /// Huge lengths, offsets before the start and cut-off blocks give nothing.
    #[test]
    fn broken_blocks_are_refused() {
        assert_eq!(decompress(&[0xFF, 0xFF, 0xFF, 0xFF, 0x0F], 1 << 20), None);
        assert_eq!(decompress(&[4, 0b0000_0001, 1], 100), None);
        assert_eq!(decompress(&[4, 63 << 2, 0xFF, 0xFF, 0xFF, 0xFF], 100), None);
        assert_eq!(decompress(&[9, 4, b'a'], 100), None);
        assert_eq!(decompress(&[2, 0, b'a', 0b1111_1110, 1, 0], 100), None);
        assert_eq!(decompress(&[0x80; 20], 100), None);
    }
}
