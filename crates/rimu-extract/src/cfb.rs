//! A small read-only reader of OLE compound files (MS-CFB), the container of
//! the legacy Office formats.
//!
//! The input is hostile: a chain that comes back to a sector is refused, the
//! directory tree is walked with a visited set, and nothing is allocated from
//! a length the file declares.

/// The bytes every compound file starts with.
pub(crate) const MAGIC: [u8; 8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];

/// The largest sector id that names a real sector.
const MAX_SECTOR: u32 = 0xFFFF_FFFA;
/// The sector id that ends a chain.
const END_OF_CHAIN: u32 = 0xFFFF_FFFE;
/// The FAT sector ids listed in the header itself.
const HEADER_DIFAT: usize = 109;
/// The size of a directory entry.
const ENTRY_BYTES: usize = 128;
/// The size of a sector of the mini stream.
const MINI_SECTOR: usize = 64;

/// Read a little-endian `u16`.
///
/// Inputs: the bytes and the offset. Returns the value, or `None` past the end.
pub(crate) fn u16_at(data: &[u8], at: usize) -> Option<u16> {
    Some(u16::from_le_bytes(data.get(at..at.checked_add(2)?)?.try_into().ok()?))
}

/// Read a little-endian `u32`.
///
/// Inputs: the bytes and the offset. Returns the value, or `None` past the end.
pub(crate) fn u32_at(data: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_le_bytes(data.get(at..at.checked_add(4)?)?.try_into().ok()?))
}

/// The little-endian 16-bit units of the bytes.
///
/// Input: the bytes; an odd last one is left out. Returns the units.
pub(crate) fn units(data: &[u8]) -> impl Iterator<Item = u16> + '_ {
    data.as_chunks::<2>().0.iter().map(|&pair| u16::from_le_bytes(pair))
}

/// The little-endian 32-bit words of the bytes.
///
/// Input: the bytes; a cut-off last word is left out. Returns the words.
fn words(data: &[u8]) -> impl Iterator<Item = u32> + '_ {
    data.as_chunks::<4>().0.iter().map(|&word| u32::from_le_bytes(word))
}

/// One directory entry.
struct Entry {
    /// The entry's name.
    name: String,
    /// 1 for a storage, 2 for a stream, 5 for the root.
    kind: u8,
    /// Left sibling, right sibling and child, as entry numbers.
    links: [u32; 3],
    /// First sector of the content.
    start: u32,
    /// Declared size of the content.
    size: u64,
}

/// An opened compound file.
pub(crate) struct CompoundFile<'a> {
    /// The whole file.
    data: &'a [u8],
    /// Bytes per sector: 512 or 4096.
    sector: usize,
    /// Which sector follows each sector.
    fat: Vec<u32>,
    /// Which mini sector follows each mini sector.
    mini_fat: Vec<u32>,
    /// Streams shorter than this live in the mini stream.
    mini_cutoff: u64,
    /// The content of the mini stream.
    mini_stream: Vec<u8>,
    /// The streams directly under the root storage.
    streams: Vec<Entry>,
}

impl<'a> CompoundFile<'a> {
    /// Open a compound file.
    ///
    /// Inputs: the file bytes. Returns `None` if they are not a compound
    /// file or its tables are broken (cut off, cyclic or out of range).
    pub(crate) fn open(data: &'a [u8]) -> Option<Self> {
        if !data.starts_with(&MAGIC) {
            return None;
        }
        let sector = match u16_at(data, 0x1E)? {
            9 => 512,
            12 => 4096,
            _ => return None, // The format allows only these two sizes.
        };
        let mut file = Self {
            data,
            sector,
            fat: Vec::new(),
            mini_fat: Vec::new(),
            mini_cutoff: u64::from(u32_at(data, 0x38)?),
            mini_stream: Vec::new(),
            streams: Vec::new(),
        };
        file.read_fat()?;
        let directory = file.read_chain(u32_at(data, 0x30)?, u64::MAX)?;
        let raw_entries = directory.as_chunks::<ENTRY_BYTES>().0.iter();
        let entries: Vec<Entry> = raw_entries.filter_map(|raw| entry(raw, sector)).collect();
        let root = entries.first().filter(|root| root.kind == 5)?;
        let first_mini_fat = u32_at(data, 0x3C)?;
        if first_mini_fat <= MAX_SECTOR {
            let bytes = file.read_chain(first_mini_fat, u64::MAX)?;
            file.mini_fat = words(&bytes).collect();
            file.mini_stream = file.read_chain(root.start, root.size)?;
        }
        let streams = root_streams(entries);
        file.streams = streams;
        Some(file)
    }

    /// The most sectors the file can hold, which bounds every chain.
    ///
    /// Returns the count.
    fn max_sectors(&self) -> usize {
        self.data.len() / self.sector + 1
    }

    /// The bytes of one sector; the last one of a file may be cut short.
    ///
    /// Input: the sector id. Returns `None` if it starts past the end.
    fn sector_bytes(&self, id: u32) -> Option<&'a [u8]> {
        let start = usize::try_from(id).ok()?.checked_add(1)?.checked_mul(self.sector)?;
        let end = start.saturating_add(self.sector).min(self.data.len());
        self.data.get(start..end)
    }

    /// Gather the FAT from the sectors the header and the DIFAT chain list.
    ///
    /// Returns `None` if a listed sector is missing.
    fn read_fat(&mut self) -> Option<()> {
        let count = usize::try_from(u32_at(self.data, 0x2C)?).ok()?;
        if count > self.max_sectors() {
            return None;
        }
        let mut ids = Vec::new();
        for index in 0..count.min(HEADER_DIFAT) {
            ids.push(u32_at(self.data, 0x4C + index * 4)?);
        }
        let mut next = u32_at(self.data, 0x44)?;
        let mut visited = 0;
        while ids.len() < count && next <= MAX_SECTOR {
            visited += 1;
            if visited > self.max_sectors() {
                return None;
            }
            let bytes = self.sector_bytes(next)?;
            let listed = self.sector / 4 - 1;
            for index in 0..listed.min(count - ids.len()) {
                ids.push(u32_at(bytes, index * 4)?);
            }
            next = u32_at(bytes, listed * 4)?;
        }
        let mut fat = Vec::new();
        for id in ids {
            // A table no file of this size needs means the same sector is listed again and again.
            if fat.len() > self.max_sectors() + self.sector / 4 {
                return None;
            }
            fat.extend(words(self.sector_bytes(id)?));
        }
        self.fat = fat;
        Some(())
    }

    /// Read the content of a chain of sectors.
    ///
    /// Inputs: the first sector and the most bytes wanted. Returns the bytes,
    /// or `None` if the chain leaves the file or is cyclic.
    fn read_chain(&self, start: u32, limit: u64) -> Option<Vec<u8>> {
        let limit = usize::try_from(limit).unwrap_or(usize::MAX).min(self.data.len());
        follow(&self.fat, start, limit, |id| self.sector_bytes(id))
    }

    /// Read the content of a chain in the mini stream.
    ///
    /// Inputs: the first mini sector and the size. Returns the bytes, or
    /// `None` if the chain leaves the mini stream or is cyclic.
    fn read_mini_chain(&self, start: u32, size: u64) -> Option<Vec<u8>> {
        let limit = usize::try_from(size).unwrap_or(usize::MAX).min(self.mini_stream.len());
        follow(&self.mini_fat, start, limit, |id| {
            let at = usize::try_from(id).ok()?.checked_mul(MINI_SECTOR)?;
            self.mini_stream.get(at..at.saturating_add(MINI_SECTOR).min(self.mini_stream.len()))
        })
    }

    /// The content of a stream directly under the root storage.
    ///
    /// Input: the stream's name (case ignored, as the format does). Returns
    /// its bytes, or `None` if there is no such stream or it is broken.
    pub(crate) fn stream(&self, name: &str) -> Option<Vec<u8>> {
        let entry = self.streams.iter().find(|entry| entry.name.eq_ignore_ascii_case(name))?;
        if entry.size < self.mini_cutoff {
            self.read_mini_chain(entry.start, entry.size)
        } else {
            self.read_chain(entry.start, entry.size)
        }
    }
}

/// Join the sectors of a chain.
///
/// Inputs: the table of what follows what, the first sector, the most bytes
/// wanted and the reader of one sector. Returns the bytes, or `None` if a
/// sector is missing or comes round again.
fn follow<'s>(table: &[u32], start: u32, limit: usize, read: impl Fn(u32) -> Option<&'s [u8]>) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let mut seen = vec![false; table.len()];
    let mut id = start;
    while id != END_OF_CHAIN && out.len() < limit {
        let index = usize::try_from(id).ok()?;
        if id > MAX_SECTOR || std::mem::replace(seen.get_mut(index)?, true) {
            return None;
        }
        out.extend_from_slice(read(id)?);
        id = table[index];
    }
    out.truncate(limit);
    Some(out)
}

/// Read one directory entry.
///
/// Inputs: its 128 bytes and the sector size. Returns `None` for an entry
/// that cannot be read; unused entries are kept so numbers stay right.
fn entry(raw: &[u8], sector: usize) -> Option<Entry> {
    let name_bytes = usize::from(u16_at(raw, 0x40)?).min(0x40).saturating_sub(2);
    let units: Vec<u16> = units(raw.get(..name_bytes)?).collect();
    let mut size = u64::from(u32_at(raw, 0x78)?);
    if sector > 512 {
        // Version 3 files may leave garbage in the upper half.
        size |= u64::from(u32_at(raw, 0x7C)?) << 32;
    }
    Some(Entry {
        name: String::from_utf16_lossy(&units),
        kind: *raw.get(0x42)?,
        links: [u32_at(raw, 0x44)?, u32_at(raw, 0x48)?, u32_at(raw, 0x4C)?],
        start: u32_at(raw, 0x74)?,
        size,
    })
}

/// The streams of the root storage, leaving out those of embedded objects.
///
/// Input: all directory entries, the root first. Returns the root's streams.
fn root_streams(entries: Vec<Entry>) -> Vec<Entry> {
    let mut seen = vec![false; entries.len()];
    let mut pending: Vec<u32> = entries.first().map(|root| root.links[2]).into_iter().collect();
    let mut wanted = vec![false; entries.len()];
    while let Some(id) = pending.pop() {
        let Ok(index) = usize::try_from(id) else { continue };
        let Some(entry) = entries.get(index) else { continue };
        if std::mem::replace(&mut seen[index], true) {
            continue;
        }
        wanted[index] = entry.kind == 2;
        pending.extend([entry.links[0], entry.links[1]]);
    }
    entries.into_iter().zip(wanted).filter_map(|(entry, keep)| keep.then_some(entry)).collect()
}
