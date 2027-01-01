//! Drafts without an account: what the user wrote and an account's removal
//! would have deleted with it.
//!
//! The removal puts them here in its own transaction
//! ([`Store::remove_account_with_outgoing`]). They leave in the transaction
//! that saves them in an account ([`Store::save_draft`]), queues them
//! ([`Store::enqueue_outgoing_replacing`]) or throws them away
//! ([`Store::delete_draft`]), each called with the id they have here. So a
//! crash at any moment leaves each of them in one place.

use rimu_model::{DocId, QuotedOriginal};
use rusqlite::{params, OptionalExtension, Transaction};

use crate::blobs::ContentHash;
use crate::db::Store;
use crate::drafts::{is_missing_file, lines, DraftAttachment, DraftContent, DraftId};
use crate::error::{Result, StoreError};
use crate::types::AccountId;

/// The account of a draft that has none. No account ever has this id.
pub const NO_ACCOUNT: AccountId = AccountId(0);

/// A draft without an account.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LeftDraft {
    /// Its id, which no other draft has or gets.
    pub id: DraftId,
    /// Its content; the account is [`NO_ACCOUNT`] and there is no sender.
    pub content: DraftContent,
    /// The stored message a forward was started from, if it still exists.
    pub forward_of: Option<DocId>,
}

/// The saved drafts that go with an account when it is removed. Every other
/// draft it has by then stays, without an account.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct GoingDrafts {
    /// Those that go whatever was written in them since.
    chosen: Vec<DraftId>,
    /// Those that go unless they were saved again since, with their revision.
    seen: Vec<(DraftId, i64)>,
}

impl GoingDrafts {
    /// Let drafts stay that the user opened since this was read.
    ///
    /// Input: the drafts. One the user chose to delete still goes.
    pub fn keep_opened(&mut self, opened: impl Fn(DraftId) -> bool) {
        self.seen.retain(|(id, _)| !opened(*id));
    }

    /// Whether a draft of the account goes.
    ///
    /// Inputs: the draft and its revision now.
    fn takes(&self, draft: DraftId, revision: i64) -> bool {
        self.chosen.contains(&draft) || self.seen.contains(&(draft, revision))
    }
}

impl Store {
    /// Say which saved drafts go with an account that is to be removed.
    ///
    /// Inputs: the account, the drafts that are to stay (those the user has
    /// open) and those the user chose to delete. Read before the removal
    /// waits for anything: a draft made or saved after this is not among
    /// those that go, unless the user chose to delete it. One to delete may
    /// be without an account already.
    pub fn drafts_going_with(&self, account: AccountId, stay: &[DraftId], delete: &[DraftId]) -> Result<GoingDrafts> {
        let mut seen = self.read(|conn| {
            let mut stmt = conn.prepare("SELECT id, revision FROM draft WHERE account_id = ?1")?;
            let rows = stmt.query_map([account.0], |row| Ok((DraftId(row.get(0)?), row.get(1)?)))?;
            Ok(rows.collect::<rusqlite::Result<Vec<(DraftId, i64)>>>()?)
        })?;
        seen.retain(|(id, _)| !stay.contains(id));
        Ok(GoingDrafts { chosen: delete.to_vec(), seen })
    }

    /// The drafts without an account, in the order they were made.
    ///
    /// Returns them with their files. A file that is gone from the disk is
    /// logged and missing from its draft; a draft that cannot be read for
    /// another reason is logged and not among them, and stays stored.
    pub fn left_drafts(&self) -> Result<Vec<LeftDraft>> {
        let ids: Vec<DraftId> = self.read(|conn| {
            let mut stmt = conn.prepare("SELECT id FROM left_draft ORDER BY id")?;
            let rows = stmt.query_map([], |row| row.get(0).map(DraftId))?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        })?;
        let mut drafts = Vec::with_capacity(ids.len());
        for id in ids {
            match self.left_draft(id) {
                Ok(draft) => drafts.extend(draft),
                Err(error) => tracing::warn!(draft = id.0, %error, "could not read a draft without an account"),
            }
        }
        Ok(drafts)
    }

    /// One draft without an account. Input: its id. Returns `None` when it
    /// is not there (any more); otherwise as [`Store::left_drafts`].
    fn left_draft(&self, id: DraftId) -> Result<Option<LeftDraft>> {
        type Part = (DraftAttachment, Vec<u8>);
        let read: Option<(LeftDraft, Vec<Part>)> = self.read(|conn| {
            let tx = conn.unchecked_transaction()?;
            let draft = tx
                .query_row(
                    "SELECT to_list, cc_list, bcc_list, subject, markdown, quoted_html, quoted_text, adds_signature,
                            in_reply_to, forward_of, encrypts, may_hold_original
                     FROM left_draft WHERE id = ?1",
                    [id.0],
                    |row| {
                        let quoted = match (row.get::<_, Option<String>>(5)?, row.get::<_, Option<String>>(6)?) {
                            (None, None) => None,
                            (html, text) => {
                                Some(QuotedOriginal { html: html.unwrap_or_default(), text: text.unwrap_or_default() })
                            }
                        };
                        let content = DraftContent {
                            account: NO_ACCOUNT,
                            from: None,
                            to: lines(&row.get::<_, String>(0)?),
                            cc: lines(&row.get::<_, String>(1)?),
                            bcc: lines(&row.get::<_, String>(2)?),
                            subject: row.get(3)?,
                            markdown: row.get(4)?,
                            in_reply_to: row.get::<_, Option<i64>>(8)?.map(|id| id as DocId),
                            quoted,
                            attachments: Vec::new(),
                            adds_signature: row.get(7)?,
                            encrypt: row.get(10)?,
                            may_hold_original: row.get(11)?,
                        };
                        let forward_of = row.get::<_, Option<i64>>(9)?.map(|id| id as DocId);
                        Ok(LeftDraft { id, content, forward_of })
                    },
                )
                .optional()?;
            let mut stmt = tx.prepare(
                "SELECT filename, mime, inline_cid, reduce_file_size, content_hash
                 FROM left_draft_attachment WHERE draft_id = ?1 ORDER BY ord",
            )?;
            let parts = stmt.query_map([id.0], |row| {
                let file = DraftAttachment {
                    filename: row.get(0)?,
                    mime: row.get(1)?,
                    inline_cid: row.get(2)?,
                    reduce_file_size: row.get(3)?,
                    data: Vec::new(),
                };
                Ok((file, row.get(4)?))
            })?;
            let parts = parts.collect::<rusqlite::Result<Vec<Part>>>()?;
            Ok(draft.map(|draft| (draft, parts)))
        })?;
        let Some((mut draft, parts)) = read else { return Ok(None) };
        for (file, hash) in parts {
            match self.blobs.get(&ContentHash::from_slice(&hash)?) {
                Ok(data) => draft.content.attachments.push(DraftAttachment { data, ..file }),
                Err(error) if is_missing_file(&error) => {
                    tracing::warn!(draft = id.0, "a file of a draft without an account is gone");
                }
                Err(error) => return Err(error),
            }
        }
        Ok(Some(draft))
    }

    /// The stored message a draft without an account forwards.
    ///
    /// Input: its id. Returns `None` for none, also when there is no such draft.
    pub fn left_draft_forward_of(&self, id: DraftId) -> Result<Option<DocId>> {
        self.read(|conn| {
            let sql = "SELECT forward_of FROM left_draft WHERE id = ?1";
            let found: Option<Option<i64>> = conn.query_row(sql, [id.0], |row| row.get(0)).optional()?;
            Ok(found.flatten().map(|id| id as DocId))
        })
    }

    /// Store what is written in a draft that has no account.
    ///
    /// Inputs: the draft's id here (or `None` for one that is stored
    /// nowhere), the content, whose account and sender are not kept, the
    /// message a forward was started from and the current time, Unix
    /// seconds. A message that is not stored is not kept as a link. Returns
    /// the draft's id, or [`StoreError::NotFound`], with nothing stored,
    /// when the given one is not here any more: it was saved in an account,
    /// sent or thrown away.
    pub fn keep_left_draft(
        &self,
        id: Option<DraftId>,
        content: &DraftContent,
        forward_of: Option<DocId>,
        now: i64,
    ) -> Result<DraftId> {
        let mut put = Vec::with_capacity(content.attachments.len());
        let written = self.write(|tx| {
            let (id, old) = match id {
                Some(id) => (id, take_left_draft(tx, id)?.ok_or(StoreError::NotFound("draft"))?),
                None => (new_draft_id(tx)?, TakenDraft::default()),
            };
            self.write_left_draft(tx, id, content, forward_of, now, &mut put)?;
            tx.execute("UPDATE left_draft SET key = ?2 WHERE id = ?1 AND ?2 <> ''", params![id.0, old.key])?;
            Ok((id, old.files))
        });
        // The files it had, or those of a draft that was not stored.
        let (result, unused) = match written {
            Ok((id, replaced)) => (Ok(id), replaced),
            Err(error) => (Err(error), put),
        };
        for hash in unused {
            self.discard_blob_if_unused(&hash);
        }
        result
    }

    /// Write a draft without an account and its files.
    ///
    /// Inputs: the transaction, an id that nothing has here, the content,
    /// the message it forwards, when it was written, and a list that gets
    /// the hash of every file stored, to be discarded when the transaction fails.
    pub(crate) fn write_left_draft(
        &self,
        tx: &Transaction<'_>,
        id: DraftId,
        content: &DraftContent,
        forward_of: Option<DocId>,
        updated_at: i64,
        put: &mut Vec<ContentHash>,
    ) -> Result<()> {
        tx.execute(
            "INSERT INTO left_draft (id, to_list, cc_list, bcc_list, subject, markdown, quoted_html, quoted_text,
                                     adds_signature, in_reply_to, forward_of, updated_at, encrypts, may_hold_original)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, (SELECT id FROM message WHERE id = ?10),
                     (SELECT id FROM message WHERE id = ?11), ?12, ?13, ?14)",
            params![
                id.0,
                content.to.join("\n"),
                content.cc.join("\n"),
                content.bcc.join("\n"),
                content.subject,
                content.markdown,
                content.quoted.as_ref().map(|quoted| quoted.html.as_str()),
                content.quoted.as_ref().map(|quoted| quoted.text.as_str()),
                content.adds_signature,
                content.in_reply_to.map(|id| id as i64),
                forward_of.map(|id| id as i64),
                updated_at,
                content.encrypt,
                content.encrypt && content.may_hold_original
            ],
        )?;
        for (ord, file) in content.attachments.iter().enumerate() {
            let hash = ContentHash::of(&file.data);
            // Under the write lock, so no cleanup takes the file before its row.
            put.push(hash);
            self.blobs.put_hashed(&hash, &file.data)?;
            tx.execute(
                "INSERT INTO left_draft_attachment (draft_id, ord, filename, mime, inline_cid, content_hash,
                                                    reduce_file_size)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                params![
                    id.0,
                    ord as i64,
                    file.filename,
                    file.mime,
                    file.inline_cid,
                    &hash.0[..],
                    file.reduce_file_size
                ],
            )?;
        }
        Ok(())
    }
}

/// Keep the saved drafts of an account that is about to be deleted, but for
/// those that go with it.
///
/// Inputs: the transaction that deletes the account, the account and the
/// drafts that go. Returns the ids of those kept, which stay theirs.
pub(crate) fn leave_drafts(tx: &Transaction<'_>, account: AccountId, going: &GoingDrafts) -> Result<Vec<DraftId>> {
    let mut stmt = tx.prepare("SELECT id, revision FROM draft WHERE account_id = ?1 ORDER BY id")?;
    let drafts = stmt.query_map([account.0], |row| Ok((DraftId(row.get(0)?), row.get::<_, i64>(1)?)))?;
    let mut left = Vec::new();
    for draft in drafts {
        let (id, revision) = draft?;
        if going.takes(id, revision) {
            continue;
        }
        tx.execute(
            "INSERT INTO left_draft (id, to_list, cc_list, bcc_list, subject, markdown, quoted_html, quoted_text,
                                     adds_signature, in_reply_to, forward_of, updated_at, key, files, encrypts,
                                     may_hold_original)
             SELECT id, to_list, cc_list, bcc_list, subject, markdown, quoted_html, quoted_text, adds_signature,
                    in_reply_to, forward_of, updated_at, key, files, encrypts, may_hold_original
             FROM draft WHERE id = ?1",
            [id.0],
        )?;
        tx.execute(
            "INSERT INTO left_draft_attachment (draft_id, ord, filename, mime, inline_cid, content_hash, reduce_file_size)
             SELECT draft_id, ord, filename, mime, inline_cid, content_hash, reduce_file_size
             FROM draft_attachment WHERE draft_id = ?1",
            [id.0],
        )?;
        left.push(id);
    }
    Ok(left)
}

/// Delete the drafts that already had no account and that the user chose to
/// delete with this one.
///
/// Inputs: the transaction that deletes the account and what goes with it.
/// Returns the hashes of their files, to remove after the commit when unused.
pub(crate) fn delete_chosen(tx: &Transaction<'_>, going: &GoingDrafts) -> Result<Vec<ContentHash>> {
    let mut files = Vec::new();
    for id in &going.chosen {
        files.extend(take_left_draft(tx, *id)?.unwrap_or_default().files);
    }
    Ok(files)
}

/// What is left of a draft taken out of those without an account.
#[derive(Debug, Clone, Default)]
pub(crate) struct TakenDraft {
    /// Its permanent key, which it keeps wherever it goes.
    pub(crate) key: String,
    /// The hashes of its files, to remove after the commit when unused.
    pub(crate) files: Vec<ContentHash>,
}

/// Take a draft out of those without an account.
///
/// Inputs: the transaction, which stores it elsewhere or throws it away, and
/// its id. Returns its key and files, or `None` when it is not here.
pub(crate) fn take_left_draft(tx: &Transaction<'_>, id: DraftId) -> Result<Option<TakenDraft>> {
    let mut stmt = tx.prepare_cached("SELECT content_hash FROM left_draft_attachment WHERE draft_id = ?1")?;
    let hashes = stmt.query_map([id.0], |row| row.get::<_, Vec<u8>>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let key = tx
        .query_row("DELETE FROM left_draft WHERE id = ?1 RETURNING key", [id.0], |row| row.get::<_, String>(0))
        .optional()?;
    let Some(key) = key else { return Ok(None) };
    let files = hashes.iter().map(|hash| ContentHash::from_slice(hash)).collect::<Result<_>>()?;
    Ok(Some(TakenDraft { key, files }))
}

/// Take the next id of a draft without making one: the counter SQLite gives
/// `draft` its ids from is moved on. Returns the id.
pub(crate) fn new_draft_id(tx: &Transaction<'_>) -> Result<DraftId> {
    tx.execute(
        "INSERT INTO sqlite_sequence (name, seq)
         SELECT 'draft', 0 WHERE NOT EXISTS (SELECT 1 FROM sqlite_sequence WHERE name = 'draft')",
        [],
    )?;
    let sql = "UPDATE sqlite_sequence SET seq = seq + 1 WHERE name = 'draft' RETURNING seq";
    Ok(DraftId(tx.query_row(sql, [], |row| row.get(0))?))
}

#[cfg(test)]
#[path = "left_drafts_tests.rs"]
mod tests;
