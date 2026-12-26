//! Snoozed conversations: left out of the Inbox until a chosen time, then
//! put back at its top with a marker until the user opens them.
//!
//! Snoozing is local to this device; nothing moves on the server. A row of
//! the `snooze` table (migration 0031) is one conversation, in one of two
//! states: snoozed (`returned_at` NULL) or returned (`returned_at` set). The
//! row goes when the conversation is unsnoozed, opened after it returned,
//! moved out of where it is, or gets new mail. See "Snooze" in
//! `docs/architecture.md`.
//!
//! Hiding works on copies: while a conversation is snoozed, the copies of
//! its messages in mailboxes with the Inbox role are invisible to Inbox
//! lists and counts ([`NOT_SNOOZED_INBOX_COPY`]); every other copy (All Mail,
//! a label, Starred, search) is shown as before. The sidebar's counters are
//! left as the triggers keep them, and the snoozed copies are subtracted
//! when they are read, so no trigger has to know about snoozing.

use rusqlite::{params, Connection, OptionalExtension, Transaction};

use crate::conversations::{Conversation, Listing};
use crate::db::Store;
use crate::error::Result;
use crate::query::in_mailboxes_with;
use crate::types::{Flags, MailboxId, MailboxRole, ThreadId};
use crate::waiting::forget_snoozes_of;

/// SQL condition over a copy `mm` in mailbox `b` that is false for an Inbox
/// copy of a message in a snoozed conversation, true otherwise.
///
/// The message is looked up by the copy's `message_id` (not through an
/// alias of the surrounding query), so the condition fits any query over
/// `mailbox_message mm JOIN mailbox b`.
pub(crate) const NOT_SNOOZED_INBOX_COPY: &str = "NOT (b.role IS 'inbox' AND EXISTS (
     SELECT 1 FROM message zm JOIN snooze z ON z.thread_id = zm.thread_id
     WHERE zm.id = mm.message_id AND z.returned_at IS NULL))";

/// SQL condition over a copy `mm` that is true for an Inbox copy of a
/// message in a snoozed conversation: what the Snoozed list shows.
///
/// Returns the condition text.
pub(crate) fn snoozed_inbox_copy() -> String {
    format!(
        "({} AND EXISTS (SELECT 1 FROM message zm JOIN snooze z ON z.thread_id = zm.thread_id
                         WHERE zm.id = mm.message_id AND z.returned_at IS NULL))",
        in_mailboxes_with(&[MailboxRole::Inbox])
    )
}

/// SQL condition over a copy `mm` that is true for an Inbox copy of a
/// message in one of the given conversations.
///
/// Input: the thread ids. Returns the condition text.
pub(crate) fn inbox_copy_in(threads: &[i64]) -> String {
    let list = threads.iter().map(i64::to_string).collect::<Vec<_>>().join(",");
    format!(
        "{} AND EXISTS (SELECT 1 FROM message rm WHERE rm.id = mm.message_id AND rm.thread_id IN ({list}))",
        in_mailboxes_with(&[MailboxRole::Inbox])
    )
}

/// Whether a conversation has a copy of any message in an Inbox, the
/// condition for snoozing it (placeholder copies of moves count).
const HAS_INBOX_COPY: &str = "EXISTS (
     SELECT 1 FROM message m JOIN mailbox_message mm ON mm.message_id = m.id JOIN mailbox b ON b.id = mm.mailbox_id
     WHERE m.thread_id = ?1 AND b.role = 'inbox')";

impl Store {
    /// Snooze a conversation until a time.
    ///
    /// Inputs: the thread and the time it comes back, Unix seconds. A
    /// conversation already snoozed gets the new time; one that came back
    /// and still has its marker is snoozed again. Returns false, changing
    /// nothing, when no message of the conversation has a copy in a mailbox
    /// with the Inbox role (only Inbox mail can be snoozed).
    pub fn snooze_thread(&self, thread: ThreadId, until: i64) -> Result<bool> {
        self.write(|tx| {
            let in_inbox: bool = tx.query_row(&format!("SELECT {HAS_INBOX_COPY}"), [thread.0], |row| row.get(0))?;
            if !in_inbox {
                return Ok(false);
            }
            tx.execute(
                "INSERT INTO snooze (thread_id, until, returned_at) VALUES (?1, ?2, NULL)
                 ON CONFLICT (thread_id) DO UPDATE SET until = excluded.until, returned_at = NULL",
                params![thread.0, until],
            )?;
            forget_snoozes_of(tx, thread.0)?;
            Ok(true)
        })
    }

    /// End a snooze at the user's request: the conversation is back in the
    /// Inbox at once, in its usual place and without the returned marker.
    ///
    /// Input: the thread. Returns the time it was snoozed until (to snooze
    /// it again for undo), or `None` when it was not snoozed; a returned
    /// marker is left alone.
    pub fn unsnooze_thread(&self, thread: ThreadId) -> Result<Option<i64>> {
        self.write(|tx| {
            let until = tx
                .query_row(
                    "DELETE FROM snooze WHERE thread_id = ?1 AND returned_at IS NULL RETURNING until",
                    [thread.0],
                    |row| row.get(0),
                )
                .optional()?;
            if until.is_some() {
                forget_snoozes_of(tx, thread.0)?;
            }
            Ok(until)
        })
    }

    /// Bring back every snoozed conversation whose time has come.
    ///
    /// Input: the current time, Unix seconds. Each snooze with `until` at or
    /// before it becomes returned at `now`, so its conversation is listed
    /// at the top of the Inbox with the marker. A conversation that has no
    /// Inbox copy any more (moved elsewhere by another mail program) has
    /// nothing to come back to: its row is deleted and it is not reported.
    /// Called late (the app was closed), it brings back everything that
    /// fell due meanwhile. Returns one row per conversation that came back,
    /// as the Inbox lists it (its newest Inbox message and that copy's
    /// mailbox), latest snooze time first.
    pub fn return_due_snoozes(&self, now: i64) -> Result<Vec<Conversation>> {
        let returned: Vec<i64> = self.write(|tx| {
            let mut stmt = tx.prepare(
                "UPDATE snooze SET returned_at = ?1 WHERE returned_at IS NULL AND until <= ?1 RETURNING thread_id",
            )?;
            let threads = stmt.query_map([now], |row| row.get(0))?.collect::<rusqlite::Result<Vec<i64>>>()?;
            drop(stmt);
            // Nothing to come back to: the conversation left the Inbox
            // behind Rimu's back (moved by another mail program).
            tx.execute(
                &format!(
                    "DELETE FROM snooze WHERE returned_at IS NOT NULL AND NOT {}",
                    HAS_INBOX_COPY.replace("?1", "snooze.thread_id")
                ),
                [],
            )?;
            Ok(threads)
        })?;
        if returned.is_empty() {
            return Ok(Vec::new());
        }
        self.list_with(&Listing::returned(inbox_copy_in(&returned)), 0, returned.len())
    }

    /// The earliest time a snoozed conversation comes back.
    ///
    /// Returns the smallest `until` among the snoozed conversations, or
    /// `None` when none is snoozed. The app sets its timer by it.
    pub fn next_snooze_due(&self) -> Result<Option<i64>> {
        self.read(|conn| {
            Ok(conn.query_row("SELECT min(until) FROM snooze WHERE returned_at IS NULL", [], |row| row.get(0))?)
        })
    }

    /// Take the returned marker off a conversation (the user opened it).
    ///
    /// Input: the thread. A snoozed conversation stays snoozed. Returns
    /// whether a marker was removed.
    pub fn clear_returned(&self, thread: ThreadId) -> Result<bool> {
        self.write(|tx| {
            let removed =
                tx.execute("DELETE FROM snooze WHERE thread_id = ?1 AND returned_at IS NOT NULL", [thread.0])? > 0;
            if removed {
                forget_snoozes_of(tx, thread.0)?;
            }
            Ok(removed)
        })
    }

    /// When a conversation is snoozed until, and when it came back.
    ///
    /// Input: the thread. Returns `(snoozed_until, returned_at)`: the first
    /// set while it is snoozed, the second while it has the returned marker,
    /// both `None` for an ordinary conversation.
    pub fn snooze_state(&self, thread: ThreadId) -> Result<(Option<i64>, Option<i64>)> {
        self.read(|conn| {
            let row: Option<(i64, Option<i64>)> = conn
                .query_row("SELECT until, returned_at FROM snooze WHERE thread_id = ?1", [thread.0], |row| {
                    Ok((row.get(0)?, row.get(1)?))
                })
                .optional()?;
            Ok(match row {
                Some((_, Some(returned))) => (None, Some(returned)),
                Some((until, None)) => (Some(until), None),
                None => (None, None),
            })
        })
    }

    /// The numbers of the Snoozed smart mailbox.
    ///
    /// Returns `(total, unread)`: the snoozed conversations that still have
    /// an Inbox copy (the ones the Snoozed list shows), and those of them
    /// with an unread Inbox copy. Conversations, not messages.
    pub fn snoozed_counts(&self) -> Result<(u32, u32)> {
        self.read(|conn| {
            Ok(conn.query_row(
                &format!(
                    "SELECT count(*), coalesce(sum(unread), 0) FROM (
                         SELECT max(mm.flags & {seen} = 0) AS unread
                         FROM snooze z
                         JOIN message m ON m.thread_id = z.thread_id
                         JOIN mailbox_message mm ON mm.message_id = m.id
                         JOIN mailbox b ON b.id = mm.mailbox_id AND b.role = 'inbox'
                         WHERE z.returned_at IS NULL
                         GROUP BY z.thread_id)",
                    seen = Flags::SEEN.0
                ),
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )?)
        })
    }
}

/// End the snooze or returned marker of the conversation a message is in.
///
/// Inputs: the open transaction and the message row id. Called when new
/// mail of the conversation reaches the Inbox and when a message of it is
/// moved: either way the conversation is an ordinary one again, also for a
/// restored snooze that still waits for its mail. Returns an error if a
/// statement fails.
pub(crate) fn end_snooze_of_message(tx: &Transaction<'_>, message: i64) -> Result<()> {
    let thread: Option<i64> = tx
        .prepare_cached("SELECT thread_id FROM message WHERE id = ?1")?
        .query_row([message], |row| row.get(0))
        .optional()?;
    if let Some(thread) = thread {
        tx.prepare_cached("DELETE FROM snooze WHERE thread_id = ?1")?.execute([thread])?;
        forget_snoozes_of(tx, thread)?;
    }
    Ok(())
}

/// Hand a merged conversation's snooze to the conversation it was merged into.
///
/// Inputs: the open transaction, the thread that stays and the one that
/// goes, called before the one that goes is deleted. The kept thread keeps
/// its own row if it has one; otherwise it takes over the other's. Returns
/// an error if a statement fails.
pub(crate) fn follow_thread_merge(tx: &Transaction<'_>, kept: i64, gone: i64) -> Result<()> {
    tx.execute("UPDATE OR IGNORE snooze SET thread_id = ?1 WHERE thread_id = ?2", params![kept, gone])?;
    tx.execute("DELETE FROM snooze WHERE thread_id = ?1", [gone])?;
    Ok(())
}

/// The copies of a mailbox that its counter counts but that are hidden
/// because their conversation is snoozed.
///
/// Inputs: a connection and the mailbox. Returns `(total, unread)` of those
/// copies; zeros for a mailbox without the Inbox role.
pub(crate) fn snoozed_in_mailbox(conn: &Connection, mailbox: MailboxId) -> Result<(u32, u32)> {
    Ok(conn.query_row(
        &format!(
            "SELECT count(*), coalesce(sum(mm.flags & {seen} = 0), 0)
             FROM snooze z
             JOIN message m ON m.thread_id = z.thread_id
             JOIN mailbox_message mm ON mm.message_id = m.id AND mm.mailbox_id = ?1
             JOIN mailbox b ON b.id = mm.mailbox_id AND b.role = 'inbox'
             WHERE z.returned_at IS NULL",
            seen = Flags::SEEN.0
        ),
        [mailbox.0],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?)
}

/// The messages the counted kind gathering the Inbox role counts but that
/// are hidden because their conversation is snoozed.
///
/// Inputs: a connection and the counted kind's name. Returns `(total,
/// unread)` of those messages, read from that kind's `smart_member` rows:
/// a message counted there has an Inbox copy, and all of them are hidden.
pub(crate) fn snoozed_in_kind(conn: &Connection, kind: &str) -> Result<(u32, u32)> {
    Ok(conn.query_row(
        "SELECT count(*), coalesce(sum(sm.unread_copies > 0), 0)
         FROM snooze z
         JOIN message m ON m.thread_id = z.thread_id
         JOIN smart_member sm ON sm.message_id = m.id AND sm.kind = ?1
         WHERE z.returned_at IS NULL",
        [kind],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?)
}
