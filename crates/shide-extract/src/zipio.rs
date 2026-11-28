//! Bounded ZIP access shared by the OOXML and ODF extractors.
//!
//! Every entry read is capped so a decompression bomb cannot exhaust memory.

use std::io::{Cursor, Read};
use zip::ZipArchive;

/// A ZIP archive borrowed from an in-memory buffer.
pub(crate) type Archive<'a> = ZipArchive<Cursor<&'a [u8]>>;

/// Open `data` as a ZIP archive.
///
/// Inputs: the raw archive bytes. Returns `None` if the bytes are not a
/// readable ZIP archive.
pub(crate) fn open(data: &[u8]) -> Option<Archive<'_>> {
    ZipArchive::new(Cursor::new(data)).ok()
}

/// List the names of all entries in the archive.
///
/// Inputs: an open archive. Returns the entry names in archive order.
pub(crate) fn names(archive: &Archive<'_>) -> Vec<String> {
    archive.file_names().map(str::to_owned).collect()
}

/// Read one entry fully, refusing entries whose decompressed size exceeds `cap`.
///
/// Inputs: the archive, the entry name and the maximum number of decompressed
/// bytes allowed. Returns the content, or `None` if the entry is missing,
/// unreadable, or larger than `cap` (treated as a possible zip bomb).
pub(crate) fn read_entry(archive: &mut Archive<'_>, name: &str, cap: usize) -> Option<Vec<u8>> {
    let entry = archive.by_name(name).ok()?;
    if entry.size() > cap as u64 {
        return None;
    }
    let mut buf = Vec::new();
    // The declared size can lie, so the real read is bounded as well.
    entry.take(cap as u64 + 1).read_to_end(&mut buf).ok()?;
    if buf.len() > cap {
        return None;
    }
    Some(buf)
}
