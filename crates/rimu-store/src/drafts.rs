//! Drafts being written, saved so nothing is lost when a window closes.

use rimu_model::{DocId, QuotedOriginal};
use rusqlite::{params, OptionalExtension, Transaction};

use crate::attached_files::{drop_sent_copies, sent_copy_rows, CopyRow, SentCopy};
use crate::blobs::ContentHash;
use crate::db::Store;
use crate::draft_copies::{adopt_copy, copies_of, DraftCopy};
use crate::error::{Result, StoreError};
use crate::left_drafts::take_left_draft;
use crate::types::AccountId;

/// Row id of a saved draft.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct DraftId(pub i64);

/// A file attached to a draft.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DraftAttachment {
    /// File name.
    pub filename: String,
    /// MIME type.
    pub mime: String,
    /// Content id for an image shown inside the text; `None` for a regular attachment.
    pub inline_cid: Option<String>,
    /// Whether the image is sent as a smaller copy ("Reduce file size"). The
    /// draft keeps the original bytes; the store only remembers the choice.
    pub reduce_file_size: bool,
    /// The file's bytes.
    pub data: Vec<u8>,
}

/// The content of a draft.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DraftContent {
    /// The account to send from.
    pub account: AccountId,
    /// The address of that account to send from; `None` for its default.
    pub from: Option<String>,
    /// `To` addresses.
    pub to: Vec<String>,
    /// `Cc` addresses.
    pub cc: Vec<String>,
    /// `Bcc` addresses.
    pub bcc: Vec<String>,
    /// Subject.
    pub subject: String,
    /// Body in Markdown.
    pub markdown: String,
    /// The message being replied to, if any.
    pub in_reply_to: Option<DocId>,
    /// The original a forward carries apart from the Markdown, if any.
    pub quoted: Option<QuotedOriginal>,
    /// Attached files, in order.
    pub attachments: Vec<DraftAttachment>,
    /// Whether the message is sent with the account's signature where the
    /// core adds it (after a forward's quoted original), as chosen for this
    /// message; `None` when no choice was made and the account's settings
    /// decide.
    pub adds_signature: Option<bool>,
    /// Whether the message goes encrypted: the writer closed the lock.
    pub encrypt: bool,
    /// Whether the text, subject or files may hold parts of an encrypted
    /// original that nothing tells apart from what the writer added. The lock
    /// of such a draft is opened only after the writer was asked to check.
    /// Kept only while `encrypt` is on.
    pub may_hold_original: bool,
}

/// A saved draft as shown in the drafts list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DraftSummary {
    /// Row id.
    pub id: DraftId,
    /// The account to send from.
    pub account: AccountId,
    /// `To` addresses.
    pub to: Vec<String>,
    /// Subject.
    pub subject: String,
    /// Start of the body, whitespace collapsed: the Markdown, then the
    /// quoted original's text.
    pub preview: String,
    /// When the draft was last saved, Unix seconds.
    pub updated_at: i64,
    /// The stored message it replies to, if any and if it still exists.
    pub in_reply_to: Option<DocId>,
    /// The conversation of that message: where a reply draft belongs.
    pub reply_thread: Option<i64>,
    /// The stored message a forward was started from in the reading pane, if
    /// any and if it still exists.
    pub forward_of: Option<DocId>,
    /// The conversation of that message: where such a forward draft belongs.
    pub forward_thread: Option<i64>,
}

/// Start of the `Message-ID` given to every draft written here. A sent
/// message gets a fresh `Message-ID`, so this marks drafts only.
pub(crate) const MESSAGE_ID_PREFIX: &str = "rimu-draft-";

/// Characters of the body kept in a draft's list preview.
const PREVIEW_CHARS: usize = 200;

/// Characters of a quoted original's text read for the list preview: enough
/// to fill it after whitespace is collapsed, without reading a long message.
const QUOTED_PREVIEW_CHARS: i64 = 1_000;

impl Store {
    /// Save a draft, creating it or replacing its content.
    ///
    /// Inputs: the id of an existing draft (or `None` for a new one), the
    /// content and the current time in Unix seconds. Attachment bytes go to
    /// the blob store. Each save marks the draft for upload and counts up
    /// its revision. A draft moved to another account leaves a tombstone
    /// for its copy on the old account's server and drops one the new
    /// account had for it (a move back), so it is uploaded afresh under the
    /// same Message-ID and only the account it is on keeps a copy. Files
    /// left unused go after the commit (the new ones too when the save
    /// fails); a failure to delete one is logged, not returned. A draft a
    /// sync dropped because another client replaced, sent or deleted it
    /// ([`Store::drop_unchanged_draft`]) comes back under its id with a
    /// Message-ID of its own, so what a window held is never lost and the
    /// other client's version stays too. A draft without an account
    /// ([`Store::left_drafts`]) becomes a new draft of the account, under
    /// another id but with its permanent key, and is gone from there in the same step. Returns
    /// the draft's id, or [`StoreError::NotFound`] when the given id does
    /// not exist (for example because it was sent).
    pub fn save_draft(&self, id: Option<DraftId>, content: &DraftContent, now: i64) -> Result<DraftId> {
        let mut hashes = Vec::with_capacity(content.attachments.len());
        for attachment in &content.attachments {
            hashes.push(self.blobs.put(&attachment.data)?);
        }
        let written = self.write(|tx| {
            for (attachment, hash) in content.attachments.iter().zip(&hashes) {
                self.blobs.put_hashed(hash, &attachment.data)?;
            }
            let left = match id {
                Some(id) => take_left_draft(tx, id)?,
                None => None,
            };
            // One that had no account is a new draft of this one.
            let (draft, mut replaced) = write_draft(tx, id.filter(|_| left.is_none()), content, &hashes, now)?;
            if let Some(left) = left {
                tx.execute("UPDATE draft SET key = ?2 WHERE id = ?1", params![draft.0, left.key])?;
                replaced.extend(left.files);
            }
            Ok((draft, replaced))
        });
        let (draft, replaced) = match written {
            Ok(written) => written,
            Err(e) => {
                for hash in &hashes {
                    self.discard_blob_if_unused(hash);
                }
                return Err(e);
            }
        };
        for hash in replaced {
            self.discard_blob_if_unused(&hash);
        }
        Ok(draft)
    }

    /// The local draft that a stored message is the server copy of, if any.
    ///
    /// Input: the message. Returns the draft the message is an own copy of
    /// ([`crate::DraftCopy`]); for one from before the store kept them, the
    /// draft whose versions are uploaded under the message's `Message-ID`.
    pub fn draft_of_message(&self, message: DocId) -> Result<Option<DraftId>> {
        self.read(|conn| {
            Ok(conn
                .query_row(
                    "SELECT d.id FROM draft d JOIN message m ON m.account_id = d.account_id
                     WHERE m.id = ?1
                       AND (EXISTS (SELECT 1 FROM draft_copy c
                                    WHERE c.account_id = d.account_id AND c.message_id = d.message_id
                                      AND c.content_hash = m.content_hash)
                            OR (d.message_id = m.message_id
                                AND NOT EXISTS (SELECT 1 FROM draft_copy c
                                                WHERE c.account_id = d.account_id AND c.message_id = d.message_id)))
                     ORDER BY d.id LIMIT 1",
                    [message as i64],
                    |row| row.get(0),
                )
                .optional()?
                .map(DraftId))
        })
    }

    /// Turn a draft that exists only on the server (written in another mail
    /// client) into a local draft that can be edited here.
    ///
    /// Inputs: the stored message, its content as a draft, the `Message-ID`
    /// of the message it answers (if any) and the current time. The local
    /// draft takes over the message's own `Message-ID` and starts as "already
    /// uploaded", so the server copy is hidden behind it in lists and is
    /// replaced when the draft is next saved. When another local draft has
    /// that `Message-ID` (the message is another version of it), the new one
    /// keeps an id of its own and replaces this message only. If the message
    /// already has a local draft, that one is returned unchanged. Returns the draft's id,
    /// or [`StoreError::NotFound`] when the message does not exist.
    pub fn adopt_draft(
        &self,
        message: DocId,
        content: &DraftContent,
        answers: Option<&str>,
        now: i64,
    ) -> Result<DraftId> {
        if let Some(existing) = self.draft_of_message(message)? {
            return Ok(existing);
        }
        let draft = self.save_draft(None, content, now)?;
        self.write(|tx| {
            let message_id: Option<String> = tx
                .query_row("SELECT message_id FROM message WHERE id = ?1", [message as i64], |row| row.get(0))
                .optional()?;
            let Some(message_id) = message_id else {
                return Err(StoreError::NotFound("message"));
            };
            let in_reply_to: Option<i64> = match answers {
                Some(answered) => tx
                    .query_row(
                        "SELECT id FROM message WHERE account_id = ?1 AND message_id = ?2 ORDER BY id LIMIT 1",
                        params![content.account.0, answered],
                        |row| row.get(0),
                    )
                    .optional()?,
                None => None,
            };
            let message_id: String = tx.query_row(
                "UPDATE draft
                 SET message_id = CASE WHEN EXISTS (SELECT 1 FROM draft o
                                                    WHERE o.account_id = draft.account_id AND o.message_id = ?2)
                                       THEN message_id ELSE ?2 END,
                     dirty = 0, in_reply_to = coalesce(?3, in_reply_to)
                 WHERE id = ?1 RETURNING message_id",
                params![draft.0, message_id, in_reply_to],
                |row| row.get(0),
            )?;
            adopt_copy(tx, &message_id, message)
        })?;
        Ok(draft)
    }

    /// Record which stored message a draft answers, by that message's `Message-ID`.
    ///
    /// Inputs: the draft, its account and the `Message-ID` it answers. Does
    /// nothing when no such message is stored. The draft is not marked as
    /// changed.
    pub fn set_draft_reply_target(&self, draft: DraftId, account: AccountId, answers: &str) -> Result<()> {
        self.write(|tx| set_reply_target(tx, draft, account, answers))
    }

    /// Record which stored message a forward draft was started from.
    ///
    /// Inputs: the draft and the message, or `None` to clear the link. The
    /// link survives later saves of the draft and is not sent anywhere; the
    /// draft is not marked as changed. Returns [`StoreError::NotFound`] when
    /// the draft does not exist.
    pub fn set_draft_forward_of(&self, draft: DraftId, message: Option<DocId>) -> Result<()> {
        self.write(|tx| {
            let changed = tx.execute(
                // A link set to something else is the user's choice of
                // conversation: the one kept from the Outbox no longer applies.
                // It is also a new version of the draft: whoever read the
                // draft before (Undo of Cancel) reads it again.
                "UPDATE draft SET cancelled_anchor = CASE WHEN forward_of IS ?2 THEN cancelled_anchor ELSE NULL END,
                                  revision = revision + CASE WHEN forward_of IS ?2 THEN 0 ELSE 1 END,
                                  forward_of = ?2
                 WHERE id = ?1",
                params![draft.0, message.map(|d| d as i64)],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("draft"));
            }
            crate::waiting::drop_replaced_link(tx, draft.0, message.is_some())?;
            // As in `write_draft`: a restored draft keeps what it forwards.
            crate::waiting::tie_draft(tx, draft.0)
        })
    }

    /// Load a saved draft with its attachments.
    ///
    /// Input: the draft id. The draft and its attachment list are read as
    /// one version; when an attachment's file was deleted by a newer save
    /// before it could be read, the newer version is read instead. Returns
    /// the content or [`StoreError::NotFound`].
    pub fn draft(&self, id: DraftId) -> Result<DraftContent> {
        loop {
            let snapshot = self.draft_snapshot(id, None)?.ok_or(StoreError::NotFound("draft"))?;
            if let Some((content, _)) = self.draft_with_files(snapshot)? {
                return Ok(content);
            }
            // A file was gone: a newer version is committed by now, read that one.
        }
    }

    /// Load a saved draft as one version, with what it keeps of the
    /// outbox message it was made from, to queue it again.
    ///
    /// Input: the draft id. The content, the revision, the forward link
    /// and what the draft remembers of a cancelled message are read in
    /// one read transaction, so they all describe the same save. Returns
    /// the version, or `None` when the draft is gone.
    pub fn draft_version(&self, id: DraftId) -> Result<Option<DraftVersion>> {
        loop {
            let Some(snapshot) = self.draft_snapshot(id, None)? else {
                return Ok(None);
            };
            let DraftKept { forward_of, cancelled_sign, cancelled_footer, cancelled_anchor, sent_copies } =
                snapshot.kept.clone();
            if let Some((content, revision)) = self.draft_with_files(snapshot)? {
                let Some(sent_copies) = self.read_sent_copies(sent_copies)? else {
                    if self.draft_revision_now(id)? == Some(revision) {
                        return Err(StoreError::NotFound("file"));
                    }
                    continue;
                };
                return Ok(Some(DraftVersion {
                    content,
                    revision,
                    forward_of,
                    cancelled_sign: crate::outgoing_signing::cancelled_requirement(cancelled_sign.as_deref())?,
                    cancelled_footer,
                    cancelled_anchor,
                    sent_copies,
                }));
            }
            // A file was gone: a newer version is committed by now, read that one.
        }
    }

    /// Load a draft to upload to an account's server.
    ///
    /// Inputs: the draft and the account being synced. The draft, its
    /// account and revision and its attachment list are read as one version.
    /// Returns the content and the revision it is, to pass to
    /// [`Store::mark_draft_uploaded`], or `None` when the draft is gone, now
    /// belongs to another account, or was saved again or deleted while its
    /// attachment files were read (a draft saved again stays marked for
    /// upload, so it goes on the next sync).
    pub fn draft_to_upload(&self, id: DraftId, account: AccountId) -> Result<Option<(DraftContent, i64)>> {
        let Some(snapshot) = self.draft_snapshot(id, Some(account))? else {
            return Ok(None);
        };
        self.draft_with_files(snapshot)
    }

    /// Read a draft's row and its attachment rows as one version.
    ///
    /// Inputs: the draft id and, optionally, the account it must belong to.
    /// Both statements run in one read transaction: on its own each would
    /// see the database as of its own start, so a save committed between
    /// them would mix two versions (and the attachments of a draft moved to
    /// another account could be read as the old account's). Returns the
    /// snapshot, or `None` when there is no such draft (on that account).
    fn draft_snapshot(&self, id: DraftId, account: Option<AccountId>) -> Result<Option<DraftSnapshot>> {
        self.read(|conn| {
            let tx = conn.unchecked_transaction()?;
            let content = tx
                .query_row(
                    "SELECT account_id, to_list, cc_list, bcc_list, subject, markdown, in_reply_to, from_address,
                            quoted_html, quoted_text, revision, adds_signature, forward_of, cancelled_sign,
                            cancelled_footer, cancelled_anchor, encrypts, may_hold_original
                     FROM draft WHERE id = ?1 AND (?2 IS NULL OR account_id = ?2)",
                    params![id.0, account.map(|account| account.0)],
                    |row| {
                        // A quoted original is stored as both columns or neither.
                        let quoted = match (row.get::<_, Option<String>>(8)?, row.get::<_, Option<String>>(9)?) {
                            (None, None) => None,
                            (html, text) => Some(QuotedOriginal {
                                html: html.unwrap_or_default(),
                                text: text.unwrap_or_default(),
                            }),
                        };
                        let content = DraftContent {
                            account: AccountId(row.get(0)?),
                            from: row.get(7)?,
                            to: lines(&row.get::<_, String>(1)?),
                            cc: lines(&row.get::<_, String>(2)?),
                            bcc: lines(&row.get::<_, String>(3)?),
                            subject: row.get(4)?,
                            markdown: row.get(5)?,
                            in_reply_to: row.get::<_, Option<i64>>(6)?.map(|d| d as DocId),
                            quoted,
                            attachments: Vec::new(),
                            adds_signature: row.get::<_, Option<bool>>(11)?,
                            encrypt: row.get(16)?,
                            may_hold_original: row.get(17)?,
                        };
                        let kept = DraftKept {
                            forward_of: row.get::<_, Option<i64>>(12)?.map(|id| id as DocId),
                            cancelled_sign: row.get(13)?,
                            cancelled_footer: row.get(14)?,
                            cancelled_anchor: row.get(15)?,
                            sent_copies: Vec::new(),
                        };
                        Ok((content, row.get::<_, i64>(10)?, kept))
                    },
                )
                .optional()?;
            let Some((content, revision, mut kept)) = content else {
                return Ok(None);
            };
            kept.sent_copies = sent_copy_rows(&tx, id)?;
            let mut stmt = tx.prepare_cached(
                "SELECT filename, mime, inline_cid, reduce_file_size, content_hash FROM draft_attachment WHERE draft_id = ?1 ORDER BY ord",
            )?;
            let parts = stmt
                .query_map([id.0], |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, Option<String>>(2)?,
                        row.get::<_, bool>(3)?,
                        row.get::<_, Vec<u8>>(4)?,
                    ))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(Some(DraftSnapshot { id, content, revision, parts, kept }))
        })
    }

    /// Fill in the attachment bytes of a draft read with
    /// [`Store::draft_snapshot`].
    ///
    /// Input: the snapshot. A file can be missing because a newer save (or
    /// a delete) of the draft removed it after the snapshot was taken: the
    /// draft's revision has moved on then, and the snapshot is out of date.
    /// Returns the complete draft and its revision, `None` for an out of
    /// date snapshot, or an error when a file cannot be read although the
    /// draft is unchanged.
    fn draft_with_files(&self, snapshot: DraftSnapshot) -> Result<Option<(DraftContent, i64)>> {
        let DraftSnapshot { id, mut content, revision, parts, kept: _ } = snapshot;
        for (filename, mime, inline_cid, reduce_file_size, hash) in parts {
            let data = match self.blobs.get(&ContentHash::from_slice(&hash)?) {
                Ok(data) => data,
                Err(e) if is_missing_file(&e) && self.draft_revision_now(id)? != Some(revision) => {
                    return Ok(None);
                }
                Err(e) => return Err(e),
            };
            content.attachments.push(DraftAttachment { filename, mime, inline_cid, reduce_file_size, data });
        }
        Ok(Some((content, revision)))
    }

    /// The revision a draft is at now.
    ///
    /// Input: the draft id. Returns the revision, or `None` when the draft
    /// no longer exists.
    fn draft_revision_now(&self, id: DraftId) -> Result<Option<i64>> {
        self.read(|conn| {
            Ok(conn.query_row("SELECT revision FROM draft WHERE id = ?1", [id.0], |row| row.get(0)).optional()?)
        })
    }

    /// Saved drafts, most recently edited first.
    pub fn drafts(&self) -> Result<Vec<DraftSummary>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT d.id, d.account_id, d.to_list, d.subject,
                            d.markdown || ' ' || substr(coalesce(d.quoted_text, ''), 1, ?1),
                            d.updated_at, d.in_reply_to, m.thread_id, d.forward_of, f.thread_id
                     FROM draft d LEFT JOIN message m ON m.id = d.in_reply_to
                                  LEFT JOIN message f ON f.id = d.forward_of
                     ORDER BY d.updated_at DESC, d.id DESC",
            )?;
            let rows = stmt
                .query_map([QUOTED_PREVIEW_CHARS], |row| {
                    let markdown: String = row.get(4)?;
                    Ok(DraftSummary {
                        id: DraftId(row.get(0)?),
                        account: AccountId(row.get(1)?),
                        to: lines(&row.get::<_, String>(2)?),
                        subject: row.get(3)?,
                        preview: markdown
                            .split_whitespace()
                            .collect::<Vec<_>>()
                            .join(" ")
                            .chars()
                            .take(PREVIEW_CHARS)
                            .collect(),
                        updated_at: row.get(5)?,
                        in_reply_to: row.get::<_, Option<i64>>(6)?.map(|id| id as DocId),
                        reply_thread: row.get(7)?,
                        forward_of: row.get::<_, Option<i64>>(8)?.map(|id| id as DocId),
                        forward_thread: row.get(9)?,
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Delete a saved draft and its attachments.
    ///
    /// Input: the draft id, also of one without an account
    /// ([`Store::left_drafts`]). Its files go too unless something else uses
    /// them; a failure there is logged, not returned, as the draft is gone
    /// by then. Returns true if it existed.
    pub fn delete_draft(&self, id: DraftId) -> Result<bool> {
        let (existed, hashes) = self.write(|tx| delete_draft_rows(tx, id))?;
        for hash in hashes {
            self.discard_blob_if_unused(&hash);
        }
        Ok(existed)
    }
}

/// A draft as one read of the database found it, before its attachment
/// files are read.
struct DraftSnapshot {
    /// The draft.
    id: DraftId,
    /// Its content, without attachments.
    content: DraftContent,
    /// The revision this content is.
    revision: i64,
    /// File name, MIME type, inline content id, "reduce file size" choice and
    /// stored content hash of each attachment, in order.
    parts: Vec<DraftPart>,
    /// What else the same row holds.
    kept: DraftKept,
}

/// The columns of a draft's row beside its content, as stored.
#[derive(Debug, Clone)]
struct DraftKept {
    /// The message a forward was started from.
    forward_of: Option<DocId>,
    /// The stored signing requirement of the cancelled message it is.
    cancelled_sign: Option<String>,
    /// The signature that message had after its quoted original.
    cancelled_footer: Option<String>,
    /// The Message-ID that message was anchored to in its conversation.
    cancelled_anchor: Option<String>,
    /// The smaller copies that message had of its pictures.
    sent_copies: Vec<CopyRow>,
}

/// One version of a saved draft, with what it keeps of the outbox message
/// it was made from. See [`Store::draft_version`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DraftVersion {
    /// The draft's content, with its attachments.
    pub content: DraftContent,
    /// The revision this content is; every save moves it on.
    pub revision: i64,
    /// The message a forward was started from, if the store links one.
    pub forward_of: Option<DocId>,
    /// As [`Store::draft_cancelled_sign`] returns it.
    pub cancelled_sign: Option<Option<crate::OutgoingSigning>>,
    /// As [`Store::draft_cancelled_footer`] returns it.
    pub cancelled_footer: Option<String>,
    /// The Message-ID the cancelled message was anchored to in its
    /// conversation, while the draft is still that message.
    pub cancelled_anchor: Option<String>,
    /// The smaller copies the cancelled message had of the draft's pictures,
    /// while the draft is still that message.
    pub sent_copies: Vec<SentCopy>,
}

/// One attachment of a draft as read from the table, without its bytes: file
/// name, MIME type, inline content id, "reduce file size" choice and stored
/// content hash.
type DraftPart = (String, String, Option<String>, bool, Vec<u8>);

/// Whether an error is a stored file that does not exist.
///
/// Input: the error. Returns true for an I/O error of kind "not found".
pub(crate) fn is_missing_file(error: &StoreError) -> bool {
    matches!(error, StoreError::Io { source, .. } if source.kind() == std::io::ErrorKind::NotFound)
}

/// A draft waiting to be uploaded to the server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DraftUpload {
    /// The draft.
    pub id: DraftId,
    /// The Message-ID its versions are uploaded under.
    pub message_id: String,
    /// The revision of the content when it was listed. The upload acknowledges
    /// the revision [`Store::draft_to_upload`] returns, which may be newer.
    pub revision: i64,
}

/// A sent or discarded draft to remove from the server, as
/// [`Store::pending_draft_removal`] read it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DraftRemoval {
    /// The server copies known to be the draft's own.
    pub copies: Vec<DraftCopy>,
    /// Whether everything with the draft's `Message-ID` goes: its copies
    /// were made before the store kept them, and none is known. With no
    /// known copy and this false, the draft has nothing on the server.
    pub every_version_is_own: bool,
}

impl Store {
    /// Drafts of an account whose saved content has not been uploaded yet.
    pub fn drafts_to_upload(&self, account: AccountId) -> Result<Vec<DraftUpload>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT id, message_id, revision FROM draft
                 WHERE account_id = ?1 AND dirty = 1 AND message_id IS NOT NULL ORDER BY id",
            )?;
            let rows = stmt
                .query_map([account.0], |row| {
                    Ok(DraftUpload { id: DraftId(row.get(0)?), message_id: row.get(1)?, revision: row.get(2)? })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Record that a draft's content was uploaded.
    ///
    /// Inputs: the draft and the revision the upload was made from. If the
    /// draft was saved again meanwhile (even within the same second, or to
    /// move it to another account) it stays marked for upload. Returns true
    /// when the draft is now up to date on the server.
    pub fn mark_draft_uploaded(&self, id: DraftId, revision: i64) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute("UPDATE draft SET dirty = 0 WHERE id = ?1 AND revision = ?2", params![id.0, revision])? > 0)
        })
    }

    /// Message-IDs of drafts that were sent or discarded and must still be
    /// removed from the server.
    pub fn draft_tombstones(&self, account: AccountId) -> Result<Vec<String>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached("SELECT message_id FROM draft_tombstone WHERE account_id = ?1")?;
            let rows = stmt.query_map([account.0], |row| row.get(0))?.collect::<rusqlite::Result<Vec<String>>>()?;
            Ok(rows)
        })
    }

    /// What is known now of a sent or discarded draft that must still be
    /// removed from the server.
    ///
    /// Inputs: the account and the draft's `Message-ID`. Returns the copies
    /// that are its own, read in one snapshot with whether the removal is
    /// still pending; `None` when it is not (another pass did it).
    pub fn pending_draft_removal(&self, account: AccountId, message_id: &str) -> Result<Option<DraftRemoval>> {
        self.read(|conn| {
            let tx = conn.unchecked_transaction()?;
            let unrecorded: Option<bool> = tx
                .query_row(
                    "SELECT copies_unrecorded FROM draft_tombstone WHERE account_id = ?1 AND message_id = ?2",
                    params![account.0, message_id],
                    |row| row.get(0),
                )
                .optional()?;
            let Some(unrecorded) = unrecorded else { return Ok(None) };
            let copies = copies_of(&tx, account, message_id)?;
            Ok(Some(DraftRemoval { every_version_is_own: unrecorded && copies.is_empty(), copies }))
        })
    }

    /// Forget a tombstone, and which server copies were the draft's, once
    /// they are gone from the server.
    ///
    /// Inputs: the account and the draft's `Message-ID`. The copies stay
    /// known while a draft has that id (one moved away and back).
    pub fn clear_draft_tombstone(&self, account: AccountId, message_id: &str) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "DELETE FROM draft_tombstone WHERE account_id = ?1 AND message_id = ?2",
                params![account.0, message_id],
            )?;
            tx.execute(
                "DELETE FROM draft_copy WHERE account_id = ?1 AND message_id = ?2
                 AND NOT EXISTS (SELECT 1 FROM draft WHERE account_id = ?1 AND message_id = ?2)",
                params![account.0, message_id],
            )?;
            Ok(())
        })
    }
}

/// Write a draft's rows in a transaction: create it or replace its content.
///
/// Inputs: the transaction, the id of an existing draft (or `None` for a
/// new one), the content, the blob hashes of its attachments (already
/// stored, in order) and the current time in Unix seconds. Returns the
/// draft's id and the hashes of the attachments it replaced (to remove after
/// the commit when unused), or [`StoreError::NotFound`] when the given id
/// does not exist. An id a sync dropped is created again (see
/// [`Store::save_draft`]).
pub(crate) fn write_draft(
    tx: &Transaction<'_>,
    id: Option<DraftId>,
    content: &DraftContent,
    hashes: &[ContentHash],
    now: i64,
) -> Result<(DraftId, Vec<ContentHash>)> {
    let dropped: Option<(i64, String)> = match id {
        Some(id) => tx
            .query_row("DELETE FROM draft_dropped WHERE draft_id = ?1 RETURNING revision, key", [id.0], |row| {
                Ok((row.get(0)?, row.get(1)?))
            })
            .optional()?,
        None => None,
    };
    let (draft, replaced) = match id.filter(|_| dropped.is_none()) {
        Some(id) => {
            let mut replaced = attachment_hashes(tx, id)?;
            // Moved to another account: the old account's copy goes, as for a discarded draft.
            tx.execute(
                "INSERT OR IGNORE INTO draft_tombstone (account_id, message_id, copies_unrecorded)
                 SELECT account_id, message_id, copies_unrecorded FROM draft
                 WHERE id = ?1 AND account_id <> ?2 AND message_id IS NOT NULL",
                params![id.0, content.account.0],
            )?;
            // The upload replaces any copy the new account still has. Which
            // copies there are the draft's is known of that account alone:
            // none, or what a move away left.
            let unrecorded_there: Option<bool> = tx
                .query_row(
                    "DELETE FROM draft_tombstone WHERE account_id = ?2 AND message_id =
                         (SELECT message_id FROM draft WHERE id = ?1 AND account_id <> ?2)
                     RETURNING copies_unrecorded",
                    params![id.0, content.account.0],
                    |row| row.get(0),
                )
                .optional()?;
            tx.execute(
                "UPDATE draft SET copies_unrecorded = ?3 WHERE id = ?1 AND account_id <> ?2",
                params![id.0, content.account.0, unrecorded_there.unwrap_or(false)],
            )?;
            // A save that changes nothing (a window opened and closed)
            // leaves the draft what came out of the Outbox: how it was
            // to be signed, the signature it had after its original and the
            // smaller copies of its pictures stay with it. Any change makes it a draft
            // like another, sent as the account says then.
            let unchanged = same_as_stored(tx, id, content, hashes)?;
            if !unchanged {
                replaced.extend(drop_sent_copies(tx, id)?);
            }
            let changed = tx.execute(
                "UPDATE draft SET account_id = ?1, to_list = ?2, cc_list = ?3, bcc_list = ?4, subject = ?5,
                                      markdown = ?6, in_reply_to = ?7, updated_at = ?8, dirty = 1,
                                      revision = revision + 1,
                                      cancelled_sign = CASE WHEN ?10 THEN cancelled_sign ELSE NULL END,
                                      cancelled_footer = CASE WHEN ?10 THEN cancelled_footer ELSE NULL END,
                                      cancelled_anchor = CASE WHEN ?10 THEN cancelled_anchor ELSE NULL END
                 WHERE id = ?9",
                params![
                    content.account.0,
                    content.to.join("\n"),
                    content.cc.join("\n"),
                    content.bcc.join("\n"),
                    content.subject,
                    content.markdown,
                    content.in_reply_to.map(|d| d as i64),
                    now,
                    id.0,
                    unchanged
                ],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("draft"));
            }
            tx.execute("DELETE FROM draft_attachment WHERE draft_id = ?1", [id.0])?;
            (id, replaced)
        }
        None => {
            tx.execute(
                "INSERT INTO draft (account_id, to_list, cc_list, bcc_list, subject, markdown, in_reply_to, updated_at,
                                    id, revision, key)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
                params![
                    content.account.0,
                    content.to.join("\n"),
                    content.cc.join("\n"),
                    content.bcc.join("\n"),
                    content.subject,
                    content.markdown,
                    content.in_reply_to.map(|d| d as i64),
                    now,
                    // Only a dropped draft has an id here.
                    id.map(|id| id.0),
                    dropped.as_ref().map_or(0, |(revision, _)| revision + 1),
                    dropped.as_ref().map_or("", |(_, key)| key.as_str())
                ],
            )?;
            let draft = DraftId(tx.last_insert_rowid());
            // A stable Message-ID, so later versions replace this one on the server.
            let message_id = new_draft_message_id(tx, draft, content.account)?;
            tx.execute("UPDATE draft SET message_id = ?2 WHERE id = ?1", params![draft.0, message_id])?;
            (draft, Vec::new())
        }
    };
    tx.execute(
        "UPDATE draft SET from_address = ?2, quoted_html = ?3, quoted_text = ?4, adds_signature = ?5,
                          encrypts = ?6, may_hold_original = ?7
         WHERE id = ?1",
        params![
            draft.0,
            content.from,
            content.quoted.as_ref().map(|quoted| quoted.html.as_str()),
            content.quoted.as_ref().map(|quoted| quoted.text.as_str()),
            content.adds_signature,
            content.encrypt,
            content.encrypt && content.may_hold_original
        ],
    )?;
    let mut insert = tx.prepare_cached(
        "INSERT INTO draft_attachment (draft_id, ord, filename, mime, inline_cid, reduce_file_size, content_hash)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
    )?;
    for (ord, (attachment, hash)) in content.attachments.iter().zip(hashes).enumerate() {
        insert.execute(params![
            draft.0,
            ord as i64,
            attachment.filename,
            attachment.mime,
            attachment.inline_cid,
            attachment.reduce_file_size,
            &hash.0[..]
        ])?;
    }
    // The window may have been opened before the message a restored draft
    // answers was downloaded again.
    crate::waiting::tie_draft(tx, draft.0)?;
    Ok((draft, replaced))
}

/// Make a `Message-ID` for a draft that no message has.
///
/// Inputs: the transaction, the draft and its account, whose domain it gets.
/// Returns the id without angle brackets.
pub(crate) fn new_draft_message_id(tx: &Transaction<'_>, draft: DraftId, account: AccountId) -> Result<String> {
    let email: String = tx.query_row("SELECT email FROM account WHERE id = ?1", [account.0], |row| row.get(0))?;
    let domain = email.rsplit_once('@').map_or("localhost", |(_, domain)| domain);
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |now| now.as_nanos());
    let seed = format!("{}:{}:{nanos}:{}", account.0, draft.0, std::process::id());
    Ok(format!("{MESSAGE_ID_PREFIX}{}@{domain}", &blake3::hash(seed.as_bytes()).to_hex()[..24]))
}

/// Whether saving a content over a stored draft changes nothing of the
/// message: the same account, sender, recipients, subject, text, quoted
/// original, message answered and attached files in the same order.
///
/// Inputs: the transaction, the stored draft, the content to save and
/// the blob hashes of its attachments, in order. The choice to add the
/// account's signature counts as the same when it is the stored one, or
/// when the stored draft has none yet and the choice saved gives the
/// message the footer it would have had without one
/// ([`same_footer_as_unchosen`]: a window makes the choice when it
/// opens, from the account's settings; the user ticking the box to the
/// other side is an edit). Returns false for a draft that does not
/// exist.
fn same_as_stored(tx: &Transaction<'_>, id: DraftId, content: &DraftContent, hashes: &[ContentHash]) -> Result<bool> {
    let same_row: Option<bool> = tx
        .query_row(
            "SELECT account_id = ?2 AND to_list = ?3 AND cc_list = ?4 AND bcc_list = ?5 AND subject = ?6
                    AND markdown = ?7 AND in_reply_to IS ?8 AND from_address IS ?9 AND quoted_html IS ?10
                    AND quoted_text IS ?11 AND (adds_signature IS ?12 OR (adds_signature IS NULL AND ?13))
                    AND encrypts = ?14 AND may_hold_original = ?15
             FROM draft WHERE id = ?1",
            params![
                id.0,
                content.account.0,
                content.to.join("\n"),
                content.cc.join("\n"),
                content.bcc.join("\n"),
                content.subject,
                content.markdown,
                content.in_reply_to.map(|d| d as i64),
                content.from,
                content.quoted.as_ref().map(|quoted| quoted.html.as_str()),
                content.quoted.as_ref().map(|quoted| quoted.text.as_str()),
                content.adds_signature,
                same_footer_as_unchosen(tx, content)?,
                content.encrypt,
                content.encrypt && content.may_hold_original
            ],
            |row| row.get(0),
        )
        .optional()?;
    if same_row != Some(true) {
        return Ok(false);
    }
    type StoredFile = (String, String, Option<String>, bool, Vec<u8>);
    let mut stmt = tx.prepare_cached(
        "SELECT filename, mime, inline_cid, reduce_file_size, content_hash FROM draft_attachment
         WHERE draft_id = ?1 ORDER BY ord",
    )?;
    let stored: Vec<StoredFile> = stmt
        .query_map([id.0], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?)))?
        .collect::<rusqlite::Result<_>>()?;
    let same_files = stored.len() == content.attachments.len()
        && stored.iter().zip(content.attachments.iter().zip(hashes)).all(|(old, (new, hash))| {
            old.0 == new.filename
                && old.1 == new.mime
                && old.2 == new.inline_cid
                && old.3 == new.reduce_file_size
                && old.4[..] == hash.0[..]
        });
    Ok(same_files)
}

/// Whether a content's choice to add the account's signature gives the
/// message the same footer as no choice would.
///
/// Inputs: the transaction and the content to save. The choice reaches
/// the message only where the core adds the signature itself: after the
/// quoted original of a forward or a reply, for an account that places
/// its signature at the very end and has one. There, no choice follows
/// the account's switch for that kind of mail (a draft that answers a
/// message is a reply, any other with an original a forward, as the
/// core has it when it builds the message), so a choice equal to that
/// switch changes nothing and the other one does. Everywhere else the
/// signature is part of the text, which is compared by itself. Returns
/// true when the footer is the same, also for a content without a
/// choice.
fn same_footer_as_unchosen(tx: &Transaction<'_>, content: &DraftContent) -> Result<bool> {
    let Some(choice) = content.adds_signature else {
        return Ok(true);
    };
    if content.quoted.is_none() {
        return Ok(true);
    }
    let account: Option<(String, bool, bool, bool)> = tx
        .query_row(
            "SELECT signature, signature_at_end, signature_on_replies, signature_on_forwards
             FROM account WHERE id = ?1",
            [content.account.0],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
        )
        .optional()?;
    let Some((signature, at_end, on_replies, on_forwards)) = account else {
        return Ok(false);
    };
    let unchosen = if content.in_reply_to.is_some() { on_replies } else { on_forwards };
    Ok(!at_end || signature.trim().is_empty() || choice == unchosen)
}

/// Record which stored message a draft answers, in a transaction.
///
/// Inputs: the transaction, the draft, its account and the `Message-ID` it
/// answers. Does nothing when no such message is stored. Returns an error
/// only when the update fails.
pub(crate) fn set_reply_target(tx: &Transaction<'_>, draft: DraftId, account: AccountId, answers: &str) -> Result<()> {
    tx.execute(
        "UPDATE draft SET in_reply_to = (SELECT id FROM message WHERE account_id = ?2 AND message_id = ?3 ORDER BY id LIMIT 1)
         WHERE id = ?1 AND EXISTS (SELECT 1 FROM message WHERE account_id = ?2 AND message_id = ?3)",
        params![draft.0, account.0, answers],
    )?;
    Ok(())
}

/// Record which stored message a draft forwards, in a transaction.
///
/// Inputs: the transaction, the draft, its account and the `Message-ID`
/// of the forwarded message. Does nothing when no such message is
/// stored. Returns an error only when the update fails.
pub(crate) fn set_forward_target(
    tx: &Transaction<'_>,
    draft: DraftId,
    account: AccountId,
    forwarded: &str,
) -> Result<()> {
    tx.execute(
        "UPDATE draft SET forward_of = (SELECT id FROM message WHERE account_id = ?2 AND message_id = ?3 ORDER BY id LIMIT 1)
         WHERE id = ?1 AND EXISTS (SELECT 1 FROM message WHERE account_id = ?2 AND message_id = ?3)",
        params![draft.0, account.0, forwarded],
    )?;
    Ok(())
}

/// Delete a draft's rows in a transaction, remembering its server copy.
///
/// Inputs: the transaction and the draft id, also of one without an account
/// ([`Store::left_drafts`]), which no server has. Returns whether it existed and
/// the blob hashes of its attachments (to remove after the commit when unused).
pub(crate) fn delete_draft_rows(tx: &Transaction<'_>, id: DraftId) -> Result<(bool, Vec<ContentHash>)> {
    if let Some(left) = take_left_draft(tx, id)? {
        return Ok((true, left.files));
    }
    let mut hashes = attachment_hashes(tx, id)?;
    hashes.extend(drop_sent_copies(tx, id)?);
    // The server may hold a copy: remember to remove it.
    tx.execute(
        "INSERT OR IGNORE INTO draft_tombstone (account_id, message_id, copies_unrecorded)
         SELECT account_id, message_id, copies_unrecorded FROM draft WHERE id = ?1 AND message_id IS NOT NULL",
        [id.0],
    )?;
    let existed = tx.execute("DELETE FROM draft WHERE id = ?1", [id.0])? > 0;
    // One a sync dropped is over now too: a late save must not bring it back.
    tx.execute("DELETE FROM draft_dropped WHERE draft_id = ?1", [id.0])?;
    Ok((existed, hashes))
}

/// The blob hashes of a draft's attachments.
///
/// Inputs: the transaction and the draft id. Returns the hashes.
pub(crate) fn attachment_hashes(tx: &Transaction<'_>, id: DraftId) -> Result<Vec<ContentHash>> {
    let mut stmt = tx.prepare_cached("SELECT content_hash FROM draft_attachment WHERE draft_id = ?1")?;
    let rows = stmt.query_map([id.0], |row| row.get::<_, Vec<u8>>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
    rows.iter().map(|hash| ContentHash::from_slice(hash)).collect()
}

/// Split a stored address list into its lines.
///
/// Input: the stored text. Returns the non-empty lines.
pub(crate) fn lines(text: &str) -> Vec<String> {
    text.lines().filter(|line| !line.is_empty()).map(String::from).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A draft with one attachment holding `data`.
    fn content(account: AccountId, subject: &str, data: &[u8]) -> DraftContent {
        DraftContent {
            account,
            from: None,
            to: vec!["a@x.io".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: subject.into(),
            markdown: "Hello".into(),
            in_reply_to: None,
            quoted: None,
            attachments: vec![DraftAttachment {
                filename: "a.txt".into(),
                mime: "text/plain".into(),
                inline_cid: None,
                reduce_file_size: false,
                data: data.to_vec(),
            }],
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        }
    }

    /// A save that replaces an attachment after a draft was read and before
    /// its files were: that read is skipped for the upload, and the editor
    /// reads the newer version, never a mix of the two.
    #[test]
    fn a_draft_saved_again_while_its_files_are_read_is_read_whole_or_skipped() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let id = store.save_draft(None, &content(account, "Old", b"old file"), 1).unwrap();

        let stale = store.draft_snapshot(id, Some(account)).unwrap().unwrap();
        store.save_draft(Some(id), &content(account, "New", b"new file"), 2).unwrap();
        assert!(store.draft_with_files(stale).unwrap().is_none());

        let stale = store.draft_snapshot(id, None).unwrap().unwrap();
        store.save_draft(Some(id), &content(account, "Newer", b"newer file"), 3).unwrap();
        assert!(store.draft_with_files(stale).unwrap().is_none());
        let (uploaded, revision) = store.draft_to_upload(id, account).unwrap().unwrap();
        assert_eq!((uploaded.subject.as_str(), uploaded.attachments[0].data.as_slice()), ("Newer", &b"newer file"[..]));
        assert!(store.mark_draft_uploaded(id, revision).unwrap());
        assert_eq!(store.draft(id).unwrap(), uploaded);

        let stale = store.draft_snapshot(id, Some(account)).unwrap().unwrap();
        assert!(store.delete_draft(id).unwrap());
        assert!(store.draft_with_files(stale).unwrap().is_none());
    }

    /// A file missing from an unchanged draft is an error, not a skip.
    #[test]
    fn a_file_missing_from_an_unchanged_draft_is_an_error() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let id = store.save_draft(None, &content(account, "Hi", b"lost file"), 1).unwrap();
        store.blobs.remove(&ContentHash::of(b"lost file")).unwrap();
        assert!(matches!(store.draft_to_upload(id, account), Err(StoreError::Io { .. })));
        assert!(matches!(store.draft(id), Err(StoreError::Io { .. })));
    }
}
