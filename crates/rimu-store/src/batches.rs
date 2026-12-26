//! User actions on many messages at once, queued and undone as one.
//!
//! "Mark all as read" on a mailbox may cover tens of thousands of messages.
//! It is one row of `action_batch` (migration 0060), whose id the app keeps,
//! and one `action` row per copy, all written in one transaction by a few
//! statements over the whole set. The rows are ordinary queued actions, so
//! everything that looks after those (sync leaves their copies alone, a
//! renumbered mailbox drops them, later changes to a message wait for earlier
//! ones) holds for them too. What differs is how they are sent: the sync
//! engine takes the due rows of a batch and mailbox together, some hundreds
//! at a time, and records what the server said about them with the functions
//! here, each in one transaction. What was sent stays sent when the
//! connection breaks in the middle, and the rest goes out later.
//!
//! Right before the commands for some rows go out they are claimed
//! ([`Store::claim_batch`]). A claimed row can no longer be taken back, since
//! the server may have carried it out; the claim ends only when the server
//! said that it did not.

use rusqlite::{params, OptionalExtension, Transaction};

use crate::actions::{
    action_from_row, forget_old_done, ActionId, ACTION_COLUMNS, CLAIM, DONE_RETENTION_SECS, REFUSED_PATIENCE_SECS,
    REFUSED_PAUSE_SECS, UNCLAIM,
};
use crate::conversations::Scope;
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::lost_undos;
use crate::types::{Flags, MailboxId, MailboxRole};

/// Row id of a batch of queued actions.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct BatchId(pub i64);

/// What a batch does to its messages.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum BatchKind {
    /// Mark them read.
    MarkRead,
    /// Mark them unread: what undoing a sent [`BatchKind::MarkRead`] queues.
    MarkUnread,
    /// Delete them for good, from Trash or Spam (see `deletions.rs`).
    Delete,
}

impl BatchKind {
    /// Every kind.
    pub const ALL: [BatchKind; 3] = [BatchKind::MarkRead, BatchKind::MarkUnread, BatchKind::Delete];

    /// The name stored in the database.
    fn as_str(self) -> &'static str {
        match self {
            BatchKind::MarkRead => "mark_read",
            BatchKind::MarkUnread => "mark_unread",
            BatchKind::Delete => "delete",
        }
    }

    /// Read a stored name.
    ///
    /// Input: the name. Returns the kind, or [`StoreError::Corrupt`].
    fn parse(name: &str) -> Result<Self> {
        Self::ALL
            .into_iter()
            .find(|kind| kind.as_str() == name)
            .ok_or_else(|| StoreError::Corrupt(format!("batch kind {name:?}")))
    }
}

/// What queueing a batch did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct QueuedBatch {
    /// The batch, for undo and progress; `None` when there was nothing to do.
    pub batch: Option<BatchId>,
    /// Messages it changes.
    pub messages: u32,
    /// Messages left out because the server has not confirmed a move or
    /// label of them yet, so there is no copy of them to act on; for a
    /// deletion, copies that changed since the user was asked.
    pub skipped: u32,
}

/// What undoing a batch did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct BatchUndo {
    /// Copies that are back as they were.
    pub undone: u32,
    /// Copies for which it was too late.
    pub too_late: u32,
}

/// How far a batch has come. The copies in none of the counts are done.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BatchStatus {
    /// What it does.
    pub kind: BatchKind,
    /// Copies it covers, without those undone.
    pub total: u32,
    /// Copies still to be sent (or whose sending was not confirmed).
    pub waiting: u32,
    /// Of those, the ones not sent yet, which undo takes back.
    pub unsent: u32,
    /// Copies the server refused; their local change was rolled back.
    pub refused: u32,
    /// Why the last refused ones were, or what holds the waiting ones up.
    pub last_error: Option<String>,
}

/// Where the queued actions of a batch are sent, as
/// [`Store::batch_to_send`] read it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BatchTarget {
    /// The mailbox of the copies.
    pub mailbox: MailboxId,
    /// Its name as the server lists it.
    pub mailbox_name: String,
    /// What the mailbox is used for now, if it has a special role.
    pub role: Option<MailboxRole>,
    /// The UIDVALIDITY their UIDs belong to; `None` when it is not known.
    pub uidvalidity: Option<u32>,
}

/// Why actions on a renumbered mailbox are dropped, for the user.
pub(crate) const RENUMBERED: &str = "the mailbox was renumbered on the server";

impl Store {
    /// Mark every unread message of a list read now and queue it for the
    /// server as one batch.
    ///
    /// Inputs: what the list is made of, the current time in Unix seconds
    /// and the undo window in seconds. Covers the unread copies the list is
    /// made of at this moment, and nothing that arrives later: snoozed
    /// conversations are left out of an Inbox as they are in its list. A
    /// Gmail message is sent once however many of the list's mailboxes it is
    /// in, and all its copies change, since its flags are the same under
    /// every label. Returns the batch and the number of messages.
    pub fn enqueue_mark_all_read(&self, scope: Scope<'_>, now: i64, delay: i64) -> Result<QueuedBatch> {
        let condition = scope.listing().condition;
        self.write(|tx| {
            let batch = new_batch(tx, BatchKind::MarkRead, now)?;
            let unread = format!("({condition}) AND mm.flags & {} = 0", Flags::SEEN.0);
            tx.execute(
                &format!(
                    "INSERT INTO action (account_id, kind, mailbox_id, uid, message_id, prev_flags, add_flags,
                                         not_before, uidvalidity, batch_id)
                     SELECT b.account_id, 'set_flags', mm.mailbox_id, mm.uid, mm.message_id, mm.flags, ?1, ?2,
                            b.uidvalidity, ?3
                     FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
                     WHERE {unread} AND mm.uid > 0
                     ORDER BY b.account_id, mm.mailbox_id, mm.uid"
                ),
                params![Flags::SEEN.0, now + delay, batch.0],
            )?;
            // One copy of a Gmail message stands for all of them. The index is
            // named because the one on the batch would read all of it each time.
            tx.execute(
                "DELETE FROM action WHERE batch_id = ?1
                   AND EXISTS (SELECT 1 FROM message m WHERE m.id = action.message_id AND m.gm_msgid IS NOT NULL)
                   AND EXISTS (SELECT 1 FROM action e INDEXED BY action_by_message
                               WHERE e.message_id = action.message_id AND e.batch_id = ?1 AND e.id < action.id)",
                [batch.0],
            )?;
            let skipped: u32 = tx.query_row(
                &format!(
                    "SELECT count(DISTINCT mm.message_id)
                     FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
                     WHERE {unread} AND mm.uid <= 0
                       AND NOT EXISTS (SELECT 1 FROM action a INDEXED BY action_by_message
                                       WHERE a.message_id = mm.message_id AND a.batch_id = ?1)"
                ),
                [batch.0],
                |row| row.get(0),
            )?;
            show_seen(tx, &ids_of(tx, batch)?, true)?;
            finish_queueing(tx, batch, skipped)
        })
    }

    /// Undo a batch, as far as that is still possible.
    ///
    /// Inputs: the batch and the current time in Unix seconds. Actions not
    /// sent yet are taken back in one transaction. Read marks that were sent,
    /// or are being sent right now, are undone by queueing the opposite as a
    /// batch of its own, for a day after they were sent. Returns how many
    /// copies are back as they were and for how many it was too late; both
    /// are zero for a batch that is gone or was undone before. A deletion
    /// that was sent, or is being sent, stays.
    pub fn undo_batch(&self, batch: BatchId, now: i64) -> Result<BatchUndo> {
        self.write(|tx| {
            let Some(kind) = kind_of(tx, batch)? else { return Ok(BatchUndo::default()) };
            let unsent = ids_where(tx, "batch_id = ?1 AND state = 'pending' AND claimed = 0", batch)?;
            let sent = ids_where(tx, "batch_id = ?1 AND NOT (state = 'pending' AND claimed = 0)", batch)?;
            revert(tx, kind, &unsent)?;
            let (reversed, too_late) = match kind {
                BatchKind::MarkRead => {
                    let reversed = reverse_seen(tx, &sent, false, now)?;
                    (reversed, sent.len() - reversed)
                }
                BatchKind::MarkUnread => {
                    let reversed = reverse_seen(tx, &sent, true, now)?;
                    (reversed, sent.len() - reversed)
                }
                // The actions of deleted messages go with them at the purge,
                // so what was deleted is counted from the batch.
                BatchKind::Delete => {
                    let gone: i64 =
                        tx.query_row("SELECT total - refused FROM action_batch WHERE id = ?1", [batch.0], |row| {
                            row.get(0)
                        })?;
                    (0, usize::try_from(gone).unwrap_or(0).saturating_sub(unsent.len()))
                }
            };
            let undone = unsent.len() + reversed;
            tx.execute(
                "UPDATE action_batch SET total = max(total - ?2, 0) WHERE id = ?1",
                params![batch.0, undone as i64],
            )?;
            Ok(BatchUndo { undone: undone as u32, too_late: too_late as u32 })
        })
    }

    /// How far a batch has come.
    ///
    /// Input: the batch. Returns its counts, or `None` once it is forgotten
    /// (a day after its last action was sent or dropped).
    pub fn batch_status(&self, batch: BatchId) -> Result<Option<BatchStatus>> {
        self.read(|conn| {
            type Row = (String, u32, u32, u32, u32, Option<String>);
            let row: Option<Row> = conn
                .query_row(
                    "SELECT b.kind, b.total, b.refused,
                            (SELECT count(*) FROM action a WHERE a.batch_id = b.id AND a.state = 'pending'),
                            (SELECT count(*) FROM action a
                             WHERE a.batch_id = b.id AND a.state = 'pending' AND a.claimed = 0),
                            coalesce((SELECT a.last_error FROM action a WHERE a.batch_id = b.id AND a.state = 'pending'
                                        AND a.last_error IS NOT NULL ORDER BY a.id LIMIT 1), b.last_error)
                     FROM action_batch b WHERE b.id = ?1",
                    [batch.0],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?, row.get(5)?)),
                )
                .optional()?;
            let Some((kind, total, refused, waiting, unsent, last_error)) = row else { return Ok(None) };
            Ok(Some(BatchStatus { kind: BatchKind::parse(&kind)?, total, waiting, unsent, refused, last_error }))
        })
    }

    /// Where queued actions of a batch are sent.
    ///
    /// Input: the actions, all on copies in one mailbox and queued under one
    /// UIDVALIDITY. Returns the mailbox as it is stored now, or `None` when
    /// none of them is queued any more. The UIDVALIDITY is the one recorded
    /// with them, or the mailbox's when they have none.
    pub fn batch_to_send(&self, ids: &[ActionId]) -> Result<Option<BatchTarget>> {
        self.read(|conn| {
            let row: Option<(i64, String, Option<u32>, Option<String>)> = conn
                .prepare_cached(
                    "SELECT m.id, m.name, coalesce(a.uidvalidity, m.uidvalidity), m.role
                     FROM action a JOIN mailbox m ON m.id = a.mailbox_id
                     WHERE a.id IN (SELECT value FROM json_each(?1)) AND a.state = 'pending' LIMIT 1",
                )?
                .query_row([list(ids)], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)))
                .optional()?;
            let Some((mailbox, mailbox_name, uidvalidity, role)) = row else { return Ok(None) };
            let role = role.as_deref().map(MailboxRole::parse).transpose()?;
            Ok(Some(BatchTarget { mailbox: MailboxId(mailbox), mailbox_name, role, uidvalidity }))
        })
    }

    /// Take queued actions for sending, right before their commands go out.
    ///
    /// Input: the actions. From here on they cannot be undone, only refused
    /// by the server. Returns those still queued, with the UID each names;
    /// one undone meanwhile is not among them and must not be sent. One
    /// claimed before (its connection broke, or the app quit, before the
    /// server's answer) is returned again.
    pub fn claim_batch(&self, ids: &[ActionId]) -> Result<Vec<(ActionId, u32)>> {
        self.write(|tx| {
            let mut stmt = tx.prepare_cached(&format!(
                "UPDATE action SET claimed = {CLAIM}
                 WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'pending' RETURNING id, uid"
            ))?;
            let rows = stmt
                .query_map([list(ids)], |row| Ok((ActionId(row.get(0)?), row.get(1)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Record that the server carried out queued actions of a batch.
    ///
    /// Input: the actions. They are kept as done for a day, for undo, like
    /// single ones; a deletion stays until its message is purged. Returns
    /// how many were still queued.
    pub fn complete_batch(&self, ids: &[ActionId]) -> Result<usize> {
        self.write(|tx| {
            // Hardly ever any: those of a message with an undo from before.
            let after_undo = tx
                .prepare_cached(&format!(
                    "SELECT {ACTION_COLUMNS} FROM action
                     WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'pending'
                       AND (message_id IN (SELECT message_id FROM lost_undo)
                            OR EXISTS (SELECT 1 FROM action o WHERE o.message_id = action.message_id
                                       AND o.state = 'pending' AND o.reverses IS NOT NULL))"
                ))?
                .query_map([list(ids)], action_from_row)?
                .collect::<rusqlite::Result<Result<Vec<_>>>>()??;
            let done = tx.execute(
                "UPDATE action SET state = 'done', claimed = 0, done_at = unixepoch(), last_error = NULL
                 WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'pending'",
                [list(ids)],
            )?;
            for action in &after_undo {
                lost_undos::note_done(tx, action)?;
            }
            forget_old_done(tx)?;
            Ok(done)
        })
    }

    /// Record that the server refused queued actions of a batch for good.
    ///
    /// Inputs: the actions and the reason for the user. Their local change
    /// is rolled back and the batch keeps their number and the reason
    /// ([`Store::batch_status`]). Returns how many were still queued.
    pub fn reject_batch(&self, ids: &[ActionId], reason: &str) -> Result<usize> {
        self.write(|tx| {
            let mut stmt = tx.prepare_cached(
                "SELECT id, batch_id FROM action
                 WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'pending'",
            )?;
            let queued = stmt
                .query_map([list(ids)], |row| Ok((ActionId(row.get(0)?), row.get::<_, Option<i64>>(1)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            let Some(batch) = queued.iter().find_map(|(_, batch)| *batch).map(BatchId) else { return Ok(0) };
            let Some(kind) = kind_of(tx, batch)? else { return Ok(0) };
            let ids: Vec<ActionId> = queued.iter().map(|(id, _)| *id).collect();
            revert(tx, kind, &ids)?;
            tx.execute(
                "UPDATE action_batch SET refused = refused + ?2, last_error = ?3 WHERE id = ?1",
                params![batch.0, ids.len() as i64, reason],
            )?;
            Ok(ids.len())
        })
    }

    /// Record that the server refused queued actions of a batch for a reason
    /// that may pass.
    ///
    /// Inputs: the actions, the server's reason, whether it refused the first
    /// of their own commands and the current time in Unix seconds. As
    /// [`Store::postpone_action`]: they are due again after a pause, and can
    /// be taken back until then if nothing was changed.
    /// Returns false, changing nothing, once one of them has been refused
    /// for a day: the caller then rejects them ([`Store::reject_batch`]).
    pub fn postpone_batch(&self, ids: &[ActionId], reason: &str, tried: bool, now: i64) -> Result<bool> {
        self.write(|tx| {
            let ids = list(ids);
            let since: Option<i64> = tx.query_row(
                "SELECT min(refused_since) FROM action
                 WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'pending'",
                [&ids],
                |row| row.get(0),
            )?;
            let refused_for = now - since.unwrap_or(now);
            if refused_for >= REFUSED_PATIENCE_SECS {
                return Ok(false);
            }
            let pause = refused_for.clamp(*REFUSED_PAUSE_SECS.start(), *REFUSED_PAUSE_SECS.end());
            tx.execute(
                &format!(
                    "UPDATE action SET attempts = attempts + 1, claimed = {UNCLAIM}, last_error = ?2, refused_since = ?3,
                                       not_before = ?4
                     WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'pending'"
                ),
                params![ids, reason, since.unwrap_or(now), now + pause, tried],
            )?;
            Ok(true)
        })
    }

    /// Record a failed attempt at sending actions of a batch.
    ///
    /// Inputs: the actions and the error text. They stay queued; claimed
    /// ones stay claimed, because the server may have carried them out.
    pub fn retry_batch_later(&self, ids: &[ActionId], error: &str) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE action SET attempts = attempts + 1, last_error = ?2
                 WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'pending'",
                params![list(ids), error],
            )?;
            Ok(())
        })
    }
}

/// Action ids as the JSON array the statements here take them in, one
/// parameter however many there are.
pub(crate) fn list(ids: &[ActionId]) -> String {
    format!("[{}]", ids.iter().map(|id| id.0.to_string()).collect::<Vec<_>>().join(","))
}

/// Start a batch, forgetting old ones that have no actions left.
///
/// Inputs: the transaction, what the batch does and the current time.
/// Returns its id; its actions are inserted next, then [`finish_queueing`].
pub(crate) fn new_batch(tx: &Transaction<'_>, kind: BatchKind, now: i64) -> Result<BatchId> {
    tx.execute(
        "DELETE FROM action_batch WHERE created_at < ?1
           AND NOT EXISTS (SELECT 1 FROM action a WHERE a.batch_id = action_batch.id)",
        [now - DONE_RETENTION_SECS],
    )?;
    tx.execute("INSERT INTO action_batch (kind, created_at) VALUES (?1, ?2)", params![kind.as_str(), now])?;
    Ok(BatchId(tx.last_insert_rowid()))
}

/// Count a batch whose actions were inserted, or drop it when it has none.
///
/// Inputs: the transaction, the batch and the number of messages left out.
/// Returns what the caller is told.
pub(crate) fn finish_queueing(tx: &Transaction<'_>, batch: BatchId, skipped: u32) -> Result<QueuedBatch> {
    let (copies, messages): (u32, u32) = tx.query_row(
        "SELECT count(*), count(DISTINCT message_id) FROM action WHERE batch_id = ?1",
        [batch.0],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    if copies == 0 {
        tx.execute("DELETE FROM action_batch WHERE id = ?1", [batch.0])?;
        return Ok(QueuedBatch { batch: None, messages: 0, skipped });
    }
    tx.execute("UPDATE action_batch SET total = ?2 WHERE id = ?1", params![batch.0, copies])?;
    Ok(QueuedBatch { batch: Some(batch), messages, skipped })
}

/// What a batch does.
///
/// Inputs: the transaction and the batch. Returns `None` when it is gone.
fn kind_of(tx: &Transaction<'_>, batch: BatchId) -> Result<Option<BatchKind>> {
    let name: Option<String> =
        tx.query_row("SELECT kind FROM action_batch WHERE id = ?1", [batch.0], |row| row.get(0)).optional()?;
    name.as_deref().map(BatchKind::parse).transpose()
}

/// Every action of a batch, in the order they are sent.
fn ids_of(tx: &Transaction<'_>, batch: BatchId) -> Result<Vec<ActionId>> {
    ids_where(tx, "batch_id = ?1", batch)
}

/// The actions of a batch that fit a condition, in the order they are sent.
///
/// Inputs: the transaction, the condition (fixed text; `?1` is the batch)
/// and the batch. Returns their ids.
fn ids_where(tx: &Transaction<'_>, condition: &str, batch: BatchId) -> Result<Vec<ActionId>> {
    let mut stmt = tx.prepare_cached(&format!("SELECT id FROM action WHERE {condition} ORDER BY id"))?;
    let rows = stmt.query_map([batch.0], |row| row.get(0).map(ActionId))?.collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows)
}

/// Take back the local change of queued actions of a batch and drop them.
///
/// Inputs: the transaction, what their batch does and the actions. Returns
/// an error if a statement fails.
fn revert(tx: &Transaction<'_>, kind: BatchKind, ids: &[ActionId]) -> Result<()> {
    match kind {
        BatchKind::MarkRead => show_seen(tx, ids, false)?,
        BatchKind::MarkUnread => show_seen(tx, ids, true)?,
        BatchKind::Delete => {
            tx.execute(
                "INSERT OR IGNORE INTO mailbox_message (mailbox_id, uid, message_id, flags, date)
                 SELECT a.mailbox_id, a.uid, a.message_id, a.prev_flags, m.date
                 FROM action a JOIN message m ON m.id = a.message_id
                 WHERE a.id IN (SELECT value FROM json_each(?1))",
                [list(ids)],
            )?;
        }
    }
    tx.execute("DELETE FROM action WHERE id IN (SELECT value FROM json_each(?1))", [list(ids)])?;
    Ok(())
}

/// Show the messages of actions as read or unread.
///
/// Inputs: the transaction, the actions and whether they are read. Only that
/// flag changes, so a star given since stays. The copies acted on change,
/// and every other copy of a Gmail message with them. Returns an error if a
/// statement fails.
fn show_seen(tx: &Transaction<'_>, ids: &[ActionId], seen: bool) -> Result<()> {
    let (add, remove) = if seen { (Flags::SEEN.0, 0) } else { (0, Flags::SEEN.0) };
    let ids = list(ids);
    tx.execute(
        "UPDATE mailbox_message SET flags = (mailbox_message.flags | ?2) & ~?3 FROM action a
         WHERE a.id IN (SELECT value FROM json_each(?1))
           AND mailbox_message.mailbox_id = a.mailbox_id AND mailbox_message.uid = a.uid",
        params![ids, add, remove],
    )?;
    tx.execute(
        "UPDATE mailbox_message SET flags = (flags | ?2) & ~?3
         WHERE flags <> (flags | ?2) & ~?3 AND message_id IN (
             SELECT a.message_id FROM action a JOIN message m ON m.id = a.message_id
             WHERE a.id IN (SELECT value FROM json_each(?1)) AND m.gm_msgid IS NOT NULL)",
        params![ids, add, remove],
    )?;
    Ok(())
}

/// Queue the opposite of read marks that were sent, as a batch of its own.
///
/// Inputs: the transaction, the actions (done, or being sent), whether the
/// messages are to be read now and the current time. A copy that left its
/// mailbox, or that is as wanted already, is passed over. The done actions
/// leave the table, so they are not undone twice; one being sent stays for
/// the server's answer, and its opposite is sent after it. Returns how many
/// copies are changed back.
fn reverse_seen(tx: &Transaction<'_>, ids: &[ActionId], seen: bool, now: i64) -> Result<usize> {
    if ids.is_empty() {
        return Ok(0);
    }
    let kind = if seen { BatchKind::MarkRead } else { BatchKind::MarkUnread };
    let (add, remove) = if seen { (Flags::SEEN.0, 0) } else { (0, Flags::SEEN.0) };
    let opposite = new_batch(tx, kind, now)?;
    let reversed = tx.execute(
        "INSERT INTO action (account_id, kind, mailbox_id, uid, message_id, prev_flags, add_flags, remove_flags,
                             not_before, uidvalidity, batch_id)
         SELECT a.account_id, 'set_flags', a.mailbox_id, a.uid, a.message_id, mm.flags, ?2, ?3, ?4, b.uidvalidity, ?5
         FROM action a JOIN mailbox b ON b.id = a.mailbox_id
         JOIN mailbox_message mm ON mm.mailbox_id = a.mailbox_id AND mm.uid = a.uid AND mm.message_id = a.message_id
         WHERE a.id IN (SELECT value FROM json_each(?1)) AND mm.flags <> (mm.flags | ?2) & ~?3
           AND a.uidvalidity IS b.uidvalidity
         ORDER BY a.id",
        params![list(ids), add, remove, now, opposite.0],
    )?;
    show_seen(tx, &ids_of(tx, opposite)?, seen)?;
    finish_queueing(tx, opposite, 0)?;
    tx.execute("DELETE FROM action WHERE id IN (SELECT value FROM json_each(?1)) AND state = 'done'", [list(ids)])?;
    Ok(reversed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::deletions::DeletionScope;

    /// Every kind is stored under a name that reads back as itself.
    #[test]
    fn every_kind_round_trips() {
        for kind in BatchKind::ALL {
            assert_eq!(BatchKind::parse(kind.as_str()).unwrap(), kind);
        }
        assert!(BatchKind::parse("something newer").is_err());
    }

    /// A mailbox of 30,000 messages, half of them also in Trash, is marked
    /// read and undone, and the Trash emptied and undone, by statements over
    /// the whole set, and the due actions are read without looking through
    /// all of them for each.
    #[test]
    fn a_large_mailbox_is_one_batch() {
        const MESSAGES: i64 = 30_000;
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let trash = store.upsert_mailbox(account, "Trash", Some(MailboxRole::Trash)).unwrap();
        assert!(store.begin_mailbox_generation(trash, 1, false).unwrap());
        store
            .write(|tx| {
                tx.execute("INSERT INTO thread (id, account_id) VALUES (1, ?1)", [account.0])?;
                tx.execute(
                    "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < ?2)
                     INSERT INTO message (id, account_id, content_hash, message_id, thread_id, size, gm_msgid)
                     SELECT i, ?1, CAST(i AS BLOB), i || '@x', 1, 10, i FROM n",
                    params![account.0, MESSAGES],
                )?;
                tx.execute(
                    "INSERT INTO mailbox_message (mailbox_id, uid, message_id) SELECT ?1, id, id FROM message",
                    [inbox.0],
                )?;
                tx.execute(
                    "INSERT INTO mailbox_message (mailbox_id, uid, message_id)
                     SELECT ?1, id, id FROM message WHERE id % 2 = 0",
                    [trash.0],
                )?;
                Ok(())
            })
            .unwrap();
        let started = std::time::Instant::now();
        let queued = store.enqueue_mark_all_read(Scope::Mailbox(inbox), 0, 0).unwrap();
        assert_eq!(i64::from(queued.messages), MESSAGES);
        assert_eq!((store.mailbox_counts(inbox).unwrap().1, store.mailbox_counts(trash).unwrap().1), (0, 0));
        let due = store.due_actions(account, 0).unwrap();
        assert_eq!(due.len() as i64, MESSAGES);
        assert_eq!(i64::from(store.undo_batch(queued.batch.unwrap(), 0).unwrap().undone), MESSAGES);
        assert_eq!(i64::from(store.mailbox_counts(trash).unwrap().1), MESSAGES / 2);
        let plan = store.deletion_plan(DeletionScope::Mailboxes(&[trash])).unwrap();
        assert_eq!((i64::from(plan.messages), plan.bytes as i64), (MESSAGES / 2, MESSAGES / 2 * 10));
        let deletion = store.enqueue_deletion(&plan.parts, 0, 0).unwrap().batch.unwrap();
        assert_eq!(store.mailbox_counts(trash).unwrap(), (0, 0));
        assert_eq!(i64::from(store.undo_batch(deletion, 0).unwrap().undone), MESSAGES / 2);
        // A few seconds here; reading the batch again for every message takes minutes.
        assert!(started.elapsed() < std::time::Duration::from_secs(60), "{:?}", started.elapsed());
    }
}
