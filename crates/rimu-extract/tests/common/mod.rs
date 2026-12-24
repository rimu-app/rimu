//! Fixtures shared by the extractor tests, all built in memory.

#![allow(dead_code)] // Each test binary uses its own part of these.

use std::io::Write;

/// Bytes per sector of the compound files built here.
const SECTOR: usize = 512;
/// Streams shorter than this go into the mini stream.
const CUTOFF: usize = 4096;
/// The chain end and the FAT sector markers.
const END: u32 = 0xFFFF_FFFE;
const FAT_SECTOR: u32 = 0xFFFF_FFFD;
const NONE: u32 = 0xFFFF_FFFF;

/// Append `bytes` to the sectors of a file and chain them in the FAT.
///
/// Inputs: the sector area, the table, the content and the sector size.
/// Returns the first sector, or the end marker for no content.
fn chain(area: &mut Vec<u8>, fat: &mut Vec<u32>, bytes: &[u8], size: usize) -> u32 {
    if bytes.is_empty() {
        return END;
    }
    let first = fat.len() as u32;
    let count = bytes.len().div_ceil(size);
    for index in 0..count {
        fat.push(if index + 1 == count { END } else { first + index as u32 + 1 });
    }
    area.extend_from_slice(bytes);
    area.resize(fat.len() * size, 0);
    first
}

/// One 128-byte directory entry.
fn entry(name: &str, kind: u8, right: u32, child: u32, start: u32, size: usize) -> Vec<u8> {
    let mut raw: Vec<u8> = name.encode_utf16().flat_map(u16::to_le_bytes).collect();
    raw.resize(64, 0);
    raw.extend_from_slice(&(name.encode_utf16().count() as u16 * 2 + 2).to_le_bytes());
    raw.extend_from_slice(&[kind, 1]);
    for link in [NONE, right, child] {
        raw.extend_from_slice(&link.to_le_bytes());
    }
    raw.resize(116, 0);
    raw.extend_from_slice(&start.to_le_bytes());
    raw.extend_from_slice(&(size as u64).to_le_bytes());
    raw
}

/// Build a compound file holding `streams` under its root.
pub fn compound_file(streams: &[(&str, &[u8])]) -> Vec<u8> {
    let mut area = Vec::new();
    let mut fat = Vec::new();
    let mut mini = Vec::new();
    let mut mini_fat = Vec::new();
    let mut entries = Vec::new();
    for (index, (name, content)) in streams.iter().enumerate() {
        let start = if content.len() < CUTOFF {
            chain(&mut mini, &mut mini_fat, content, 64)
        } else {
            chain(&mut area, &mut fat, content, SECTOR)
        };
        let right = if index + 1 < streams.len() { index as u32 + 2 } else { NONE };
        entries.extend(entry(name, 2, right, NONE, start, content.len()));
    }
    let mini_start = chain(&mut area, &mut fat, &mini, SECTOR);
    let mini_fat_bytes: Vec<u8> = mini_fat.iter().flat_map(|id: &u32| id.to_le_bytes()).collect();
    let mini_fat_start = chain(&mut area, &mut fat, &mini_fat_bytes, SECTOR);
    let child = if streams.is_empty() { NONE } else { 1 };
    let mut directory = entry("Root Entry", 5, NONE, child, mini_start, mini.len());
    directory.extend(entries);
    let directory_start = chain(&mut area, &mut fat, &directory, SECTOR);
    let mut fat_sectors = 1;
    while (fat.len() + fat_sectors).div_ceil(SECTOR / 4) > fat_sectors {
        fat_sectors += 1;
    }
    assert!(fat_sectors <= 109);
    let fat_start = fat.len() as u32;
    fat.extend(std::iter::repeat_n(FAT_SECTOR, fat_sectors));
    fat.resize(fat_sectors * SECTOR / 4, NONE);
    area.extend(fat.iter().flat_map(|id| id.to_le_bytes()));

    let mut header = vec![0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    header.resize(0x18, 0);
    for half in [0x3E_u16, 3, 0xFFFE, 9, 6] {
        header.extend_from_slice(&half.to_le_bytes());
    }
    header.resize(0x2C, 0);
    let words = [fat_sectors as u32, directory_start, 0, CUTOFF as u32, mini_fat_start, 1, END, 0];
    for word in words {
        header.extend_from_slice(&word.to_le_bytes());
    }
    for index in 0..109 {
        let id = if index < fat_sectors { fat_start + index as u32 } else { NONE };
        header.extend_from_slice(&id.to_le_bytes());
    }
    header.extend(area);
    header
}

/// The 16-bit little-endian bytes of a text.
pub fn utf16(text: &str) -> Vec<u8> {
    text.encode_utf16().flat_map(u16::to_le_bytes).collect()
}

/// Build a zip archive in memory from `(name, content)` pairs.
pub fn zip_of(entries: &[(&str, &[u8])]) -> Vec<u8> {
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut zw = zip::ZipWriter::new(&mut buf);
        let opts = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        for (name, content) in entries {
            zw.start_file(*name, opts).unwrap();
            zw.write_all(content).unwrap();
        }
        zw.finish().unwrap();
    }
    buf.into_inner()
}
