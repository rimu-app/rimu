//! Copies made for a move on a server without `MOVE`.
//!
//! Such a move is a `UID COPY` and then the deletion of the original, and may
//! stop in between. Each COPY is noted in `copied_move` until the move is
//! done. Only a copy the server named in the answer to that very command
//! (`COPYUID`) is known to be the move's own. With it the move goes on where
//! it stopped, or, when it was refused for good, the copy is removed again.
//! Any other copy stays: a duplicate is better than lost mail.

use std::collections::HashSet;

use rusqlite::{params, OptionalExtension, Transaction};

use crate::actions::{delete_copy, Action, ActionId};
use crate::db::Store;
use crate::error::Result;
use crate::types::{AccountId, MailboxId};

/// Id of a noted copy.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct CopiedMoveId(pub i64);

/// Where a copy is on the server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerPlace {
    /// The mailbox.
    pub mailbox: MailboxId,
    /// Its name on the server.
    pub name: String,
    /// The UIDVALIDITY the UID belongs to.
    pub uidvalidity: u32,
    /// The UID.
    pub uid: u32,
}

/// A copy the server named, of a move that is not done.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CopiedMove {
    /// The note about it.
    pub id: CopiedMoveId,
    /// The message the move was to take away.
    pub original: ServerPlace,
    /// The copy it made.
    pub copy: ServerPlace,
}

/// The columns [`copied_from_row`] reads, with their tables.
const NAMED_COPIES: &str = "
    SELECT c.id, s.id, s.name, c.source_uidvalidity, c.source_uid, d.id, d.name, c.uidvalidity, c.uid
    FROM copied_move c JOIN mailbox s ON s.id = c.source_mailbox_id JOIN mailbox d ON d.id = c.mailbox_id
    WHERE c.uidvalidity IS NOT NULL AND c.uid IS NOT NULL";

/// Holds for a note `c` whose message has nothing queued: the move was
/// refused for good, or sent again to its end.
const NOTHING_QUEUED: &str =
    "NOT EXISTS (SELECT 1 FROM action a WHERE a.message_id = c.message_id AND a.state = 'pending')";

impl Store {
    /// Note a COPY that is about to be sent for a move.
    ///
    /// Inputs: the move, the UID and the UIDVALIDITY its original has on the
    /// server, and the destination. How far that is known is noted with it: a
    /// copy known there by now is not the one to be made. Returns the note's id.
    pub fn note_copied_move(
        &self,
        action: &Action,
        uid: u32,
        uidvalidity: u32,
        dest: MailboxId,
    ) -> Result<CopiedMoveId> {
        self.write(|tx| {
            tx.execute(
                "INSERT INTO copied_move
                     (action_id, message_id, source_mailbox_id, source_uidvalidity, source_uid, mailbox_id,
                      known_uidvalidity, known_uid)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, (SELECT uidvalidity FROM mailbox WHERE id = ?6),
                         (SELECT max(uid) FROM mailbox_message WHERE mailbox_id = ?6 AND uid > 0))",
                params![action.id.0, action.doc_id as i64, action.mailbox.0, uidvalidity, uid, dest.0],
            )?;
            Ok(CopiedMoveId(tx.last_insert_rowid()))
        })
    }

    /// Record which copy a noted COPY made.
    ///
    /// Inputs: the note, and the copy's UIDVALIDITY and UID as the answer to
    /// that command named them. Nothing happens for a note that is gone.
    pub fn name_copied_move(&self, id: CopiedMoveId, uidvalidity: u32, uid: u32) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE copied_move SET uidvalidity = ?2, uid = ?3 WHERE id = ?1",
                params![id.0, uidvalidity, uid],
            )?;
            Ok(())
        })
    }

    /// Forget a noted copy: it was not made, or it is where it belongs.
    ///
    /// Input: the note. The copy itself is left alone.
    pub fn forget_copied_move(&self, id: CopiedMoveId) -> Result<()> {
        self.write(|tx| forget(tx, id))
    }

    /// The copy an earlier attempt at a move made, as far as the server
    /// named it.
    ///
    /// Input: the move. Returns the newest, or `None`.
    pub fn copy_made_for(&self, action: ActionId) -> Result<Option<CopiedMove>> {
        self.read(|conn| {
            let sql = format!("{NAMED_COPIES} AND c.action_id = ?1 ORDER BY c.id DESC LIMIT 1");
            Ok(conn.prepare_cached(&sql)?.query_row([action.0], copied_from_row).optional()?)
        })
    }

    /// Whether an earlier attempt at a move sent a COPY that may have made a
    /// copy the server did not name.
    ///
    /// Input: the move.
    pub fn was_copied_unnamed(&self, action: ActionId) -> Result<bool> {
        const UNNAMED: &str = "SELECT 1 FROM copied_move WHERE action_id = ?1 AND uid IS NULL";
        self.read(|conn| Ok(conn.prepare_cached(UNNAMED)?.exists([action.0])?))
    }

    /// The copies the server named whose move was refused for good.
    ///
    /// Input: the account. A message with a queued action waits. Returns
    /// them; whether a copy is wanted depends on its original, which only
    /// the server can tell about.
    pub fn copies_of_refused_moves(&self, account: AccountId) -> Result<Vec<CopiedMove>> {
        self.read(|conn| {
            let sql = format!("{NAMED_COPIES} AND d.account_id = ?1 AND {NOTHING_QUEUED} ORDER BY c.id");
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt.query_map([account.0], copied_from_row)?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        })
    }

    /// Settle the copies the server did not name, once their moves are over.
    ///
    /// Input: the account. A message with a queued action waits, and so does
    /// one whose old or new mailbox was not read to its end since the server's
    /// last word on it. The others are forgotten; nothing is removed. Returns the mailboxes that hold a message twice
    /// because of it, or that hold it beside its original, one per message. A
    /// copy that was known there before the move does not count.
    pub fn settle_unnamed_copies(&self, account: AccountId) -> Result<Vec<MailboxId>> {
        self.write(|tx| {
            let sql = format!(
                "SELECT c.id, c.message_id, c.source_mailbox_id, c.source_uid, d.id
                 FROM copied_move c JOIN mailbox d ON d.id = c.mailbox_id JOIN mailbox s ON s.id = c.source_mailbox_id
                 WHERE d.account_id = ?1 AND c.uid IS NULL AND {NOTHING_QUEUED}
                   AND d.read_at > c.answered_at AND s.read_at > c.answered_at ORDER BY c.id"
            );
            let notes: Vec<(CopiedMoveId, i64, MailboxId, u32, MailboxId)> = tx
                .prepare_cached(&sql)?
                .query_map([account.0], |row| {
                    let (source, dest) = (MailboxId(row.get(2)?), MailboxId(row.get(4)?));
                    Ok((CopiedMoveId(row.get(0)?), row.get(1)?, source, row.get(3)?, dest))
                })?
                .collect::<rusqlite::Result<_>>()?;
            let mut twice = Vec::new();
            let mut told = HashSet::new();
            let counts_two = format!(
                "SELECT count(*) + (count(*) > 0 AND EXISTS (SELECT 1 FROM mailbox_message
                                                             WHERE mailbox_id = ?3 AND (uid = ?4 OR ?5) AND message_id = ?1))
                        > 1
                 FROM mailbox_message mm JOIN mailbox d ON d.id = mm.mailbox_id JOIN copied_move c ON c.id = ?6
                 WHERE mm.message_id = ?1 AND mm.mailbox_id = ?2 AND mm.uid > 0 AND {}",
                may_be_noted("mm.uid", "d.uidvalidity")
            );
            for (id, message, source, source_uid, dest) in notes {
                let anywhere = source_uid == CAME_BACK;
                let has_two: bool = tx.query_row(
                    &counts_two,
                    params![message, dest.0, source.0, source_uid, anywhere, id.0],
                    |row| row.get(0),
                )?;
                forget(tx, id)?;
                if has_two && told.insert((message, dest)) {
                    twice.push(dest);
                }
            }
            Ok(twice)
        })
    }

    /// Record that the copy of a refused move was removed on the server.
    ///
    /// Input: the copy. Its row goes with the note; the original stays.
    pub fn copied_move_removed(&self, copied: &CopiedMove) -> Result<()> {
        self.write(|tx| {
            delete_copy(tx, copied.copy.mailbox, copied.copy.uid.into())?;
            forget(tx, copied.id)
        })
    }
}

/// In place of the original's UID in the note of a copy without a name: the
/// message was moved back ([`came_back`]) under a UID that may not be known.
const CAME_BACK: u32 = 0;

/// Delete a note.
///
/// Inputs: the transaction and the note. Returns an error if the statement fails.
fn forget(tx: &Transaction<'_>, id: CopiedMoveId) -> Result<()> {
    tx.execute("DELETE FROM copied_move WHERE id = ?1", [id.0])?;
    Ok(())
}

/// The newest copy the server named to a move, as its UID and UIDVALIDITY.
///
/// Inputs: the transaction and the move.
pub(crate) fn named_copy(tx: &Transaction<'_>, action: ActionId) -> Result<Option<(u32, u32)>> {
    Ok(tx
        .prepare_cached(
            "SELECT uid, uidvalidity FROM copied_move
             WHERE action_id = ?1 AND uid IS NOT NULL AND uidvalidity IS NOT NULL ORDER BY id DESC LIMIT 1",
        )?
        .query_row([action.0], |row| Ok((row.get(0)?, row.get(1)?)))
        .optional()?)
}

/// Whether a move is noted to have made copies, one or more, on a server without `MOVE`.
///
/// Inputs: the transaction and the move, whose own row may be gone.
pub(crate) fn has_notes(tx: &Transaction<'_>, action: ActionId) -> Result<bool> {
    Ok(tx.prepare_cached("SELECT 1 FROM copied_move WHERE action_id = ?1")?.exists([action.0])?)
}

/// SQL that holds for a UID in the destination of a note `c` that may be the
/// copy the note is about: it was not known there before the COPY.
///
/// Inputs: the SQL of the UID and of the UIDVALIDITY it belongs to. Under
/// other numbers than then nothing tells, so any may be it.
pub(crate) fn may_be_noted(uid: &str, uidvalidity: &str) -> String {
    format!("({uid} > coalesce(c.known_uid, 0) OR c.known_uidvalidity IS NOT {uidvalidity})")
}

/// Note that a message is back where it was moved from, by an undo or by hand.
///
/// Inputs: the transaction, the move back, which the server has done, and
/// where that went. The message has another UID there. A copy without a name
/// that is left in the other mailbox is beside its original again. That is so
/// for the move this one reverses, and by hand for each that may have made the
/// copy it took; another copy of the message going the same way is not back.
pub(crate) fn came_back(tx: &Transaction<'_>, back: &Action, to: MailboxId) -> Result<()> {
    let reverses: Option<i64> =
        tx.query_row("SELECT reverses FROM action WHERE id = ?1", [back.id.0], |row| row.get(0)).optional()?.flatten();
    tx.execute(
        &format!(
            "UPDATE copied_move AS c SET source_uid = ?4
             WHERE c.message_id = ?1 AND c.mailbox_id = ?2 AND c.source_mailbox_id = ?3 AND c.uid IS NULL
               AND (c.action_id = ?5 OR (?5 IS NULL AND {}))",
            may_be_noted("?6", "?7")
        ),
        params![back.doc_id as i64, back.mailbox.0, to.0, CAME_BACK, reverses, back.uid, back.uidvalidity],
    )?;
    Ok(())
}

/// Forget the copies the server named to a move that is done.
///
/// Inputs: the transaction and the move. One it did not name may be there
/// still beside the one of a later attempt, and stays noted. Returns an error
/// if the statement fails.
pub(crate) fn forget_named(tx: &Transaction<'_>, action: ActionId) -> Result<()> {
    tx.execute("DELETE FROM copied_move WHERE action_id = ?1 AND uid IS NOT NULL", [action.0])?;
    Ok(())
}

/// Read a row of [`NAMED_COPIES`].
///
/// Input: the row. Returns the copy with its original.
fn copied_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<CopiedMove> {
    let place = |at: usize| -> rusqlite::Result<ServerPlace> {
        Ok(ServerPlace {
            mailbox: MailboxId(row.get(at)?),
            name: row.get(at + 1)?,
            uidvalidity: row.get(at + 2)?,
            uid: row.get(at + 3)?,
        })
    };
    Ok(CopiedMove { id: CopiedMoveId(row.get(0)?), original: place(1)?, copy: place(5)? })
}
