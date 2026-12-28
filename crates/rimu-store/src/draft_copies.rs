//! Which server copies are a local draft's own, and what becomes of a draft
//! that another mail client changed.
//!
//! A draft is one message with many versions: every save in any client is a
//! new server copy, often under the same `Message-ID`. The store remembers
//! which copies a local draft was opened from or uploaded as (`draft_copy`).
//! Any other copy was written elsewhere: it is listed like other mail and
//! never deleted for the local draft.

use rusqlite::{params, OptionalExtension, Transaction};

use crate::attached_files::drop_sent_copies;
use crate::blobs::ContentHash;
use crate::db::Store;
use crate::drafts::{attachment_hashes, new_draft_message_id, DraftId};
use crate::error::Result;
use crate::types::{AccountId, Flags, MailboxId};
use rimu_model::DocId;

/// Where a server copy is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CopyPlace {
    /// The mailbox.
    pub mailbox: MailboxId,
    /// The mailbox's UIDVALIDITY the UID belongs to.
    pub uidvalidity: u32,
    /// The copy's UID.
    pub uid: u32,
}

/// A server copy that holds a version of a local draft.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DraftCopy {
    /// Where it is; `None` while that is unknown and once it was deleted.
    pub place: Option<CopyPlace>,
    /// The hash of the message as it was uploaded or downloaded.
    pub content_hash: ContentHash,
}

/// Row id of a [`DraftCopy`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DraftCopyId(i64);

/// A draft unchanged since its last upload, at one revision.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnchangedDraft {
    /// The draft.
    pub id: DraftId,
    /// Its revision.
    pub revision: i64,
    /// The `Message-ID` its versions share.
    pub message_id: String,
}

/// What [`Store::settle_drafts`] did and left to ask the server.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SettledDrafts {
    /// Drafts dropped or given a new `Message-ID`.
    pub changed: usize,
    /// Drafts whose current copy is not stored here (any more), each with
    /// the copy's UID. When the server has not got it either, the draft was
    /// deleted there.
    pub missing: Vec<(UnchangedDraft, u32)>,
}

/// SQL condition that is true for a copy of a message that lists leave out
/// because the local draft is shown instead: one of the draft's own copies
/// ([`DraftCopy`]), also while the draft's removal from the server is
/// pending. A copy in Sent or the Inbox is never left out. For a draft from
/// before the store kept its copies, every message with its `Message-ID`
/// counts until a sync recognised them.
///
/// Inputs: the aliases of the `message` and `mailbox` tables in the
/// surrounding query. Returns the condition text, never NULL.
pub(crate) fn shown_as_local_draft(message: &str, mailbox: &str) -> String {
    let without_copies = |table: &str| {
        format!(
            "{message}.message_id IN (
                 SELECT d.message_id FROM {table} d
                 WHERE d.message_id IS NOT NULL
                   AND NOT EXISTS (SELECT 1 FROM draft_copy c
                                   WHERE c.account_id = d.account_id AND c.message_id = d.message_id))"
        )
    };
    format!(
        "(coalesce({mailbox}.role, '') NOT IN ('sent', 'inbox')
          AND ({message}.content_hash IN (SELECT content_hash FROM draft_copy) OR {} OR {}))",
        without_copies("draft"),
        without_copies("draft_tombstone")
    )
}

impl Store {
    /// The server copies of a draft, oldest first.
    ///
    /// Inputs: the account and the draft's `Message-ID` (a sent or discarded
    /// draft keeps them until its copies are removed). Returns none for a
    /// draft that was never uploaded, or not since the store keeps them.
    pub fn draft_copies(&self, account: AccountId, message_id: &str) -> Result<Vec<DraftCopy>> {
        self.read(|conn| copies_of(conn, account, message_id))
    }

    /// Remember a version of a draft that is about to be uploaded.
    ///
    /// Inputs: the draft, its account and `Message-ID`, and the message's
    /// hash. Call it before the upload, so that the copy is known as the
    /// draft's own even when the answer never arrives. Returns the copy, to
    /// place with [`Store::place_draft_copy`]; `None` when the draft was
    /// deleted, moved to another account or given another `Message-ID`
    /// meanwhile, and must not be uploaded so.
    pub fn add_draft_copy(
        &self,
        draft: DraftId,
        account: AccountId,
        message_id: &str,
        hash: ContentHash,
    ) -> Result<Option<DraftCopyId>> {
        self.write(|tx| {
            let added = tx.execute(
                "INSERT INTO draft_copy (account_id, message_id, content_hash)
                 SELECT account_id, message_id, ?4 FROM draft WHERE id = ?1 AND account_id = ?2 AND message_id = ?3",
                params![draft.0, account.0, message_id, &hash.0[..]],
            )?;
            Ok((added > 0).then(|| DraftCopyId(tx.last_insert_rowid())))
        })
    }

    /// Record where the server put a copy.
    ///
    /// Inputs: the copy and its place. Does nothing when the copy is
    /// forgotten already.
    pub fn place_draft_copy(&self, copy: DraftCopyId, place: CopyPlace) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE draft_copy SET mailbox_id = ?2, uidvalidity = ?3, uid = ?4 WHERE id = ?1",
                params![copy.0, place.mailbox.0, place.uidvalidity, place.uid],
            )?;
            Ok(())
        })
    }

    /// Record that copies of drafts were deleted from the server.
    ///
    /// Inputs: the mailbox and the UIDs that were deleted there, and whether
    /// to forget the stored copies too (the server really expunged them),
    /// so that they are gone here without waiting for the mailbox to be
    /// synced; the message is purged with the other orphans at the end of a
    /// sync pass. What the versions were stays known, as Gmail keeps them
    /// elsewhere.
    pub fn draft_copies_deleted(&self, mailbox: MailboxId, uids: &[u32], forget_stored: bool) -> Result<()> {
        self.write(|tx| {
            for uid in uids {
                tx.execute(
                    "UPDATE draft_copy SET mailbox_id = NULL, uidvalidity = NULL, uid = NULL
                     WHERE mailbox_id = ?1 AND uid = ?2",
                    params![mailbox.0, uid],
                )?;
                if forget_stored {
                    tx.execute(
                        "DELETE FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2",
                        params![mailbox.0, uid],
                    )?;
                }
            }
            Ok(())
        })
    }

    /// Whether a message with a draft's `Message-ID` is in the Sent mailbox:
    /// another client sent the draft.
    ///
    /// Inputs: the account and the `Message-ID`. Returns true when such a
    /// message is stored.
    pub fn draft_was_sent(&self, account: AccountId, message_id: &str) -> Result<bool> {
        self.read(|conn| Ok(sent_at(conn, account, message_id)?.is_some()))
    }

    /// Give a draft a `Message-ID` of its own, so that it is a message apart
    /// from the version another client wrote or sent under the old one.
    ///
    /// Inputs: the draft, the account and the `Message-ID` it is expected to
    /// have. Its server copies stay its own. It is marked for upload.
    /// Returns the new `Message-ID`, or `None` (nothing changed) when the
    /// draft is gone, moved or has another one already.
    pub fn separate_draft(&self, draft: DraftId, account: AccountId, message_id: &str) -> Result<Option<String>> {
        self.write(|tx| separate(tx, draft, account, message_id))
    }

    /// Drafts from before the store kept their server copies that are
    /// unchanged since their upload.
    ///
    /// Input: the account. Returns them, oldest first.
    pub fn drafts_without_copies(&self, account: AccountId) -> Result<Vec<UnchangedDraft>> {
        Ok(self.unchanged_drafts(account)?.into_iter().filter(|(_, has_copies)| !has_copies).map(|(d, _)| d).collect())
    }

    /// The stored messages of a mailbox with a draft's `Message-ID`.
    ///
    /// Inputs: the mailbox and the `Message-ID`. Returns each copy's message
    /// and UID, without those marked deleted.
    pub fn draft_versions_in(&self, mailbox: MailboxId, message_id: &str) -> Result<Vec<(DocId, u32)>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT m.id, mm.uid FROM message m JOIN mailbox_message mm ON mm.message_id = m.id
                 WHERE m.account_id = (SELECT account_id FROM mailbox WHERE id = ?1) AND m.message_id = ?2
                   AND mm.mailbox_id = ?1 AND mm.uid > 0 AND mm.flags & ?3 = 0 ORDER BY mm.uid",
            )?;
            let rows = stmt
                .query_map(params![mailbox.0, message_id, Flags::DELETED.0], |row| {
                    Ok((row.get::<_, i64>(0)? as DocId, row.get(1)?))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Give a draft that has none an address to send from.
    ///
    /// Inputs: the draft and the address, as its copy on the server has it. It
    /// is not a change to upload.
    pub fn choose_draft_sender(&self, draft: DraftId, email: &str) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE draft SET from_address = ?2 WHERE id = ?1 AND from_address IS NULL",
                params![draft.0, email],
            )?;
            Ok(())
        })
    }

    /// Take a stored message for a server copy of a draft.
    ///
    /// Inputs: the draft and the message. Does nothing when either is gone.
    pub fn recognise_draft_copy(&self, draft: DraftId, message: DocId) -> Result<()> {
        self.write(|tx| {
            let message_id: Option<String> = tx
                .query_row("SELECT message_id FROM draft WHERE id = ?1", [draft.0], |row| row.get(0))
                .optional()?
                .flatten();
            match message_id {
                Some(message_id) => adopt_copy(tx, &message_id, message),
                None => Ok(()),
            }
        })
    }

    /// Bring the unchanged drafts of an account in line with what other
    /// clients did, after its Drafts mailbox was synced.
    ///
    /// Inputs: the account and its Drafts mailbox. Only drafts without
    /// unsent changes ([`DraftId`] rows not marked for upload) are touched;
    /// nothing in them is lost, since the server got it. In this order, for
    /// each of them:
    ///
    /// - A message with its `Message-ID` is in Sent: the draft is dropped,
    ///   or kept as a message of its own ([`Store::separate_draft`]) when it
    ///   was saved or uploaded here after that message was sent, which can
    ///   then not have what was changed.
    /// - Drafts holds a copy with its `Message-ID` that is newer than its
    ///   own: it is dropped, and that version is listed instead.
    /// - Its own copy is not stored any more: it is returned for the caller
    ///   to ask the server, and then [`Store::drop_unchanged_draft`].
    ///
    /// Before that, a copy the server changed on upload or moved to another
    /// UID (a new UIDVALIDITY) is recognised again. Returns what was done.
    pub fn settle_drafts(&self, account: AccountId, mailbox: MailboxId) -> Result<SettledDrafts> {
        let mut settled = SettledDrafts::default();
        for (draft, has_copies) in self.unchanged_drafts(account)? {
            let (next, files) = self.write(|tx| settle_draft(tx, &draft, account, mailbox, has_copies))?;
            for file in files {
                self.discard_blob_if_unused(&file);
            }
            match next {
                Settlement::Nothing => {}
                Settlement::Changed => settled.changed += 1,
                Settlement::Missing(uid) => settled.missing.push((draft, uid)),
            }
        }
        Ok(settled)
    }

    /// Drop a draft that holds nothing the server did not get, because its
    /// server copy was deleted by another client.
    ///
    /// Input: the draft as it was read. Nothing is removed from the server.
    /// The id stays known: a window that still holds the draft can save it
    /// again ([`Store::save_draft`]). Returns false, changing nothing, when
    /// the draft was saved or deleted meanwhile.
    pub fn drop_unchanged_draft(&self, draft: &UnchangedDraft) -> Result<bool> {
        let dropped = self.write(|tx| drop_draft(tx, draft))?;
        let existed = dropped.is_some();
        for file in dropped.unwrap_or_default() {
            self.discard_blob_if_unused(&file);
        }
        Ok(existed)
    }

    /// The drafts of an account that are not marked for upload.
    ///
    /// Input: the account. Returns each with whether the store knows server
    /// copies of it, oldest first.
    fn unchanged_drafts(&self, account: AccountId) -> Result<Vec<(UnchangedDraft, bool)>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT d.id, d.revision, d.message_id,
                        EXISTS (SELECT 1 FROM draft_copy c
                                WHERE c.account_id = d.account_id AND c.message_id = d.message_id)
                 FROM draft d WHERE d.account_id = ?1 AND d.dirty = 0 AND d.message_id IS NOT NULL ORDER BY d.id",
            )?;
            let rows = stmt
                .query_map([account.0], |row| {
                    let draft =
                        UnchangedDraft { id: DraftId(row.get(0)?), revision: row.get(1)?, message_id: row.get(2)? };
                    Ok((draft, row.get(3)?))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }
}

/// [`Store::draft_copies`] on a connection.
///
/// Inputs and return value: the same, after the connection.
pub(crate) fn copies_of(conn: &rusqlite::Connection, account: AccountId, message_id: &str) -> Result<Vec<DraftCopy>> {
    let mut stmt = conn.prepare_cached(
        "SELECT mailbox_id, uidvalidity, uid, content_hash FROM draft_copy
         WHERE account_id = ?1 AND message_id = ?2 ORDER BY id",
    )?;
    let rows = stmt
        .query_map(params![account.0, message_id], |row| {
            let place: (Option<i64>, Option<u32>, Option<u32>) = (row.get(0)?, row.get(1)?, row.get(2)?);
            Ok((place, row.get::<_, Vec<u8>>(3)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    rows.into_iter()
        .map(|(place, hash)| {
            let place = match place {
                (Some(mailbox), Some(uidvalidity), Some(uid)) => {
                    Some(CopyPlace { mailbox: MailboxId(mailbox), uidvalidity, uid })
                }
                // The mailbox was deleted, or the place never known.
                (None, _, _) | (_, None, _) | (_, _, None) => None,
            };
            Ok(DraftCopy { place, content_hash: ContentHash::from_slice(&hash)? })
        })
        .collect()
}

/// What [`settle_draft`] found for one draft.
enum Settlement {
    /// It is as it should be, or was changed meanwhile.
    Nothing,
    /// It was dropped or given a new `Message-ID`.
    Changed,
    /// Its own copy, with this UID, is not stored here.
    Missing(u32),
}

/// [`Store::settle_drafts`] for one draft.
///
/// Inputs: the transaction, the draft as it was read, its account, the
/// Drafts mailbox and whether the store knows server copies of the draft.
/// Returns what was found, with the files a dropped draft leaves.
fn settle_draft(
    tx: &Transaction<'_>,
    draft: &UnchangedDraft,
    account: AccountId,
    mailbox: MailboxId,
    has_copies: bool,
) -> Result<(Settlement, Vec<ContentHash>)> {
    let nothing = (Settlement::Nothing, Vec::new());
    let saved_at: Option<i64> = tx
        .query_row(
            "SELECT max(d.updated_at, coalesce((SELECT max(c.added_at) FROM draft_copy c
                                                WHERE c.account_id = d.account_id AND c.message_id = d.message_id), 0))
             FROM draft d WHERE d.id = ?1 AND d.revision = ?2 AND d.dirty = 0 AND d.message_id = ?3",
            params![draft.id.0, draft.revision, draft.message_id],
            |row| row.get(0),
        )
        .optional()?;
    let Some(saved_at) = saved_at else {
        return Ok(nothing);
    };
    let dropped = |files: Option<Vec<ContentHash>>| (Settlement::Changed, files.unwrap_or_default());
    if let Some(sent_at) = sent_at(tx, account, &draft.message_id)? {
        if sent_at >= saved_at {
            return Ok(dropped(drop_draft(tx, draft)?));
        }
        separate(tx, draft.id, account, &draft.message_id)?;
        return Ok((Settlement::Changed, Vec::new()));
    }
    if !has_copies {
        return Ok(nothing);
    }
    let Some(own) = current_copy(tx, account, &draft.message_id, mailbox)? else {
        return Ok(nothing);
    };
    let newer: bool = tx.query_row(
        "SELECT EXISTS (
             SELECT 1 FROM message m JOIN mailbox_message mm ON mm.message_id = m.id
             WHERE m.account_id = ?1 AND m.message_id = ?2 AND mm.mailbox_id = ?3 AND mm.uid > ?4 AND mm.flags & ?5 = 0
               AND m.content_hash NOT IN (SELECT content_hash FROM draft_copy
                                          WHERE account_id = ?1 AND message_id = ?2))",
        params![account.0, draft.message_id, mailbox.0, own, Flags::DELETED.0],
        |row| row.get(0),
    )?;
    if newer {
        return Ok(dropped(drop_draft(tx, draft)?));
    }
    let stored: bool = tx.query_row(
        "SELECT EXISTS (SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2 AND flags & ?3 = 0)",
        params![mailbox.0, own, Flags::DELETED.0],
        |row| row.get(0),
    )?;
    Ok(if stored { nothing } else { (Settlement::Missing(own), Vec::new()) })
}

/// The UID of a draft's newest own copy in the Drafts mailbox, brought up to
/// date with what the mailbox's sync stored.
///
/// Inputs: the transaction, the account, the draft's `Message-ID` and the
/// mailbox. A copy at a known UID takes the hash of the message stored
/// there (Exchange changes what it is given); one whose UID is unknown, or
/// from before the mailbox was renumbered, is found by its hash. Returns
/// the UID, or `None` when it is not known, and then nothing can be said
/// about the other versions.
fn current_copy(tx: &Transaction<'_>, account: AccountId, message_id: &str, mailbox: MailboxId) -> Result<Option<u32>> {
    let newest: Option<(i64, Vec<u8>, Option<u32>)> = tx
        .query_row(
            "SELECT c.id, c.content_hash,
                    CASE WHEN c.mailbox_id = b.id AND c.uidvalidity = b.uidvalidity THEN c.uid END
             FROM draft_copy c JOIN mailbox b ON b.id = ?3
             WHERE c.account_id = ?1 AND c.message_id = ?2 ORDER BY c.id DESC LIMIT 1",
            params![account.0, message_id, mailbox.0],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .optional()?;
    let Some((copy, hash, uid)) = newest else {
        return Ok(None);
    };
    if let Some(uid) = uid {
        tx.execute(
            "UPDATE draft_copy SET content_hash = m.content_hash
             FROM mailbox_message mm JOIN message m ON m.id = mm.message_id
             WHERE draft_copy.id = ?1 AND mm.mailbox_id = ?2 AND mm.uid = ?3",
            params![copy, mailbox.0, uid],
        )?;
        return Ok(Some(uid));
    }
    let found: Option<u32> = tx
        .query_row(
            "SELECT mm.uid FROM message m JOIN mailbox_message mm ON mm.message_id = m.id
             WHERE m.account_id = ?1 AND m.content_hash = ?2 AND mm.mailbox_id = ?3 AND mm.uid > 0
             ORDER BY mm.uid DESC LIMIT 1",
            params![account.0, hash, mailbox.0],
            |row| row.get(0),
        )
        .optional()?;
    if let Some(uid) = found {
        tx.execute(
            "UPDATE draft_copy SET mailbox_id = ?2, uid = ?3,
                                   uidvalidity = (SELECT uidvalidity FROM mailbox WHERE id = ?2)
             WHERE id = ?1",
            params![copy, mailbox.0, uid],
        )?;
    }
    Ok(found)
}

/// When a message with a draft's `Message-ID` was sent.
///
/// Inputs: the connection, the account and the `Message-ID`. Returns the
/// newest date (0 for one without) of such a message in a Sent mailbox, or
/// `None` when there is none.
pub(crate) fn sent_at(conn: &rusqlite::Connection, account: AccountId, message_id: &str) -> Result<Option<i64>> {
    Ok(conn.query_row(
        "SELECT max(coalesce(m.date, 0)) FROM message m
         JOIN mailbox_message mm ON mm.message_id = m.id JOIN mailbox b ON b.id = mm.mailbox_id
         WHERE m.message_id = ?2 AND m.account_id = ?1 AND b.role = 'sent'",
        params![account.0, message_id],
        |row| row.get(0),
    )?)
}

/// [`Store::separate_draft`] in a transaction.
///
/// Inputs and return value: the same, after the transaction.
fn separate(tx: &Transaction<'_>, draft: DraftId, account: AccountId, message_id: &str) -> Result<Option<String>> {
    let fresh = new_draft_message_id(tx, draft, account)?;
    let changed = tx.execute(
        "UPDATE draft SET message_id = ?4, dirty = 1 WHERE id = ?1 AND account_id = ?2 AND message_id = ?3",
        params![draft.0, account.0, message_id, fresh],
    )?;
    if changed == 0 {
        return Ok(None);
    }
    tx.execute(
        "UPDATE draft_copy SET message_id = ?3 WHERE account_id = ?1 AND message_id = ?2",
        params![account.0, message_id, fresh],
    )?;
    Ok(Some(fresh))
}

/// [`Store::drop_unchanged_draft`] in a transaction.
///
/// Inputs: the transaction and the draft as it was read. Returns the files
/// it leaves (to remove after the commit when unused), or `None` when it
/// was saved or deleted meanwhile.
fn drop_draft(tx: &Transaction<'_>, draft: &UnchangedDraft) -> Result<Option<Vec<ContentHash>>> {
    let mut files = attachment_hashes(tx, draft.id)?;
    let kept = tx.execute(
        "INSERT OR REPLACE INTO draft_dropped (draft_id, revision, key)
         SELECT id, revision, key FROM draft WHERE id = ?1 AND revision = ?2 AND dirty = 0",
        params![draft.id.0, draft.revision],
    )?;
    if kept == 0 {
        return Ok(None);
    }
    files.extend(drop_sent_copies(tx, draft.id)?);
    tx.execute(
        "DELETE FROM draft_copy WHERE (account_id, message_id) = (SELECT account_id, message_id FROM draft WHERE id = ?1)",
        [draft.id.0],
    )?;
    tx.execute("DELETE FROM draft WHERE id = ?1", [draft.id.0])?;
    Ok(Some(files))
}

/// Remember a stored message as a server copy of a draft.
///
/// Inputs: the transaction, the draft's `Message-ID` and the message. Its
/// place is that of its copy in a Drafts mailbox, if it has one. Does
/// nothing when the message is gone.
pub(crate) fn adopt_copy(tx: &Transaction<'_>, message_id: &str, message: DocId) -> Result<()> {
    tx.execute(
        "INSERT INTO draft_copy (account_id, message_id, mailbox_id, uidvalidity, uid, content_hash)
         SELECT m.account_id, ?1, b.id, b.uidvalidity, mm.uid, m.content_hash
         FROM message m
         LEFT JOIN (mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id AND b.role = 'drafts')
                ON mm.message_id = m.id AND mm.uid > 0
         WHERE m.id = ?2 ORDER BY mm.uid DESC LIMIT 1",
        params![message_id, message as i64],
    )?;
    Ok(())
}
