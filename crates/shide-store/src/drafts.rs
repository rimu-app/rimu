//! Drafts being written, saved so nothing is lost when a window closes.

use rusqlite::{params, OptionalExtension, Transaction};
use shide_model::DocId;

use crate::blobs::ContentHash;
use crate::db::Store;
use crate::error::{Result, StoreError};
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
    /// The file's bytes.
    pub data: Vec<u8>,
}

/// The content of a draft.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DraftContent {
    /// The account to send from.
    pub account: AccountId,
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
    /// Attached files, in order.
    pub attachments: Vec<DraftAttachment>,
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
    /// Start of the body, whitespace collapsed.
    pub preview: String,
    /// When the draft was last saved, Unix seconds.
    pub updated_at: i64,
}

/// Characters of the body kept in a draft's list preview.
const PREVIEW_CHARS: usize = 200;

impl Store {
    /// Save a draft, creating it or replacing its content.
    ///
    /// Inputs: the id of an existing draft (or `None` for a new one), the
    /// content and the current time in Unix seconds. Attachment bytes go to
    /// the blob store. Returns the draft's id, or [`StoreError::NotFound`]
    /// when the given id does not exist (for example because it was sent).
    pub fn save_draft(&self, id: Option<DraftId>, content: &DraftContent, now: i64) -> Result<DraftId> {
        let mut hashes = Vec::with_capacity(content.attachments.len());
        for attachment in &content.attachments {
            hashes.push(self.blobs.put(&attachment.data)?);
        }
        let (draft, replaced) = self.write(|tx| {
            let fields = params![
                content.account.0,
                content.to.join("\n"),
                content.cc.join("\n"),
                content.bcc.join("\n"),
                content.subject,
                content.markdown,
                content.in_reply_to.map(|d| d as i64),
                now
            ];
            let (draft, replaced) = match id {
                Some(id) => {
                    let replaced = attachment_hashes(tx, id)?;
                    let changed = tx.execute(
                        "UPDATE draft SET account_id = ?1, to_list = ?2, cc_list = ?3, bcc_list = ?4, subject = ?5,
                                          markdown = ?6, in_reply_to = ?7, updated_at = ?8 WHERE id = ?9",
                        params![
                            content.account.0,
                            content.to.join("\n"),
                            content.cc.join("\n"),
                            content.bcc.join("\n"),
                            content.subject,
                            content.markdown,
                            content.in_reply_to.map(|d| d as i64),
                            now,
                            id.0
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
                        "INSERT INTO draft (account_id, to_list, cc_list, bcc_list, subject, markdown, in_reply_to, updated_at)
                         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
                        fields,
                    )?;
                    (DraftId(tx.last_insert_rowid()), Vec::new())
                }
            };
            let mut insert = tx.prepare_cached(
                "INSERT INTO draft_attachment (draft_id, ord, filename, mime, inline_cid, content_hash)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            )?;
            for (ord, (attachment, hash)) in content.attachments.iter().zip(&hashes).enumerate() {
                insert.execute(params![
                    draft.0,
                    ord as i64,
                    attachment.filename,
                    attachment.mime,
                    attachment.inline_cid,
                    &hash.0[..]
                ])?;
            }
            Ok((draft, replaced))
        })?;
        for hash in replaced {
            self.remove_blob_if_unused(&hash)?;
        }
        Ok(draft)
    }

    /// Load a saved draft with its attachments.
    ///
    /// Input: the draft id. Returns the content or [`StoreError::NotFound`].
    pub fn draft(&self, id: DraftId) -> Result<DraftContent> {
        let (mut content, parts) = self.read(|conn| {
            let content = conn
                .query_row(
                    "SELECT account_id, to_list, cc_list, bcc_list, subject, markdown, in_reply_to FROM draft WHERE id = ?1",
                    [id.0],
                    |row| {
                        Ok(DraftContent {
                            account: AccountId(row.get(0)?),
                            to: lines(&row.get::<_, String>(1)?),
                            cc: lines(&row.get::<_, String>(2)?),
                            bcc: lines(&row.get::<_, String>(3)?),
                            subject: row.get(4)?,
                            markdown: row.get(5)?,
                            in_reply_to: row.get::<_, Option<i64>>(6)?.map(|d| d as DocId),
                            attachments: Vec::new(),
                        })
                    },
                )
                .optional()?
                .ok_or(StoreError::NotFound("draft"))?;
            let mut stmt = conn.prepare_cached(
                "SELECT filename, mime, inline_cid, content_hash FROM draft_attachment WHERE draft_id = ?1 ORDER BY ord",
            )?;
            let parts = stmt
                .query_map([id.0], |row| {
                    Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?, row.get::<_, Option<String>>(2)?, row.get::<_, Vec<u8>>(3)?))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok((content, parts))
        })?;
        for (filename, mime, inline_cid, hash) in parts {
            let data = self.blobs.get(&ContentHash::from_slice(&hash)?)?;
            content.attachments.push(DraftAttachment { filename, mime, inline_cid, data });
        }
        Ok(content)
    }

    /// Saved drafts, most recently edited first.
    pub fn drafts(&self) -> Result<Vec<DraftSummary>> {
        self.read(|conn| {
            let mut stmt = conn
                .prepare_cached("SELECT id, account_id, to_list, subject, markdown, updated_at FROM draft ORDER BY updated_at DESC, id DESC")?;
            let rows = stmt
                .query_map([], |row| {
                    let markdown: String = row.get(4)?;
                    Ok(DraftSummary {
                        id: DraftId(row.get(0)?),
                        account: AccountId(row.get(1)?),
                        to: lines(&row.get::<_, String>(2)?),
                        subject: row.get(3)?,
                        preview: markdown.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(PREVIEW_CHARS).collect(),
                        updated_at: row.get(5)?,
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Delete a saved draft and its attachments.
    ///
    /// Input: the draft id. Returns true if it existed.
    pub fn delete_draft(&self, id: DraftId) -> Result<bool> {
        let (existed, hashes) = self.write(|tx| {
            let hashes = attachment_hashes(tx, id)?;
            let existed = tx.execute("DELETE FROM draft WHERE id = ?1", [id.0])? > 0;
            Ok((existed, hashes))
        })?;
        for hash in hashes {
            self.remove_blob_if_unused(&hash)?;
        }
        Ok(existed)
    }
}

/// The blob hashes of a draft's attachments.
///
/// Inputs: the transaction and the draft id. Returns the hashes.
fn attachment_hashes(tx: &Transaction<'_>, id: DraftId) -> Result<Vec<ContentHash>> {
    let mut stmt = tx.prepare_cached("SELECT content_hash FROM draft_attachment WHERE draft_id = ?1")?;
    let rows = stmt.query_map([id.0], |row| row.get::<_, Vec<u8>>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
    rows.iter().map(|hash| ContentHash::from_slice(hash)).collect()
}

/// Split a stored address list into its lines.
///
/// Input: the stored text. Returns the non-empty lines.
fn lines(text: &str) -> Vec<String> {
    text.lines().filter(|line| !line.is_empty()).map(String::from).collect()
}
