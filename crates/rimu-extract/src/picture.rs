//! The type and the pixel size of a picture, read from its header.
//!
//! Only the header is looked at and no pixel is decoded, so a hostile file
//! costs nothing here. The formats are the ones macOS reads and mail holds:
//! JPEG, PNG, GIF, WebP, BMP, TIFF and HEIC.

/// What the header of a picture says.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PictureHeader {
    /// The MIME type by content, whatever the message calls the file.
    pub mime: &'static str,
    /// Width in pixels, as stored (before any rotation the file asks for).
    pub width: u32,
    /// Height in pixels, as stored.
    pub height: u32,
}

/// Read the type and the size of a picture.
///
/// Input: the file's bytes. For a file with several pictures (TIFF, GIF) the
/// size is that of the first, for HEIC that of the largest. Returns `None`
/// for any other format and for a header that is cut short or makes no
/// sense.
pub fn picture_header(data: &[u8]) -> Option<PictureHeader> {
    let (mime, size) = if data.starts_with(b"\x89PNG\r\n\x1a\n") {
        ("image/png", (be32(data, 16)?, be32(data, 20)?))
    } else if data.starts_with(b"\xff\xd8\xff") {
        ("image/jpeg", jpeg_size(data)?)
    } else if data.starts_with(b"GIF87a") || data.starts_with(b"GIF89a") {
        ("image/gif", (le16(data, 6)?, le16(data, 8)?))
    } else if data.starts_with(b"RIFF") && data.get(8..12) == Some(b"WEBP") {
        ("image/webp", webp_size(data)?)
    } else if data.starts_with(b"II*\0") {
        ("image/tiff", tiff_size(data, le16, le32)?)
    } else if data.starts_with(b"MM\0*") {
        ("image/tiff", tiff_size(data, be16, be32)?)
    } else if data.get(4..8) == Some(b"ftyp") && is_heic_brand(data.get(8..12)?) {
        ("image/heic", heic_size(data)?)
    } else if data.starts_with(b"BM") {
        ("image/bmp", bmp_size(data)?)
    } else {
        return None;
    };
    (size.0 > 0 && size.1 > 0).then_some(PictureHeader { mime, width: size.0, height: size.1 })
}

/// `N` bytes at an offset. Returns `None` past the end.
fn bytes<const N: usize>(data: &[u8], at: usize) -> Option<[u8; N]> {
    data.get(at..at.checked_add(N)?)?.try_into().ok()
}

/// A big-endian 16-bit number at an offset. Returns `None` past the end.
fn be16(data: &[u8], at: usize) -> Option<u32> {
    bytes(data, at).map(|b| u32::from(u16::from_be_bytes(b)))
}

/// A little-endian 16-bit number at an offset. Returns `None` past the end.
fn le16(data: &[u8], at: usize) -> Option<u32> {
    bytes(data, at).map(|b| u32::from(u16::from_le_bytes(b)))
}

/// A big-endian 32-bit number at an offset. Returns `None` past the end.
fn be32(data: &[u8], at: usize) -> Option<u32> {
    bytes(data, at).map(u32::from_be_bytes)
}

/// A little-endian 32-bit number at an offset. Returns `None` past the end.
fn le32(data: &[u8], at: usize) -> Option<u32> {
    bytes(data, at).map(u32::from_le_bytes)
}

/// The size in a JPEG's start-of-frame segment.
///
/// Input: the file. Returns width and height, or `None` when the picture
/// data starts, or the file ends, before one was found.
fn jpeg_size(data: &[u8]) -> Option<(u32, u32)> {
    let mut at = 2;
    loop {
        if *data.get(at)? != 0xff {
            return None;
        }
        match *data.get(at + 1)? {
            // Fill bytes before a marker.
            0xff => at += 1,
            // Markers without a length.
            0x01 | 0xd0..=0xd8 => at += 2,
            0xc0..=0xc3 | 0xc5..=0xc7 | 0xc9..=0xcb | 0xcd..=0xcf => {
                return Some((be16(data, at + 7)?, be16(data, at + 5)?));
            }
            // The end, or the picture data without a frame header.
            0xd9 | 0xda => return None,
            // Any other segment (the marker space is open): skip it.
            _ => at += 2 + (be16(data, at + 2)?.max(2) as usize),
        }
    }
}

/// The canvas size of a WebP file, in any of its three forms.
///
/// Input: the file. Returns width and height.
fn webp_size(data: &[u8]) -> Option<(u32, u32)> {
    match data.get(12..16)? {
        b"VP8X" => {
            let dimension = |at: usize| Some(le16(data, at)? + (u32::from(*data.get(at + 2)?) << 16) + 1);
            Some((dimension(24)?, dimension(27)?))
        }
        b"VP8L" if *data.get(20)? == 0x2f => {
            let bits = le32(data, 21)?;
            Some(((bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1))
        }
        b"VP8 " if data.get(23..26)? == b"\x9d\x01\x2a" => Some((le16(data, 26)? & 0x3fff, le16(data, 28)? & 0x3fff)),
        // Chunk names are open-ended; no other one starts a picture.
        _ => None,
    }
}

/// The size of a TIFF's first picture.
///
/// Inputs: the file and the readers of 16-bit and 32-bit numbers in its byte
/// order. Returns width and height.
fn tiff_size(
    data: &[u8],
    read16: fn(&[u8], usize) -> Option<u32>,
    read32: fn(&[u8], usize) -> Option<u32>,
) -> Option<(u32, u32)> {
    let directory = read32(data, 4)? as usize;
    let entries = read16(data, directory)? as usize;
    let field = |tag: u32| {
        let at = (0..entries).map(|n| directory + 2 + n * 12).find(|at| read16(data, *at) == Some(tag))?;
        match read16(data, at + 2)? {
            3 => read16(data, at + 8),
            4 => read32(data, at + 8),
            // Any other field type (an open set) is no size.
            _ => None,
        }
    };
    Some((field(256)?, field(257)?))
}

/// The size in a bitmap's header.
///
/// Input: the file. Returns width and height; the height is stored negative
/// when the rows run from the top.
fn bmp_size(data: &[u8]) -> Option<(u32, u32)> {
    match le32(data, 14)? {
        12 => Some((le16(data, 18)?, le16(data, 20)?)),
        40..=256 => Some((le32(data, 18)?, bytes(data, 22).map(i32::from_le_bytes)?.unsigned_abs())),
        // Any other header size is no bitmap.
        _ => None,
    }
}

/// Whether a file type box names HEIC (HEVC pictures in the HEIF container).
///
/// Input: the major brand.
fn is_heic_brand(brand: &[u8]) -> bool {
    [b"heic", b"heix", b"heim", b"heis", b"hevc", b"hevx", b"mif1", b"msf1"].iter().any(|known| *known == brand)
}

/// The boxes of an ISO media file one after the other.
///
/// Input: the bytes that hold them. Returns each box's type and content, up
/// to the first one that is cut short.
fn boxes(mut data: &[u8]) -> impl Iterator<Item = ([u8; 4], &[u8])> {
    std::iter::from_fn(move || {
        let kind = bytes(data, 4)?;
        let (header, length) = match be32(data, 0)? {
            // To the end of what is around it.
            0 => (8, data.len()),
            1 => (16, usize::try_from(u64::from_be_bytes(bytes(data, 8)?)).ok()?),
            length => (8, length as usize),
        };
        let content = data.get(header..length)?;
        data = &data[length..];
        Some((kind, content))
    })
}

/// The size of the largest picture in a HEIC file.
///
/// Input: the file. A photo is stored as tiles, each with a size of its own
/// beside that of the whole; the whole is the largest. Returns width and
/// height.
fn heic_size(data: &[u8]) -> Option<(u32, u32)> {
    // `meta` has four bytes of version and flags before its boxes.
    let meta = content_of(data, b"meta")?.get(4..)?;
    let properties = content_of(content_of(meta, b"iprp")?, b"ipco")?;
    boxes(properties)
        .filter(|(kind, _)| kind == b"ispe")
        .filter_map(|(_, content)| Some((be32(content, 4)?, be32(content, 8)?)))
        .max_by_key(|(width, height)| u64::from(*width) * u64::from(*height))
}

/// The content of the first box of a type.
///
/// Inputs: the bytes that hold the boxes and the type. Returns `None` when
/// there is no such box.
fn content_of<'d>(data: &'d [u8], wanted: &[u8; 4]) -> Option<&'d [u8]> {
    boxes(data).find(|(kind, _)| kind == wanted).map(|(_, content)| content)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An ISO media box. Inputs: its type and content. Returns its bytes.
    fn media_box(kind: &[u8; 4], content: &[u8]) -> Vec<u8> {
        [&(content.len() as u32 + 8).to_be_bytes()[..], kind, content].concat()
    }

    /// The size property of a HEIC picture. Returns the box.
    fn ispe(width: u32, height: u32) -> Vec<u8> {
        media_box(b"ispe", &[&[0; 4][..], &width.to_be_bytes(), &height.to_be_bytes()].concat())
    }

    /// Made-up files of every format, each 1200 by 800 pixels.
    fn samples() -> Vec<(&'static str, Vec<u8>)> {
        let png = [&b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR"[..], &1200u32.to_be_bytes(), &800u32.to_be_bytes()].concat();
        // An APP0 segment, a fill byte, then the frame header.
        let jpeg = b"\xff\xd8\xff\xe0\0\x04ab\xff\xff\xc2\0\x11\x08\x03\x20\x04\xb0\x03".to_vec();
        let gif = b"GIF89a\xb0\x04\x20\x03".to_vec();
        let riff = |chunk: &[u8]| [&b"RIFF\0\0\0\0WEBP"[..], chunk].concat();
        let vp8x = riff(b"VP8X\x0a\0\0\0\0\0\0\0\xaf\x04\0\x1f\x03\0");
        let vp8l = riff(&[&b"VP8L\0\0\0\0\x2f"[..], &(1199u32 | 799 << 14).to_le_bytes()].concat());
        let vp8 = riff(b"VP8 \0\0\0\0\0\0\0\x9d\x01\x2a\xb0\x04\x20\x03");
        // A width in a 16-bit field and a height in a 32-bit one.
        let tiff_le = b"II*\0\x08\0\0\0\x02\0\0\x01\x03\0\x01\0\0\0\xb0\x04\0\0\x01\x01\x04\0\x01\0\0\0\x20\x03\0\0";
        let tiff_be = b"MM\0*\0\0\0\x08\0\x02\x01\0\0\x03\0\0\0\x01\x04\xb0\0\0\x01\x01\0\x04\0\0\0\x01\0\0\x03\x20";
        let mut bmp = b"BM\0\0\0\0\0\0\0\0\0\0\0\0\x28\0\0\0".to_vec();
        bmp.extend(1200i32.to_le_bytes());
        bmp.extend((-800i32).to_le_bytes());
        let ipco = media_box(b"ipco", &[ispe(512, 512), ispe(1200, 800), ispe(320, 240)].concat());
        let meta = [&[0; 4][..], &media_box(b"hdlr", b"pict"), &media_box(b"iprp", &ipco)].concat();
        let heic = [media_box(b"ftyp", b"heic\0\0\0\0"), media_box(b"meta", &meta)].concat();
        vec![
            ("image/png", png),
            ("image/jpeg", jpeg),
            ("image/gif", gif),
            ("image/webp", vp8x),
            ("image/webp", vp8l),
            ("image/webp", vp8),
            ("image/tiff", tiff_le.to_vec()),
            ("image/tiff", tiff_be.to_vec()),
            ("image/bmp", bmp),
            ("image/heic", heic),
        ]
    }

    #[test]
    fn the_size_is_read_from_every_format() {
        for (mime, data) in samples() {
            assert_eq!(picture_header(&data), Some(PictureHeader { mime, width: 1200, height: 800 }), "{mime}");
        }
    }

    /// Cut anywhere, a header gives nothing or the right size, and never a
    /// panic.
    #[test]
    fn a_header_cut_short_is_no_picture() {
        for (mime, data) in samples() {
            for end in 0..data.len() {
                let header = picture_header(&data[..end]);
                assert!(header.is_none_or(|h| (h.width, h.height) == (1200, 800)), "{mime} cut at {end}: {header:?}");
            }
        }
    }

    #[test]
    fn other_files_are_no_pictures() {
        let heic_without_boxes = media_box(b"ftyp", b"heic\0\0\0\0");
        let endless = [&heic_without_boxes[..], b"\0\0\0\x01meta\xff\xff\xff\xff\xff\xff\xff\xff"].concat();
        for data in [&b""[..], b"%PDF-1.4", b"BM is a text", b"\xff\xd8\xff\xd9", &heic_without_boxes, &endless] {
            assert_eq!(picture_header(data), None, "{data:?}");
        }
    }
}
