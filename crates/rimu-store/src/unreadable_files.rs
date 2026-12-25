//! Message files that are missing or damaged, and getting them back.
//!
//! The keyword index is built from the raw message files. A file that is
//! gone, or no longer holds the message it is named after, is noted here
//! when the index queue or a mail rule comes to it ([`Store::message_file`]). The queue
//! then leaves the message out ([`Store::unindexed`]) and goes on with the
//! others, and the next sync downloads the message again from any copy the
//! server has ([`Store::copies_to_download_again`]). The download is stored
//! as usual: the bytes are the same, so it is the same message with the same
//! copies, and only its file is written again. No row is deleted for it, and
//! nothing changes on the server.
//!
//! A message with no copy on the server (one filed here after sending) has
//! nowhere to come from: it is left out of the index and its file is left
//! alone. The same goes for one whose file is unreadable again after it was
//! downloaded, or that the server did not send when asked, so a failing disk
//! or an odd server does not make every sync fetch it anew.
//!
//! The notes are kept in memory. After a restart each such message is simply
//! waiting for the index again, and is tried once more.

use std::collections::HashMap;
use std::io::ErrorKind;

use rimu_model::DocId;
use rusqlite::{params, OptionalExtension};

use crate::blobs::ContentHash;
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::types::MailboxId;

/// The system's error number for a read the disk could not do (`EIO`, the
/// same on macOS and Linux).
const READ_FAILED: i32 = 5;

/// What is known of a message file that could not be read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FileState {
    /// To be downloaded again by the next sync.
    Wanted,
    /// Written again from a download; not read since.
    Restored,
    /// Unreadable again after it was written again, or not sent by the
    /// server when asked for: left as it is until the store is next opened.
    GivenUp,
}

/// The message files found unreadable since the store was opened, by the
/// hash of the message they should hold.
#[derive(Debug, Default)]
pub(crate) struct UnreadableFiles(HashMap<ContentHash, FileState>);

impl UnreadableFiles {
    /// Note that a file could not be read. Input: its content hash.
    fn note(&mut self, hash: ContentHash) {
        let next = match self.0.get(&hash) {
            None | Some(FileState::Wanted) => FileState::Wanted,
            Some(FileState::Restored | FileState::GivenUp) => FileState::GivenUp,
        };
        self.0.insert(hash, next);
    }

    /// Whether a file is known to be unreadable now. Input: its content hash.
    fn is_unreadable(&self, hash: &ContentHash) -> bool {
        match self.0.get(hash) {
            Some(FileState::Wanted | FileState::GivenUp) => true,
            Some(FileState::Restored) | None => false,
        }
    }

    /// Stop asking for a file that is still wanted. Input: its content hash.
    fn give_up_if_wanted(&mut self, hash: ContentHash) {
        match self.0.get(&hash) {
            Some(FileState::Wanted) => {
                self.0.insert(hash, FileState::GivenUp);
            }
            Some(FileState::Restored | FileState::GivenUp) | None => {}
        }
    }

    /// The hashes of the files a sync should download again.
    fn wanted(&self) -> Vec<ContentHash> {
        self.0.iter().filter(|(_, state)| **state == FileState::Wanted).map(|(hash, _)| *hash).collect()
    }
}

/// The raw bytes of a stored message, or why there are none.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MessageFile {
    /// The message as it was downloaded.
    Read(Vec<u8>),
    /// The message is no longer stored (it was purged).
    Purged,
    /// The message is stored, but its file is missing or damaged.
    Unreadable,
}

impl Store {
    /// Read a message's file, noting one that is missing or damaged.
    ///
    /// Input: the message id. A file counts as damaged when it cannot be
    /// decompressed, holds other bytes than its name says, or when the
    /// system cannot read this one file. Any other failure (of the database,
    /// of the message directory as a whole, too many open files) says
    /// nothing about the message and is returned as an error.
    pub fn message_file(&self, doc_id: DocId) -> Result<MessageFile> {
        let mut failed: Option<ContentHash> = None;
        loop {
            let Some(hash) = self.content_hash(doc_id)? else {
                return Ok(MessageFile::Purged);
            };
            if failed == Some(hash) {
                // Read once more with the notes locked, so a download that
                // is writing the file just now is not taken for a bad one.
                let mut files = self.unreadable_files();
                return match self.read_verified(&hash)? {
                    Ok(raw) => Ok(MessageFile::Read(raw)),
                    Err(reason) => {
                        tracing::warn!(
                            id = doc_id,
                            file = hash.to_hex(),
                            reason,
                            "a message file is missing or damaged"
                        );
                        files.note(hash);
                        Ok(MessageFile::Unreadable)
                    }
                };
            }
            if let Ok(raw) = self.read_verified(&hash)? {
                return Ok(MessageFile::Read(raw));
            }
            // The message may have been purged, or given another file (a
            // server copy taking over sent mail), since its hash was read:
            // look again before the file is held against it.
            failed = Some(hash);
        }
    }

    /// Read a message file and check that it holds what its name says.
    ///
    /// Input: the content hash. Returns the bytes, or in the inner result
    /// what is wrong with the file; an outer error is trouble that is not
    /// this file's.
    fn read_verified(&self, hash: &ContentHash) -> Result<std::result::Result<Vec<u8>, String>> {
        let reason = match self.blobs.get(hash) {
            Ok(raw) if ContentHash::of(&raw) == *hash => return Ok(Ok(raw)),
            Ok(_) => "it holds other bytes than its name says".to_string(),
            Err(error) if is_damage(&error) => error.to_string(),
            Err(error) => return Err(error),
        };
        self.blobs.check_available()?;
        Ok(Err(reason))
    }

    /// The copies in a mailbox to download again because the file of their
    /// message is missing or damaged.
    ///
    /// Input: the mailbox. Returns the UIDs of copies the server has
    /// confirmed; sync fetches them although they are stored. Empty when
    /// every file could be read, which costs no query.
    pub fn copies_to_download_again(&self, mailbox: MailboxId) -> Result<Vec<u32>> {
        let wanted = self.unreadable_files().wanted();
        if wanted.is_empty() {
            return Ok(Vec::new());
        }
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT mm.uid FROM mailbox b
                 CROSS JOIN message m ON m.account_id = b.account_id AND m.content_hash = ?2
                 CROSS JOIN mailbox_message mm ON mm.message_id = m.id
                 WHERE b.id = ?1 AND mm.mailbox_id = b.id AND mm.uid > 0",
            )?;
            let mut uids = Vec::new();
            for hash in &wanted {
                let rows = stmt.query_map(params![mailbox.0, &hash.0[..]], |row| row.get::<_, u32>(0))?;
                for uid in rows {
                    uids.push(uid?);
                }
            }
            Ok(uids)
        })
    }

    /// Note that the server was asked for copies again and has answered.
    ///
    /// Inputs: the mailbox and the UIDs asked for, from
    /// [`Store::copies_to_download_again`]. A message whose file is still
    /// wanted then (the server sent nothing for it, or something else) is
    /// given up, so it is not asked for in every sync.
    pub fn downloaded_again(&self, mailbox: MailboxId, uids: &[u32]) -> Result<()> {
        for &uid in uids {
            let stored: Option<Vec<u8>> = self.read(|conn| {
                Ok(conn
                    .query_row(
                        "SELECT m.content_hash FROM mailbox_message mm JOIN message m ON m.id = mm.message_id
                         WHERE mm.mailbox_id = ?1 AND mm.uid = ?2",
                        params![mailbox.0, uid],
                        |row| row.get(0),
                    )
                    .optional()?)
            })?;
            let Some(hash) = stored.map(|bytes| ContentHash::from_slice(&bytes)).transpose()? else { continue };
            self.unreadable_files().give_up_if_wanted(hash);
        }
        Ok(())
    }

    /// Store the file of a downloaded message, over an unreadable one.
    ///
    /// Input: the raw bytes. A file noted as unreadable is replaced (in one
    /// step, so it is never half written), and the message can be indexed
    /// again; otherwise a file that is there is kept. Returns the content
    /// hash, or an I/O error.
    pub(crate) fn store_message_file(&self, raw: &[u8]) -> Result<ContentHash> {
        let hash = ContentHash::of(raw);
        let mut files = self.unreadable_files();
        if !files.is_unreadable(&hash) {
            drop(files);
            self.blobs.put_hashed(&hash, raw)?;
            return Ok(hash);
        }
        self.blobs.replace(&hash, raw)?;
        files.0.insert(hash, FileState::Restored);
        tracing::info!(file = hash.to_hex(), "an unreadable message file was written again");
        Ok(hash)
    }

    /// Whether a message's file is known to be missing or damaged.
    ///
    /// Input: the content hash as stored in its row. Returns false for a
    /// value that is not a hash; reading the message then reports it.
    pub(crate) fn is_file_unreadable(&self, hash: &[u8]) -> bool {
        ContentHash::from_slice(hash).is_ok_and(|hash| self.unreadable_files().is_unreadable(&hash))
    }

    /// The content hash of a message; `None` for an unknown id.
    fn content_hash(&self, doc_id: DocId) -> Result<Option<ContentHash>> {
        let stored: Option<Vec<u8>> = self.read(|conn| {
            Ok(conn
                .query_row("SELECT content_hash FROM message WHERE id = ?1", [doc_id as i64], |row| row.get(0))
                .optional()?)
        })?;
        stored.map(|bytes| ContentHash::from_slice(&bytes)).transpose()
    }

    /// The notes on unreadable files, locked.
    fn unreadable_files(&self) -> std::sync::MutexGuard<'_, UnreadableFiles> {
        self.unreadable.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// Whether reading a message file failed because of that file.
///
/// Input: the error of [`crate::blobs::BlobStore::get`]. Returns true when
/// the file is missing, may not be read, lies on a bad spot of the disk, or
/// does not decompress (an error that did not come from the system). The
/// system has many other errors, and new ones may come: all of them count as
/// trouble with the machine, not with the message.
fn is_damage(error: &StoreError) -> bool {
    match error {
        StoreError::Io { source, .. } => match (source.kind(), source.raw_os_error()) {
            (ErrorKind::NotFound | ErrorKind::PermissionDenied, _) => true,
            (_, None) => true,
            (_, Some(code)) => code == READ_FAILED,
        },
        StoreError::Sqlite(_)
        | StoreError::SchemaTooNew { .. }
        | StoreError::NotFound(_)
        | StoreError::MovePending
        | StoreError::NotDeletable
        | StoreError::Damaged(_)
        | StoreError::Corrupt(_) => false,
    }
}

#[cfg(test)]
mod tests {
    use rimu_model::ParsedMessage;

    use super::*;
    use crate::types::{Flags, Location, MailboxRole};

    /// The bytes of the message every test stores.
    const RAW: &[u8] = b"Subject: hi\r\n\r\nsome text, long enough to be worth compressing, some text, some text";

    /// A store with one message in an Inbox, under UID 1.
    ///
    /// Returns the store's directory, the store, the Inbox and the message.
    fn stored() -> (tempfile::TempDir, Store, MailboxId, DocId) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let id = download(&store, inbox);
        (dir, store, inbox, id)
    }

    /// Store the message as sync does. Returns its id.
    fn download(store: &Store, inbox: MailboxId) -> DocId {
        let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let parsed = ParsedMessage { message_id: "a@x".into(), ..Default::default() };
        store.ingest(&location, RAW, &parsed).unwrap().doc_id
    }

    /// Whatever is wrong with the file (gone, empty, cut short, garbage,
    /// another message's bytes, not readable), the message is left out of
    /// the index queue, its copy is asked for again, and a download puts the
    /// file right without touching the row.
    #[test]
    fn a_damaged_file_is_left_out_until_it_is_downloaded_again() {
        let other = zstd::encode_all(&b"another message"[..], 3).unwrap();
        let whole = zstd::encode_all(RAW, 3).unwrap();
        let damages: [(&str, Option<&[u8]>); 5] = [
            ("gone", None),
            ("empty", Some(b"")),
            ("cut short", Some(&whole[..whole.len() / 2])),
            ("garbage", Some(b"not zstd at all")),
            ("another message", Some(&other)),
        ];
        for (name, content) in damages {
            let (_dir, store, inbox, id) = stored();
            let path = store.blobs.path_of(&ContentHash::of(RAW));
            match content {
                None => std::fs::remove_file(&path).unwrap(),
                Some(bytes) => std::fs::write(&path, bytes).unwrap(),
            }
            assert!(store.copies_to_download_again(inbox).unwrap().is_empty(), "{name}: not found yet");
            assert_eq!(store.message_file(id).unwrap(), MessageFile::Unreadable, "{name}");
            assert!(store.unindexed(10).unwrap().is_empty(), "{name}");
            assert_eq!(store.copies_to_download_again(inbox).unwrap(), [1], "{name}");

            assert_eq!(download(&store, inbox), id, "{name}: the same message");
            assert_eq!(store.message_file(id).unwrap(), MessageFile::Read(RAW.to_vec()), "{name}");
            assert_eq!(store.unindexed(10).unwrap(), [id], "{name}");
            assert!(store.copies_to_download_again(inbox).unwrap().is_empty(), "{name}");
        }
    }

    /// A file that is unreadable again after it was downloaded again is not
    /// asked for a third time.
    #[test]
    fn a_file_that_goes_bad_again_is_given_up() {
        let (_dir, store, inbox, id) = stored();
        let path = store.blobs.path_of(&ContentHash::of(RAW));
        std::fs::remove_file(&path).unwrap();
        assert_eq!(store.message_file(id).unwrap(), MessageFile::Unreadable);
        download(&store, inbox);
        std::fs::remove_file(&path).unwrap();
        assert_eq!(store.message_file(id).unwrap(), MessageFile::Unreadable);
        assert!(store.unindexed(10).unwrap().is_empty());
        assert!(store.copies_to_download_again(inbox).unwrap().is_empty());
    }

    /// A file the server did not send when asked is not asked for again.
    #[test]
    fn a_file_the_server_does_not_send_is_given_up() {
        let (_dir, store, inbox, id) = stored();
        std::fs::remove_file(store.blobs.path_of(&ContentHash::of(RAW))).unwrap();
        assert_eq!(store.message_file(id).unwrap(), MessageFile::Unreadable);
        store.downloaded_again(inbox, &[1, 77]).unwrap();
        assert!(store.copies_to_download_again(inbox).unwrap().is_empty());
        assert!(store.unindexed(10).unwrap().is_empty());
    }

    /// Mail that exists only here is never asked for, and its damaged file
    /// is left where it is.
    #[test]
    fn mail_without_a_server_copy_is_only_left_out() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let sent = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
        let parsed = ParsedMessage { message_id: "mine@x".into(), ..Default::default() };
        let id = store.file_sent_locally(account, crate::OutboxId(1), RAW, &parsed).unwrap().unwrap().doc_id;
        let path = store.blobs.path_of(&ContentHash::of(RAW));
        std::fs::write(&path, b"damaged").unwrap();
        assert_eq!(store.message_file(id).unwrap(), MessageFile::Unreadable);
        assert!(store.copies_to_download_again(sent).unwrap().is_empty());
        assert!(store.unindexed(10).unwrap().is_empty());
        assert!(store.purge_orphans(account).unwrap().is_empty(), "the message stays");
        assert_eq!(std::fs::read(&path).unwrap(), b"damaged");
    }

    /// A message purged since the queue was read is told apart, and trouble
    /// with the whole message directory is an error that notes nothing.
    #[test]
    fn trouble_that_is_not_the_files_is_an_error() {
        let (dir, store, inbox, id) = stored();
        assert_eq!(store.message_file(999).unwrap(), MessageFile::Purged);
        let messages = dir.path().join("messages");
        std::fs::rename(&messages, dir.path().join("away")).unwrap();
        assert!(matches!(store.message_file(id), Err(StoreError::Io { .. })));
        assert_eq!(store.unindexed(10).unwrap(), [id]);
        assert!(store.copies_to_download_again(inbox).unwrap().is_empty());
        std::fs::rename(dir.path().join("away"), &messages).unwrap();
        assert_eq!(store.message_file(id).unwrap(), MessageFile::Read(RAW.to_vec()));
    }

    /// Which failures of reading count against the file: too many open
    /// files, a full disk or no memory do not.
    #[test]
    fn only_failures_of_the_file_itself_count_as_damage() {
        let system = |code| StoreError::io("x", std::io::Error::from_raw_os_error(code));
        let (not_there, not_allowed, too_many_files, disk_full, no_memory) = (2, 13, 24, 28, 12);
        assert!(is_damage(&system(not_there)) && is_damage(&system(not_allowed)) && is_damage(&system(READ_FAILED)));
        assert!(
            !is_damage(&system(too_many_files)) && !is_damage(&system(disk_full)) && !is_damage(&system(no_memory))
        );
        assert!(is_damage(&StoreError::io("x", std::io::Error::other("Unknown frame descriptor"))));
        assert!(!is_damage(&StoreError::Sqlite(rusqlite::Error::InvalidQuery)));
        assert!(!is_damage(&StoreError::Corrupt("content hash of 3 bytes".into())));
    }
}
