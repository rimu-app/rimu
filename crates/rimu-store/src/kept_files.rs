//! Raw message files left on this Mac when the database was made anew.
//!
//! Recovery starts a new, empty database while the files of the messages
//! are still there. They are listed in `kept_file` by what a server can say
//! about a message without sending it: its size and its `Message-ID`. Sync
//! asks for both, takes a message that fits from its file and downloads the
//! rest. See "Backup and recovery" in `docs/architecture.md`.

use rusqlite::{params, Connection};

use crate::blobs::ContentHash;
use crate::db::Store;
use crate::error::Result;
use crate::types::AccountId;

/// How long files wait for sync to take them: 60 days. After that the mail
/// is gone from the server, and a file no message uses is deleted.
const KEPT_FOR: i64 = 60 * 24 * 60 * 60;
/// Files looked at per write transaction while leftovers are deleted.
const CLEANUP_BATCH: usize = 200;

/// A raw message file on this Mac that no row refers to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct KeptFile {
    /// Its content hash.
    pub hash: ContentHash,
    /// The account it belongs to, when known.
    pub account: Option<AccountId>,
    /// Its `Message-ID` as the store keeps ids; empty when it has none.
    pub message_id: String,
    /// Its size in bytes.
    pub size: u64,
}

/// List kept files in a database.
///
/// Inputs: the connection, the files and the time to note, Unix seconds.
/// Accounts the database does not have are left open. A file listed already
/// stays as it is.
pub(crate) fn list_kept_files(
    conn: &Connection,
    files: &mut dyn Iterator<Item = KeptFile>,
    now: i64,
) -> Result<()> {
    let mut insert = conn.prepare(
        "INSERT OR IGNORE INTO kept_file (content_hash, account_id, message_id, size, added_at)
         VALUES (?1, (SELECT id FROM account WHERE id = ?2), ?3, ?4, ?5)",
    )?;
    for file in files {
        insert.execute(params![
            &file.hash.0[..],
            file.account.map(|account| account.0),
            file.message_id,
            file.size as i64,
            now
        ])?;
    }
    Ok(())
}

/// The `Message-ID` in a raw message's header.
///
/// Input: the message, or its start. Returns the id without angle brackets,
/// as the server's `ENVELOPE` gives it once trimmed; empty when there is
/// none.
pub(crate) fn header_message_id(raw: &[u8]) -> String {
    let mut found: Option<Vec<u8>> = None;
    for line in raw.split(|byte| *byte == b'\n') {
        let line = line.strip_suffix(b"\r").unwrap_or(line);
        if line.is_empty() {
            break;
        }
        let continued = line[0] == b' ' || line[0] == b'\t';
        match (&mut found, continued) {
            (Some(value), true) => value.extend_from_slice(line),
            (Some(_), false) => break,
            (None, _) => {
                const NAME: &[u8] = b"message-id:";
                if line.len() >= NAME.len() && line[..NAME.len()].eq_ignore_ascii_case(NAME) {
                    found = Some(line[NAME.len()..].to_vec());
                }
            }
        }
    }
    let value = found.unwrap_or_default();
    bare_message_id(&String::from_utf8_lossy(&value)).to_string()
}

/// A `Message-ID` without spaces around it and without angle brackets.
fn bare_message_id(id: &str) -> &str {
    id.trim().trim_start_matches('<').trim_end_matches('>').trim()
}

impl Store {
    /// The sizes of the kept files an account may take.
    ///
    /// Input: the account. Returns each size once; empty when there are no
    /// kept files, which is so except after a recovery.
    pub fn kept_file_sizes(&self, account: AccountId) -> Result<std::collections::HashSet<u64>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT DISTINCT size FROM kept_file WHERE account_id = ?1 OR account_id IS NULL",
            )?;
            let sizes = stmt.query_map([account.0], |row| row.get::<_, i64>(0))?;
            Ok(sizes.map(|size| size.map(|size| size as u64)).collect::<rusqlite::Result<_>>()?)
        })
    }

    /// The raw bytes of a message that is still on this Mac.
    ///
    /// Inputs: the account, the message's size in bytes and its
    /// `Message-ID` as the server gives it (angle brackets do not matter).
    /// Returns the bytes when exactly one kept file fits and it is whole;
    /// `None` when there is none, when the message has no `Message-ID`, or
    /// when several fit and nothing tells which it is.
    pub fn kept_message(&self, account: AccountId, size: u64, message_id: &str) -> Result<Option<Vec<u8>>> {
        let message_id = bare_message_id(message_id);
        if message_id.is_empty() {
            return Ok(None);
        }
        let hashes = self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT content_hash FROM kept_file
                 WHERE size = ?2 AND message_id = ?3 AND (account_id = ?1 OR account_id IS NULL) LIMIT 2",
            )?;
            let rows = stmt.query_map(params![account.0, size as i64, message_id], |row| row.get::<_, Vec<u8>>(0))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })?;
        let [hash] = hashes.as_slice() else { return Ok(None) };
        let hash = ContentHash::from_slice(hash)?;
        // A missing or damaged file is no error here: it is downloaded.
        Ok(self.blobs.get(&hash).ok().filter(|raw| ContentHash::of(raw) == hash))
    }

    /// Delete kept files that no sync took in 60 days.
    ///
    /// Input: the current time, Unix seconds. A file a message uses by now
    /// stays; only its entry in the list goes. Returns how many entries went.
    pub fn drop_stale_kept_files(&self, now: i64) -> Result<usize> {
        let mut dropped = 0;
        loop {
            let hashes: Vec<Vec<u8>> = self.write(|tx| {
                let mut stmt = tx.prepare_cached(
                    "DELETE FROM kept_file WHERE content_hash IN
                         (SELECT content_hash FROM kept_file WHERE added_at < ?1 LIMIT ?2)
                     RETURNING content_hash",
                )?;
                let rows = stmt.query_map(params![now - KEPT_FOR, CLEANUP_BATCH as i64], |row| row.get(0))?;
                Ok(rows.collect::<rusqlite::Result<_>>()?)
            })?;
            if hashes.is_empty() {
                return Ok(dropped);
            }
            dropped += hashes.len();
            for hash in &hashes {
                self.discard_stored_hash(hash);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_message_id_is_read_from_the_header_only() {
        for (raw, id) in [
            (&b"From: a@x\r\nMessage-ID: <one@x>\r\n\r\nbody"[..], "one@x"),
            (b"message-id:\r\n <two@x>\r\nSubject: s\r\n\r\n", "two@x"),
            (b"Subject: s\n\nMessage-ID: <body@x>\n", ""),
            (b"MESSAGE-ID: three@x", "three@x"),
            (b"", ""),
        ] {
            assert_eq!(header_message_id(raw), id);
        }
    }

    /// Only a file that is certainly the message is handed out.
    #[test]
    fn a_kept_file_is_found_by_size_and_id_for_its_account() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let mine = store.add_account("me@example.com", "Me").unwrap();
        let other = store.add_account("other@example.com", "Me").unwrap();
        let raw = |text: &str| format!("Message-ID: <a@x>\r\n\r\n{text}").into_bytes();
        let keep = |account: Option<AccountId>, raw: &[u8]| {
            let hash = store.blobs.put(raw).unwrap();
            let file = KeptFile { hash, account, message_id: header_message_id(raw), size: raw.len() as u64 };
            store.write(|tx| list_kept_files(tx, &mut std::iter::once(file), 100)).unwrap();
            hash
        };
        let first = raw("one");
        let size = first.len() as u64;
        let hash = keep(Some(mine), &first);
        assert_eq!(store.kept_file_sizes(mine).unwrap().into_iter().collect::<Vec<_>>(), [size]);
        assert!(store.kept_file_sizes(other).unwrap().is_empty());
        assert_eq!(store.kept_message(mine, size, "<a@x>").unwrap().unwrap(), first);
        assert_eq!(store.kept_message(mine, size, "").unwrap(), None);
        assert_eq!(store.kept_message(mine, size + 1, "<a@x>").unwrap(), None);
        assert_eq!(store.kept_message(other, size, "<a@x>").unwrap(), None);
        // Two of the same size and id: neither is taken.
        keep(None, &raw("two"));
        assert_eq!(store.kept_message(mine, size, "<a@x>").unwrap(), None);
        // Leftovers go in the end, with their files.
        assert_eq!(store.drop_stale_kept_files(100 + KEPT_FOR).unwrap(), 0);
        assert_eq!(store.drop_stale_kept_files(101 + KEPT_FOR).unwrap(), 2);
        assert!(store.blobs.get(&hash).is_err());
    }
}
