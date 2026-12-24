//! Bounded ZIP access shared by the extractors of zip-based formats and of
//! zip archives.
//!
//! Every entry read is capped, and a document reading several entries shares
//! one budget across them, so a decompression bomb cannot exhaust memory.

use std::borrow::Cow;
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
/// Inputs: an open archive. Returns the entry names in archive order,
/// leaving out names that cannot be decoded.
pub(crate) fn names(archive: &Archive<'_>) -> Vec<String> {
    archive.file_names().filter_map(Result::ok).map(Cow::into_owned).collect()
}

/// How much one document may decompress in total, across all its entries.
///
/// A file can hold hundreds of members that each stay under the per-entry cap
/// but together expand to gigabytes, so readers of several entries share one
/// budget of bytes and of entries read.
pub(crate) struct Budget {
    /// Decompressed bytes still allowed.
    bytes: usize,
    /// Entries that may still be read.
    entries: usize,
}

impl Budget {
    /// Create a budget.
    ///
    /// Inputs: the decompressed bytes allowed in total and the number of
    /// entries that may be read. Returns the fresh budget.
    pub(crate) fn new(bytes: usize, entries: usize) -> Self {
        Self { bytes, entries }
    }

    /// Whether nothing more may be read.
    ///
    /// Returns `true` once either the bytes or the entries are used up.
    pub(crate) fn is_spent(&self) -> bool {
        self.bytes == 0 || self.entries == 0
    }
}

/// An entry's size as the archive states it.
pub(crate) trait DeclaredSize {
    /// Returns the uncompressed size, which may be a lie.
    fn declared_size(&self) -> u64;
}

impl<R: Read + ?Sized> DeclaredSize for zip::read::ZipFile<'_, R> {
    /// Returns the size in the entry's header.
    fn declared_size(&self) -> u64 {
        self.size()
    }
}

/// Read one entry fully, refusing entries whose decompressed size exceeds `cap`.
///
/// Inputs: the archive, the entry name and the maximum number of decompressed
/// bytes allowed. Returns the content, or `None` if the entry is missing,
/// unreadable, or larger than `cap` (treated as a possible zip bomb).
pub(crate) fn read_entry(archive: &mut Archive<'_>, name: &str, cap: usize) -> Option<Vec<u8>> {
    read_entry_within(archive, name, &mut Budget::new(cap, 1))
}

/// Read one entry fully, charging what it decompresses to a shared budget.
///
/// Inputs: the archive, the entry name and the document's remaining budget;
/// the entry may be no larger than the bytes left in it. Every decompressed
/// byte is charged, also for an entry that turns out too large, an entry
/// declaring more than the bytes left spends the whole budget, and each
/// entry found counts against the entry allowance. Returns the content, or
/// `None` if the budget is spent or the entry is missing, unreadable or
/// larger than the bytes left.
pub(crate) fn read_entry_within(archive: &mut Archive<'_>, name: &str, budget: &mut Budget) -> Option<Vec<u8>> {
    if budget.is_spent() {
        return None;
    }
    read_open(archive.by_name(name).ok()?, budget)
}

/// Read the entry at a position fully, as [`read_entry_within`] does.
///
/// Inputs: the archive, the entry's number and the remaining budget. Returns
/// the content, or `None` as there, also for an encrypted entry.
pub(crate) fn read_index_within(archive: &mut Archive<'_>, index: usize, budget: &mut Budget) -> Option<Vec<u8>> {
    if budget.is_spent() {
        return None;
    }
    read_open(archive.by_index(index).ok()?, budget)
}

/// Read an opened entry, charging the budget.
///
/// Inputs: the entry and the budget, which is not spent. Returns as
/// [`read_entry_within`].
fn read_open(entry: impl Read + Sized + DeclaredSize, budget: &mut Budget) -> Option<Vec<u8>> {
    let cap = budget.bytes;
    budget.entries -= 1;
    if entry.declared_size() > cap as u64 {
        // Too large for what is left: the document has used its budget.
        budget.bytes = 0;
        return None;
    }
    let mut buf = Vec::new();
    // The declared size can lie, so the real read is bounded as well.
    let read = entry.take(cap as u64 + 1).read_to_end(&mut buf);
    budget.bytes = budget.bytes.saturating_sub(buf.len());
    read.ok()?;
    if buf.len() > cap {
        return None;
    }
    Some(buf)
}
