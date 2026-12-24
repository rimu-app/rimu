//! Deleting mail for good, from Trash and Spam only.
//!
//! This destroys mail on the server, so it goes in two steps. A
//! [`DeletionPlan`] lists the exact copies (mailbox, UIDVALIDITY and UIDs)
//! with their number and size, for the question the app asks. The user's yes
//! hands that plan back ([`Store::enqueue_deletion`]), and only the copies
//! named in it are deleted: not mail that came into the mailbox since, and
//! nothing in a mailbox renumbered since or that is not Trash or Spam.
//!
//! The copies leave the local rows at once and wait in the action queue as
//! one batch (see `batches.rs`), which can be undone until each part is
//! claimed for sending. The message itself (row, file, search index) stays
//! until the server has deleted it and it has no other copy; the purge at
//! the end of the next sync pass then takes it, as for mail deleted
//! elsewhere. Until then a message whose last copy is being deleted is
//! hidden from conversations and search ([`being_deleted`]).

use std::collections::{BTreeMap, BTreeSet};

use rimu_model::{DocId, DocSet};
use rusqlite::{params, Connection, OptionalExtension, Transaction};

use crate::actions::ActionId;
use crate::batches::{finish_queueing, list, new_batch, BatchKind, QueuedBatch};
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::types::{MailboxId, MailboxRole, ThreadId};

/// Which mail to delete for good.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DeletionScope<'a> {
    /// Everything in these mailboxes (empty Trash or Spam).
    Mailboxes(&'a [MailboxId]),
    /// Messages, each as listed in a mailbox.
    Messages(&'a [(MailboxId, DocId)]),
    /// The messages of conversations that are in a mailbox.
    Threads(&'a [(MailboxId, ThreadId)]),
}

/// The copies to delete in one mailbox.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeletionPart {
    /// The mailbox, a Trash or Spam.
    pub mailbox: MailboxId,
    /// The UIDVALIDITY the UIDs belong to.
    pub uidvalidity: u32,
    /// The UIDs of the copies, ascending.
    pub uids: Vec<u32>,
}

/// Exactly what a deletion would remove, for the user to confirm.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DeletionPlan {
    /// How many messages.
    pub messages: u32,
    /// Their size together, in bytes.
    pub bytes: u64,
    /// Messages left out because the server has not confirmed a move or
    /// label of them yet, or the mailbox's numbering is not known.
    pub skipped: u32,
    /// The copies, by mailbox.
    pub parts: Vec<DeletionPart>,
}

/// A copy of a message besides the one being deleted, as last synced.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OtherCopy {
    /// The deletion whose message it is.
    pub action: ActionId,
    /// The mailbox it is in.
    pub mailbox: MailboxId,
    /// The mailbox's name as the server lists it.
    pub mailbox_name: String,
    /// The mailbox's UIDVALIDITY as last synced, if known.
    pub uidvalidity: Option<u32>,
    /// Its UID there.
    pub uid: u32,
}

/// Whether mail in a mailbox may be deleted for good.
///
/// Input: the mailbox's role. Returns true for Trash and Spam only.
pub fn may_delete_for_good(role: Option<MailboxRole>) -> bool {
    match role {
        Some(MailboxRole::Trash | MailboxRole::Junk) => true,
        Some(
            MailboxRole::Inbox | MailboxRole::Sent | MailboxRole::Drafts | MailboxRole::Archive | MailboxRole::All,
        )
        | None => false,
    }
}

/// SQL condition that is true for a message that has no copy left because
/// its last one is being deleted for good, or was and waits for the purge.
///
/// Input: the alias of the `message` table in the surrounding query.
/// Returns the condition text.
pub(crate) fn being_deleted(alias: &str) -> String {
    format!(
        "(EXISTS (SELECT 1 FROM action da WHERE da.message_id = {alias}.id AND da.kind = 'delete')
          AND NOT EXISTS (SELECT 1 FROM mailbox_message dm WHERE dm.message_id = {alias}.id))"
    )
}

impl Store {
    /// Work out what a deletion would remove, changing nothing.
    ///
    /// Input: the mail to delete. Returns the exact copies with their number
    /// and size, or [`StoreError::NotDeletable`] when a mailbox is not Trash
    /// or Spam and [`StoreError::NotFound`] when it does not exist. A
    /// message with several copies in one mailbox is counted once and loses
    /// all of them there; copies in other mailboxes are not part of it.
    pub fn deletion_plan(&self, scope: DeletionScope<'_>) -> Result<DeletionPlan> {
        self.read(|conn| {
            let tx = conn.unchecked_transaction()?;
            let mut found = Found::default();
            match scope {
                DeletionScope::Mailboxes(mailboxes) => {
                    for mailbox in mailboxes {
                        found.add(&tx, *mailbox, "?2 = 0", 0)?;
                    }
                }
                DeletionScope::Messages(messages) => {
                    for (mailbox, doc_id) in messages {
                        found.add(&tx, *mailbox, "mm.message_id = ?2", *doc_id as i64)?;
                    }
                }
                DeletionScope::Threads(threads) => {
                    for (mailbox, thread) in threads {
                        found.add(
                            &tx,
                            *mailbox,
                            "mm.message_id IN (SELECT id FROM message WHERE thread_id = ?2)",
                            thread.0,
                        )?;
                    }
                }
            }
            Ok(found.plan())
        })
    }

    /// Delete mail for good: at once here, and on the server after the undo
    /// window.
    ///
    /// Inputs: the copies the user confirmed ([`DeletionPlan::parts`]), the
    /// current time in Unix seconds and the undo window in seconds. A copy
    /// that left its mailbox since is passed over, and so is a whole mailbox
    /// that was renumbered since. All in one transaction; nothing is deleted
    /// when any mailbox is not Trash or Spam ([`StoreError::NotDeletable`]).
    /// Returns the batch for [`Store::undo_batch`], with the copies passed
    /// over as `skipped`.
    pub fn enqueue_deletion(&self, parts: &[DeletionPart], now: i64, delay: i64) -> Result<QueuedBatch> {
        self.write(|tx| {
            let batch = new_batch(tx, BatchKind::Delete, now)?;
            let mut skipped = 0;
            for part in parts {
                require_deletable(tx, part.mailbox)?;
                let uids = format!("[{}]", part.uids.iter().map(u32::to_string).collect::<Vec<_>>().join(","));
                let queued = tx.execute(
                    &format!(
                        "INSERT INTO action (account_id, kind, mailbox_id, uid, message_id, prev_flags, not_before,
                                             uidvalidity, batch_id)
                         SELECT b.account_id, 'delete', b.id, mm.uid, mm.message_id, mm.flags, ?4, b.uidvalidity, ?5
                         FROM (SELECT DISTINCT value AS uid FROM json_each(?3)) u
                         CROSS JOIN mailbox b ON b.id = ?1 AND b.uidvalidity = ?2
                         CROSS JOIN mailbox_message mm ON mm.mailbox_id = b.id AND mm.uid = u.uid
                         CROSS JOIN message m ON m.id = mm.message_id
                         WHERE mm.uid > 0 AND NOT {LABEL_PENDING}
                         ORDER BY mm.uid"
                    ),
                    params![part.mailbox.0, part.uidvalidity, uids, now + delay, batch.0],
                )?;
                skipped += part.uids.len().saturating_sub(queued) as u32;
                tx.execute(
                    "DELETE FROM mailbox_message WHERE mailbox_id = ?1
                       AND uid IN (SELECT uid FROM action WHERE batch_id = ?2 AND mailbox_id = ?1)",
                    params![part.mailbox.0, batch.0],
                )?;
            }
            finish_queueing(tx, batch, skipped)
        })
    }

    /// Where else the messages of queued deletions are, as last synced.
    ///
    /// Input: the deletions. Looks at Gmail messages only, which are one
    /// message in all their mailboxes, so deleting one copy could take the
    /// others. Returns the copies by mailbox.
    pub fn other_copies(&self, ids: &[ActionId]) -> Result<Vec<OtherCopy>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT a.id, b.id, b.name, b.uidvalidity, mm.uid
                 FROM action a JOIN message m ON m.id = a.message_id
                 JOIN mailbox_message mm ON mm.message_id = a.message_id JOIN mailbox b ON b.id = mm.mailbox_id
                 WHERE a.id IN (SELECT value FROM json_each(?1)) AND a.state = 'pending'
                   AND m.gm_msgid IS NOT NULL AND mm.uid > 0 AND mm.mailbox_id <> a.mailbox_id
                 ORDER BY b.id, mm.uid",
            )?;
            let rows = stmt
                .query_map([list(ids)], |row| {
                    Ok(OtherCopy {
                        action: ActionId(row.get(0)?),
                        mailbox: MailboxId(row.get(1)?),
                        mailbox_name: row.get(2)?,
                        uidvalidity: row.get(3)?,
                        uid: row.get(4)?,
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// The messages whose last copy is being deleted for good, or was and
    /// that wait for the purge. Search leaves them out.
    pub fn docs_being_deleted(&self) -> Result<DocSet> {
        self.read(|conn| {
            let gone = being_deleted("m");
            let mut stmt = conn.prepare_cached(&format!(
                "SELECT m.id FROM message m WHERE m.id IN (SELECT message_id FROM action WHERE kind = 'delete')
                   AND {gone}"
            ))?;
            let mut rows = stmt.query([])?;
            let mut docs = DocSet::new();
            while let Some(row) = rows.next()? {
                docs.insert(row.get::<_, i64>(0)? as DocId);
            }
            Ok(docs)
        })
    }
}

/// SQL condition that is true for a Gmail message (`m`) with a move or label
/// the server has not confirmed: it may be about to be somewhere else, and
/// there is no UID yet to ask the server about.
const LABEL_PENDING: &str = "(m.gm_msgid IS NOT NULL
    AND EXISTS (SELECT 1 FROM mailbox_message o WHERE o.message_id = m.id AND o.uid <= 0))";

/// Refuse a mailbox whose mail may not be deleted for good.
///
/// Inputs: the connection and the mailbox. Returns its UIDVALIDITY if known,
/// [`StoreError::NotDeletable`] when it is not Trash or Spam, or
/// [`StoreError::NotFound`].
fn require_deletable(conn: &Connection, mailbox: MailboxId) -> Result<Option<u32>> {
    let (role, uidvalidity): (Option<String>, Option<u32>) = conn
        .query_row("SELECT role, uidvalidity FROM mailbox WHERE id = ?1", [mailbox.0], |row| {
            Ok((row.get(0)?, row.get(1)?))
        })
        .optional()?
        .ok_or(StoreError::NotFound("mailbox"))?;
    if !may_delete_for_good(role.as_deref().map(MailboxRole::parse).transpose()?) {
        return Err(StoreError::NotDeletable);
    }
    Ok(uidvalidity)
}

/// The copies found for a plan so far.
#[derive(Default)]
struct Found {
    /// UIDs and UIDVALIDITY by mailbox.
    parts: BTreeMap<i64, (u32, BTreeSet<u32>)>,
    /// Size by message to delete.
    sizes: BTreeMap<i64, u64>,
    /// Messages with a copy that cannot be deleted now.
    blocked: BTreeSet<i64>,
}

impl Found {
    /// Add the copies in one mailbox that fit a condition.
    ///
    /// Inputs: the transaction, the mailbox, the condition on the copy `mm`
    /// (fixed text; `?2` is its parameter) and that parameter. Returns an
    /// error for a mailbox that is not Trash or Spam.
    fn add(&mut self, tx: &Transaction<'_>, mailbox: MailboxId, condition: &str, param: i64) -> Result<()> {
        let uidvalidity = require_deletable(tx, mailbox)?;
        let mut stmt = tx.prepare_cached(&format!(
            "SELECT mm.uid, m.id, m.size, {LABEL_PENDING}
             FROM mailbox_message mm JOIN message m ON m.id = mm.message_id
             WHERE mm.mailbox_id = ?1 AND {condition}"
        ))?;
        let mut rows = stmt.query(params![mailbox.0, param])?;
        while let Some(row) = rows.next()? {
            let (uid, message, size, pending): (i64, i64, i64, bool) =
                (row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?);
            match (uidvalidity, u32::try_from(uid)) {
                (Some(uidvalidity), Ok(uid)) if uid > 0 && !pending => {
                    self.parts.entry(mailbox.0).or_insert((uidvalidity, BTreeSet::new())).1.insert(uid);
                    self.sizes.insert(message, size.max(0) as u64);
                }
                (Some(_) | None, Ok(_) | Err(_)) => {
                    self.blocked.insert(message);
                }
            }
        }
        Ok(())
    }

    /// The plan for the copies found.
    fn plan(self) -> DeletionPlan {
        DeletionPlan {
            messages: self.sizes.len() as u32,
            bytes: self.sizes.values().sum(),
            skipped: self.blocked.iter().filter(|message| !self.sizes.contains_key(message)).count() as u32,
            parts: self
                .parts
                .into_iter()
                .map(|(mailbox, (uidvalidity, uids))| DeletionPart {
                    mailbox: MailboxId(mailbox),
                    uidvalidity,
                    uids: uids.into_iter().collect(),
                })
                .collect(),
        }
    }
}
