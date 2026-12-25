//! The files of a message as the user attached them.
//!
//! A picture can be sent as a smaller copy ("Reduce file size"), and one shown
//! in the text is sent without its name. A draft has the file as the user
//! attached it, a message what is sent. So that nothing is lost when one
//! becomes the other, each keeps what it does not have itself: a message in
//! the outbox the files as attached (`outbox_file`), and the draft that a
//! message taken back became the smaller copies (`draft_sent_copy`), for as
//! long as nothing in it is changed.

use rusqlite::{params, Transaction};

use crate::blobs::ContentHash;
use crate::db::Store;
use crate::drafts::{is_missing_file, DraftId};
use crate::error::Result;
use crate::outbox::OutboxId;

/// A file of a message in the outbox as the user attached it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AttachedFile {
    /// The content id of a picture that the text of the message shows.
    pub inline_cid: Option<String>,
    /// The place of any other file among the message's regular attachments, from 0.
    pub place: usize,
    /// File name.
    pub filename: String,
    /// MIME type.
    pub mime: String,
    /// Whether the user chose to send it smaller.
    pub reduce_file_size: bool,
    /// The file's bytes; `None` when the message has the same.
    pub data: Option<Vec<u8>>,
}

/// The smaller copy of a draft's picture, as it was sent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SentCopy {
    /// The place of the picture among the draft's attachments, from 0.
    pub attachment: usize,
    /// File name.
    pub filename: String,
    /// MIME type.
    pub mime: String,
    /// The file's bytes.
    pub data: Vec<u8>,
}

/// A row of `draft_sent_copy`: place, file name, MIME type, content hash.
pub(crate) type CopyRow = (i64, String, String, Vec<u8>);

/// Store the files of a message as they were attached, in the transaction that
/// queues it.
///
/// Inputs: the transaction, the message and the files, whose bytes are stored.
pub(crate) fn keep_attached(tx: &Transaction<'_>, id: OutboxId, files: &[AttachedFile]) -> Result<()> {
    let mut insert = tx.prepare_cached(
        "INSERT INTO outbox_file (outbox_id, ord, inline_cid, place, filename, mime, reduce_file_size, content_hash)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
    )?;
    for (ord, file) in files.iter().enumerate() {
        let hash = file.data.as_ref().map(|data| ContentHash::of(data).0);
        insert.execute(params![
            id.0,
            ord as i64,
            file.inline_cid,
            file.place as i64,
            file.filename,
            file.mime,
            file.reduce_file_size,
            hash.as_ref().map(|hash| &hash[..])
        ])?;
    }
    Ok(())
}

/// Forget the files of a message as they were attached, in the transaction
/// that deletes it or notes that it was sent.
///
/// Inputs: the transaction and the message. Returns the hashes of their
/// bytes, to remove after the commit when unused.
pub(crate) fn drop_attached(tx: &Transaction<'_>, id: OutboxId) -> Result<Vec<Vec<u8>>> {
    let mut delete = tx.prepare_cached("DELETE FROM outbox_file WHERE outbox_id = ?1 RETURNING content_hash")?;
    let hashes = delete.query_map([id.0], |row| row.get(0))?.collect::<rusqlite::Result<Vec<Option<_>>>>()?;
    Ok(hashes.into_iter().flatten().collect())
}

/// Store the copies a message was sent with on the draft it became.
///
/// Inputs: the transaction, the draft, the copies and the hashes of their
/// files, which are stored.
pub(crate) fn keep_sent_copies(
    tx: &Transaction<'_>,
    draft: DraftId,
    copies: &[SentCopy],
    hashes: &[ContentHash],
) -> Result<()> {
    let mut insert = tx.prepare_cached(
        "INSERT INTO draft_sent_copy (draft_id, ord, filename, mime, content_hash) VALUES (?1, ?2, ?3, ?4, ?5)",
    )?;
    for (copy, hash) in copies.iter().zip(hashes) {
        insert.execute(params![draft.0, copy.attachment as i64, copy.filename, copy.mime, &hash.0[..]])?;
    }
    Ok(())
}

/// Forget the copies of a draft, in the transaction that changes or deletes it.
///
/// Inputs: the transaction and the draft. Returns the hashes of their files,
/// to remove after the commit when unused.
pub(crate) fn drop_sent_copies(tx: &Transaction<'_>, draft: DraftId) -> Result<Vec<ContentHash>> {
    let mut delete = tx.prepare_cached("DELETE FROM draft_sent_copy WHERE draft_id = ?1 RETURNING content_hash")?;
    let hashes = delete.query_map([draft.0], |row| row.get::<_, Vec<u8>>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
    hashes.iter().map(|hash| ContentHash::from_slice(hash)).collect()
}

/// The rows of a draft's copies, in the order of its attachments. Inputs:
/// the transaction that reads the draft and the draft.
pub(crate) fn sent_copy_rows(tx: &Transaction<'_>, draft: DraftId) -> Result<Vec<CopyRow>> {
    let mut stmt = tx.prepare_cached(
        "SELECT ord, filename, mime, content_hash FROM draft_sent_copy WHERE draft_id = ?1 ORDER BY ord",
    )?;
    let rows = stmt.query_map([draft.0], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

impl Store {
    /// The files of a waiting message as the user attached them, as far as
    /// the message does not say it itself.
    ///
    /// Input: the outbox id. One whose bytes cannot be read is logged and
    /// left out: the message has its smaller copy. Returns none for a message
    /// that is gone or was sent.
    pub fn outgoing_files(&self, id: OutboxId) -> Result<Vec<AttachedFile>> {
        let rows = self.read(|conn| attached_rows(conn, id))?;
        Ok(self.read_attached(rows))
    }

    /// [`Store::outgoing_files`] in a transaction.
    pub(crate) fn outgoing_files_in(&self, tx: &Transaction<'_>, id: OutboxId) -> Result<Vec<AttachedFile>> {
        Ok(self.read_attached(attached_rows(tx, id)?))
    }

    /// Read the bytes of files as they were attached. Input: each without
    /// them, with its hash, if it has one. Returns those that can be read.
    fn read_attached(&self, rows: Vec<AttachedRow>) -> Vec<AttachedFile> {
        let read = |(file, hash): AttachedRow| {
            let Some(hash) = hash else { return Some(file) };
            match ContentHash::from_slice(&hash).and_then(|hash| self.blobs.get(&hash)) {
                Ok(data) => Some(AttachedFile { data: Some(data), ..file }),
                Err(error) => {
                    tracing::warn!(%error, "the original of a picture that was sent smaller cannot be read");
                    None
                }
            }
        };
        rows.into_iter().filter_map(read).collect()
    }

    /// Read the files of a draft's copies.
    ///
    /// Input: their rows. Returns the copies, or `None` when a file is gone:
    /// the draft was saved again since the rows were read, or the file is lost.
    pub(crate) fn read_sent_copies(&self, rows: Vec<CopyRow>) -> Result<Option<Vec<SentCopy>>> {
        let mut copies = Vec::with_capacity(rows.len());
        for (ord, filename, mime, hash) in rows {
            match self.blobs.get(&ContentHash::from_slice(&hash)?) {
                Ok(data) => copies.push(SentCopy { attachment: ord as usize, filename, mime, data }),
                Err(error) if is_missing_file(&error) => return Ok(None),
                Err(error) => return Err(error),
            }
        }
        Ok(Some(copies))
    }
}

/// A row of `outbox_file`: the file without its bytes, and their hash.
type AttachedRow = (AttachedFile, Option<Vec<u8>>);

/// The rows of a message's files. Inputs: the connection and the message.
fn attached_rows(conn: &rusqlite::Connection, id: OutboxId) -> Result<Vec<AttachedRow>> {
    let mut stmt = conn.prepare_cached(
        "SELECT inline_cid, place, filename, mime, reduce_file_size, content_hash FROM outbox_file
         WHERE outbox_id = ?1 ORDER BY ord",
    )?;
    let rows = stmt.query_map([id.0], |row| {
        let file = AttachedFile {
            inline_cid: row.get(0)?,
            place: row.get::<_, i64>(1)?.max(0) as usize,
            filename: row.get(2)?,
            mime: row.get(3)?,
            reduce_file_size: row.get(4)?,
            data: None,
        };
        Ok((file, row.get(5)?))
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

#[cfg(test)]
#[path = "attached_files_tests.rs"]
mod tests;
