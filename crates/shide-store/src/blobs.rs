//! Content-addressed storage of raw message files.
//!
//! A message is stored once as `messages/ab/cd/<blake3 hex>.eml`, where `ab`
//! and `cd` are the first two bytes of the hash. Files are written to a
//! temporary name and renamed, so a crash never leaves a partial message under
//! its final name.

use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};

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

    /// Path of the file for `hash`, whether or not it exists.
    pub fn path_of(&self, hash: &ContentHash) -> PathBuf {
        let hex = hash.to_hex();
        self.root.join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml"))
    }

    /// Store a raw message.
    ///
    /// Input: the raw bytes. Writing is idempotent: if the file already
    /// exists nothing is written. Returns the content hash.
    pub fn put(&self, raw: &[u8]) -> Result<ContentHash> {
        let hash = ContentHash::of(raw);
        let path = self.path_of(&hash);
        if path.exists() {
            return Ok(hash);
        }
        let dir = path.parent().expect("blob path has a parent");
        fs::create_dir_all(dir).map_err(|e| StoreError::io(dir, e))?;
        let tmp = dir.join(format!(".{}.{}.tmp", hash.to_hex(), std::process::id()));
        let write = || -> std::io::Result<()> {
            let mut file = fs::File::create(&tmp)?;
            file.write_all(raw)?;
            file.sync_all()?;
            fs::rename(&tmp, &path)
        };
        write().map_err(|e| {
            let _ = fs::remove_file(&tmp);
            StoreError::io(&path, e)
        })?;
        Ok(hash)
    }

    /// Read a raw message.
    ///
    /// Input: its content hash. Returns the bytes, or an I/O error when the
    /// file is missing.
    pub fn get(&self, hash: &ContentHash) -> Result<Vec<u8>> {
        let path = self.path_of(hash);
        fs::read(&path).map_err(|e| StoreError::io(path, e))
    }

    /// Delete a raw message; a missing file is not an error.
    ///
    /// Input: its content hash. Returns an I/O error for any other failure.
    pub fn remove(&self, hash: &ContentHash) -> Result<()> {
        let path = self.path_of(hash);
        match fs::remove_file(&path) {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(StoreError::io(path, e)),
        }
    }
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
        assert!(path.ends_with(format!("{}/{}/{hex}.eml", &hex[0..2], &hex[2..4])));
        let siblings: Vec<_> = fs::read_dir(path.parent().unwrap()).unwrap().collect();
        assert_eq!(siblings.len(), 1, "no temp file left behind");

        blobs.remove(&hash).unwrap();
        blobs.remove(&hash).unwrap();
        assert!(matches!(blobs.get(&hash), Err(StoreError::Io { .. })));
    }

    #[test]
    fn hash_round_trips_through_bytes() {
        let hash = ContentHash::of(b"x");
        assert_eq!(ContentHash::from_slice(&hash.0).unwrap(), hash);
        assert!(matches!(ContentHash::from_slice(&[1, 2, 3]), Err(StoreError::Corrupt(_))));
    }
}
