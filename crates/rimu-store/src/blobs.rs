//! Content-addressed storage of raw message files.
//!
//! A message is stored once as `messages/ab/cd/<blake3 hex>.eml.zst`, where
//! `ab` and `cd` are the first two bytes of the hash: the raw message,
//! compressed with zstd. The hash is always that of the raw (uncompressed)
//! bytes. Files are written to a temporary name and renamed, so a crash never
//! leaves a partial message under its final name.
//!
//! Stores written before compression hold plain `<hex>.eml` files. Those are
//! still read, and [`BlobStore::compress_plain`] converts them in batches.

use std::fs;
use std::io::{ErrorKind, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use crate::error::{Result, StoreError};

/// BLAKE3 hash of a raw message; its address in the blob store.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct ContentHash(pub [u8; 32]);

impl ContentHash {
    /// Hash raw message bytes.
    ///
    /// Input: the full raw message. Returns its content hash.
    pub fn of(raw: &[u8]) -> Self {
        ContentHash(*blake3::hash(raw).as_bytes())
    }

    /// Lower-case hex form of the hash (64 characters).
    pub fn to_hex(&self) -> String {
        blake3::Hash::from_bytes(self.0).to_hex().to_string()
    }

    /// Rebuild a hash from bytes read from the database.
    ///
    /// Input: the stored blob. Returns the hash, or [`StoreError::Corrupt`]
    /// when the length is not 32 bytes.
    pub fn from_slice(bytes: &[u8]) -> Result<Self> {
        let array: [u8; 32] =
            bytes.try_into().map_err(|_| StoreError::Corrupt(format!("content hash of {} bytes", bytes.len())))?;
        Ok(ContentHash(array))
    }
}

/// zstd level for stored messages: the library's default, a good ratio at
/// several hundred MB/s.
const ZSTD_LEVEL: i32 = 3;

/// Progress of converting plain message files to compressed ones.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct CompressionPass {
    /// Plain files converted by this call.
    pub converted: usize,
    /// Whether plain files may remain (the call stopped at its limit).
    pub more: bool,
}

/// The directory tree holding raw message files.
#[derive(Debug, Clone)]
pub struct BlobStore {
    /// The `messages` directory.
    root: PathBuf,
}

impl BlobStore {
    /// Open (creating if needed) the blob store under `root`.
    ///
    /// Input: the `messages` directory. Returns the store or an I/O error.
    pub fn open(root: &Path) -> Result<Self> {
        fs::create_dir_all(root).map_err(|e| StoreError::io(root, e))?;
        Ok(Self { root: root.to_path_buf() })
    }

    /// Path of the compressed file for `hash`, whether or not it exists.
    pub fn path_of(&self, hash: &ContentHash) -> PathBuf {
        let hex = hash.to_hex();
        self.root.join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml.zst"))
    }

    /// Path of the plain file a store written before compression has for `hash`.
    fn plain_path_of(&self, hash: &ContentHash) -> PathBuf {
        let hex = hash.to_hex();
        self.root.join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml"))
    }

    /// Store a raw message, compressed.
    ///
    /// Input: the raw bytes. Writing is idempotent: if the message is already
    /// stored (compressed or plain) nothing is written. Returns the content
    /// hash of the raw bytes.
    pub fn put(&self, raw: &[u8]) -> Result<ContentHash> {
        let hash = ContentHash::of(raw);
        self.put_hashed(&hash, raw)?;
        Ok(hash)
    }

    /// Store a raw message whose hash is already known, unless its file is
    /// there.
    ///
    /// Inputs: the hash [`BlobStore::put`] returned for the bytes, and the
    /// bytes. A writer calls this again under the store's write lock right
    /// before it commits a row that refers to the file: the file may have
    /// been deleted as unused between [`BlobStore::put`] and that lock.
    /// Returns an I/O error when the file cannot be written.
    pub(crate) fn put_hashed(&self, hash: &ContentHash, raw: &[u8]) -> Result<()> {
        let path = self.path_of(hash);
        if path.exists() || self.plain_path_of(hash).exists() {
            return Ok(());
        }
        write_compressed(&path, hash, raw)
    }

    /// Store a raw message over the file that is there, if any.
    ///
    /// Inputs: the hash of the bytes and the bytes. For a file that is
    /// missing or damaged: the new one is written beside it and renamed into
    /// place. Returns whether there was no file before, or an I/O error when
    /// it cannot be written.
    pub(crate) fn replace(&self, hash: &ContentHash, raw: &[u8]) -> Result<bool> {
        let path = self.path_of(hash);
        let is_new = !path.exists() && !self.plain_path_of(hash).exists();
        write_compressed(&path, hash, raw)?;
        Ok(is_new)
    }

    /// Check that the message directory itself can be read.
    ///
    /// Returns its I/O error when it cannot: a message file that is not
    /// found then says nothing about that message.
    pub(crate) fn check_available(&self) -> Result<()> {
        fs::read_dir(&self.root).map(drop).map_err(|e| StoreError::io(&self.root, e))
    }

    /// Read a raw message.
    ///
    /// Input: its content hash. Returns the raw bytes (decompressed), or an
    /// I/O error when the message is missing or its file is damaged.
    pub fn get(&self, hash: &ContentHash) -> Result<Vec<u8>> {
        let path = self.path_of(hash);
        match read_compressed(&path) {
            Ok(raw) => return Ok(raw),
            Err(e) if e.kind() == ErrorKind::NotFound => {}
            Err(e) => return Err(StoreError::io(path, e)),
        }
        let plain = self.plain_path_of(hash);
        match fs::read(&plain) {
            Ok(raw) => Ok(raw),
            // The conversion pass may have replaced the plain file between
            // the two looks; the compressed one is there then.
            Err(e) if e.kind() == ErrorKind::NotFound => read_compressed(&path).map_err(|e| StoreError::io(path, e)),
            Err(e) => Err(StoreError::io(plain, e)),
        }
    }

    /// Whether a raw message is stored whole.
    ///
    /// Input: its content hash. Reads the file: returns false when it is
    /// missing, cannot be read or has other content.
    pub(crate) fn holds(&self, hash: &ContentHash) -> bool {
        self.get(hash).is_ok_and(|raw| ContentHash::of(&raw) == *hash)
    }

    /// Read the start of a raw message, without decompressing the rest.
    ///
    /// Inputs: its content hash and the most bytes wanted. For a pass that
    /// only needs the header of every stored message. Returns the first
    /// `limit` bytes of the raw message (all of it when it is shorter), or
    /// an I/O error when the message is missing or its file is damaged.
    pub fn get_head(&self, hash: &ContentHash, limit: usize) -> Result<Vec<u8>> {
        let path = self.path_of(hash);
        match read_compressed_head(&path, limit) {
            Ok(head) => return Ok(head),
            Err(e) if e.kind() == ErrorKind::NotFound => {}
            Err(e) => return Err(StoreError::io(path, e)),
        }
        let plain = self.plain_path_of(hash);
        match read_head(fs::File::open(&plain), limit) {
            Ok(head) => Ok(head),
            // As in `get`: the conversion pass may have replaced the plain
            // file between the two looks.
            Err(e) if e.kind() == ErrorKind::NotFound => {
                read_compressed_head(&path, limit).map_err(|e| StoreError::io(path, e))
            }
            Err(e) => Err(StoreError::io(plain, e)),
        }
    }

    /// Delete a raw message in either form; a missing file is not an error.
    ///
    /// Input: its content hash. Returns an I/O error for any other failure.
    pub fn remove(&self, hash: &ContentHash) -> Result<()> {
        for path in [self.path_of(hash), self.plain_path_of(hash)] {
            match fs::remove_file(&path) {
                Ok(()) => {}
                Err(e) if e.kind() == ErrorKind::NotFound => {}
                Err(e) => return Err(StoreError::io(path, e)),
            }
        }
        Ok(())
    }

    /// Convert plain message files to compressed ones.
    ///
    /// Inputs: the most files to convert in this call, and `published`,
    /// called with each converted file's hash once its compressed file is in
    /// place and the plain one is gone. Each plain file is read, checked
    /// against the hash in its name, written compressed under a temporary
    /// name, renamed, and only then deleted, so an interruption at any point
    /// loses nothing. A plain file whose bytes do not match its name is left
    /// alone, and one deleted meanwhile (its message purged) is not an
    /// error. The store's `published` deletes the new file again, under its
    /// write lock, when nothing uses it: a message purged after its plain
    /// file was read would otherwise keep a compressed copy that nothing
    /// refers to. Returns how many were converted and whether more may
    /// remain, or the first error, `published`'s included.
    pub fn compress_plain(
        &self,
        limit: usize,
        published: &dyn Fn(&ContentHash) -> Result<()>,
    ) -> Result<CompressionPass> {
        let mut pass = CompressionPass::default();
        for first in subdirectories(&self.root)? {
            for second in subdirectories(&first)? {
                for entry in fs::read_dir(&second).map_err(|e| StoreError::io(&second, e))? {
                    let plain = entry.map_err(|e| StoreError::io(&second, e))?.path();
                    let Some(hash) = plain_file_hash(&plain) else {
                        continue;
                    };
                    if pass.converted == limit {
                        pass.more = true;
                        return Ok(pass);
                    }
                    let raw = match fs::read(&plain) {
                        Ok(raw) => raw,
                        Err(e) if e.kind() == ErrorKind::NotFound => continue,
                        Err(e) => return Err(StoreError::io(&plain, e)),
                    };
                    if ContentHash::of(&raw) != hash {
                        continue;
                    }
                    let compressed = self.path_of(&hash);
                    if !compressed.exists() {
                        write_compressed(&compressed, &hash, &raw)?;
                    }
                    match fs::remove_file(&plain) {
                        Ok(()) => {}
                        Err(e) if e.kind() == ErrorKind::NotFound => {}
                        Err(e) => return Err(StoreError::io(&plain, e)),
                    }
                    published(&hash)?;
                    pass.converted += 1;
                }
            }
        }
        Ok(pass)
    }
}

impl BlobStore {
    /// The hashes of every message file, from the files' names.
    ///
    /// Walks all directories; for a database made anew, which does not know
    /// them. Returns each hash once, or the first error of listing.
    pub(crate) fn stored_hashes(&self) -> Result<Vec<ContentHash>> {
        let mut found = std::collections::HashSet::new();
        for first in subdirectories(&self.root)? {
            for second in subdirectories(&first)? {
                for entry in fs::read_dir(&second).map_err(|e| StoreError::io(&second, e))? {
                    let path = entry.map_err(|e| StoreError::io(&second, e))?.path();
                    // A compressed file has `.zst` after the name of a plain one.
                    let is_compressed = path.extension().is_some_and(|e| e == "zst");
                    let plain = if is_compressed { path.with_extension("") } else { path };
                    found.extend(plain_file_hash(&plain));
                }
            }
        }
        Ok(found.into_iter().collect())
    }
}

/// Compress `raw` and write it to `path` through a temporary file.
///
/// Inputs: the final path, the content hash (names the temporary file) and
/// the raw bytes. The file is synced before it is renamed into place.
fn write_compressed(path: &Path, hash: &ContentHash, raw: &[u8]) -> Result<()> {
    let dir = path.parent().expect("blob path has a parent");
    fs::create_dir_all(dir).map_err(|e| StoreError::io(dir, e))?;
    // Two threads may write the same bytes at once (one of them under the
    // write lock, see `put_hashed`): each gets its own temporary file.
    static WRITES: AtomicU64 = AtomicU64::new(0);
    let tmp =
        dir.join(format!(".{}.{}.{}.tmp", hash.to_hex(), std::process::id(), WRITES.fetch_add(1, Ordering::Relaxed)));
    let write = || -> std::io::Result<()> {
        let compressed = zstd::encode_all(raw, ZSTD_LEVEL)?;
        let mut file = fs::File::create(&tmp)?;
        file.write_all(&compressed)?;
        file.sync_all()?;
        fs::rename(&tmp, path)
    };
    write().map_err(|e| {
        let _ = fs::remove_file(&tmp);
        StoreError::io(path, e)
    })
}

/// Read and decompress a compressed message file.
fn read_compressed(path: &Path) -> std::io::Result<Vec<u8>> {
    zstd::decode_all(fs::File::open(path)?)
}

/// Read at most `limit` bytes from a file that may have failed to open.
///
/// Inputs: the result of opening the file and the most bytes to read.
/// Returns the bytes read, or the error of opening or reading.
fn read_head(file: std::io::Result<fs::File>, limit: usize) -> std::io::Result<Vec<u8>> {
    let mut head = Vec::new();
    file?.take(limit as u64).read_to_end(&mut head)?;
    Ok(head)
}

/// Decompress the first bytes of a compressed message file.
///
/// Inputs: the file and the most decompressed bytes wanted. The rest of
/// the file is not read. Returns the bytes, or the error of opening,
/// reading or decompressing.
fn read_compressed_head(path: &Path, limit: usize) -> std::io::Result<Vec<u8>> {
    let mut head = Vec::new();
    zstd::Decoder::new(fs::File::open(path)?)?.take(limit as u64).read_to_end(&mut head)?;
    Ok(head)
}

/// The directories directly inside `dir`, sorted by name.
fn subdirectories(dir: &Path) -> Result<Vec<PathBuf>> {
    let mut found = Vec::new();
    for entry in fs::read_dir(dir).map_err(|e| StoreError::io(dir, e))? {
        let path = entry.map_err(|e| StoreError::io(dir, e))?.path();
        if path.is_dir() {
            found.push(path);
        }
    }
    found.sort();
    Ok(found)
}

/// The hash a plain message file is named after: `<64 hex digits>.eml`.
///
/// Input: a path. Returns `None` for anything else (compressed files,
/// temporary files, strangers).
fn plain_file_hash(path: &Path) -> Option<ContentHash> {
    let name = path.file_name()?.to_str()?;
    let hex = name.strip_suffix(".eml")?;
    let hash = blake3::Hash::from_hex(hex).ok()?;
    Some(ContentHash(*hash.as_bytes()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn put_get_remove_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let blobs = BlobStore::open(&dir.path().join("messages")).unwrap();
        let hash = blobs.put(b"Subject: hi\r\n\r\nbody").unwrap();
        assert_eq!(hash, ContentHash::of(b"Subject: hi\r\n\r\nbody"));
        assert_eq!(blobs.put(b"Subject: hi\r\n\r\nbody").unwrap(), hash, "second put is a no-op");
        assert_eq!(blobs.get(&hash).unwrap(), b"Subject: hi\r\n\r\nbody");

        let path = blobs.path_of(&hash);
        let hex = hash.to_hex();
        assert!(path.ends_with(format!("{}/{}/{hex}.eml.zst", &hex[0..2], &hex[2..4])));
        assert_eq!(zstd::decode_all(fs::File::open(&path).unwrap()).unwrap(), b"Subject: hi\r\n\r\nbody");
        let siblings: Vec<_> = fs::read_dir(path.parent().unwrap()).unwrap().collect();
        assert_eq!(siblings.len(), 1, "no temp file left behind");

        blobs.remove(&hash).unwrap();
        blobs.remove(&hash).unwrap();
        assert!(matches!(blobs.get(&hash), Err(StoreError::Io { .. })));
    }

    #[test]
    fn the_start_of_a_message_is_read_in_either_form() {
        let dir = tempfile::tempdir().unwrap();
        let blobs = BlobStore::open(&dir.path().join("messages")).unwrap();
        let raw = format!("Subject: hi\r\n\r\n{}", "text ".repeat(100_000)).into_bytes();
        let hash = blobs.put(&raw).unwrap();
        assert_eq!(blobs.get_head(&hash, 15).unwrap(), b"Subject: hi\r\n\r\n");
        assert_eq!(blobs.get_head(&hash, raw.len() + 10).unwrap(), raw);
        let plain_hash = ContentHash::of(b"Subject: plain\r\n\r\nbody");
        let plain = blobs.plain_path_of(&plain_hash);
        fs::create_dir_all(plain.parent().unwrap()).unwrap();
        fs::write(&plain, b"Subject: plain\r\n\r\nbody").unwrap();
        assert_eq!(blobs.get_head(&plain_hash, 7).unwrap(), b"Subject");
        assert!(matches!(blobs.get_head(&ContentHash::of(b"missing"), 7), Err(StoreError::Io { .. })));
    }

    #[test]
    fn plain_files_are_read_and_converted_in_batches() {
        let dir = tempfile::tempdir().unwrap();
        let blobs = BlobStore::open(&dir.path().join("messages")).unwrap();
        let bodies: Vec<Vec<u8>> =
            (0..5).map(|i| format!("Subject: {i}\r\n\r\n{}", "text ".repeat(200)).into_bytes()).collect();
        let hashes: Vec<ContentHash> = bodies.iter().map(|body| ContentHash::of(body)).collect();
        for (body, hash) in bodies.iter().zip(&hashes) {
            let plain = blobs.plain_path_of(hash);
            fs::create_dir_all(plain.parent().unwrap()).unwrap();
            fs::write(&plain, body).unwrap();
        }
        // A stranger and a plain file with the wrong content are left alone.
        let odd = blobs.plain_path_of(&ContentHash::of(b"other"));
        fs::create_dir_all(odd.parent().unwrap()).unwrap();
        fs::write(&odd, b"not what the name says").unwrap();
        fs::write(odd.with_file_name("notes.txt"), b"x").unwrap();

        assert_eq!(blobs.get(&hashes[0]).unwrap(), bodies[0], "plain files are readable");
        assert_eq!(blobs.put(&bodies[0]).unwrap(), hashes[0]);
        assert!(!blobs.path_of(&hashes[0]).exists(), "a stored plain message is not written again");

        assert_eq!(blobs.compress_plain(2, &|_| Ok(())).unwrap(), CompressionPass { converted: 2, more: true });
        assert_eq!(blobs.compress_plain(10, &|_| Ok(())).unwrap(), CompressionPass { converted: 3, more: false });
        assert_eq!(blobs.compress_plain(10, &|_| Ok(())).unwrap(), CompressionPass { converted: 0, more: false });
        for (body, hash) in bodies.iter().zip(&hashes) {
            assert!(!blobs.plain_path_of(hash).exists() && blobs.path_of(hash).exists());
            assert_eq!(&blobs.get(hash).unwrap(), body);
            assert!(fs::metadata(blobs.path_of(hash)).unwrap().len() < body.len() as u64);
        }
        assert!(odd.exists() && odd.with_file_name("notes.txt").exists());

        // Both forms present (an interrupted pass): the pass finishes the job.
        fs::write(blobs.plain_path_of(&hashes[1]), &bodies[1]).unwrap();
        assert_eq!(blobs.compress_plain(10, &|_| Ok(())).unwrap().converted, 1);
        assert!(!blobs.plain_path_of(&hashes[1]).exists());
        blobs.remove(&hashes[1]).unwrap();
        assert!(blobs.get(&hashes[1]).is_err());
    }

    #[test]
    fn hash_round_trips_through_bytes() {
        let hash = ContentHash::of(b"x");
        assert_eq!(ContentHash::from_slice(&hash.0).unwrap(), hash);
        assert!(matches!(ContentHash::from_slice(&[1, 2, 3]), Err(StoreError::Corrupt(_))));
    }
}
