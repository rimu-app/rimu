//! Copies made for a move on a server without `MOVE`.
//!
//! Such a move is a `UID COPY` and then the deletion of the original. When it
//! stops in between (the answer is lost, the deletion is refused) and the move
//! is undone or sent again, the first copy is one too many. Each COPY is
//! therefore noted in `copied_move` with the UID its copy gets, so that this
//! copy, and no other, can be removed once a complete sync has shown where
//! the message is.

use rimu_model::DocId;
use rusqlite::{params, OptionalExtension, Row, Transaction};

use crate::actions::delete_copy;
use crate::db::Store;
use crate::error::Result;
use crate::types::{AccountId, Flags, MailboxId};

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

/// A copy a move left behind, of a message that is somewhere else too.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExtraCopy {
    /// The note about it.
    pub id: CopiedMoveId,
    /// The copy to remove.
    pub extra: ServerPlace,
    /// Another copy of the message, which stays.
    pub other: ServerPlace,
}

impl Store {
    /// Note a COPY that is about to be sent for a move.
    ///
    /// Inputs: the message, the destination, and its UIDVALIDITY and UIDNEXT
    /// as the server just gave them. Returns the note's id.
    pub fn note_copied_move(
        &self,
        doc_id: DocId,
        dest: MailboxId,
        uidvalidity: u32,
        uid_next: u32,
    ) -> Result<CopiedMoveId> {
        self.write(|tx| {
            tx.execute(
                "INSERT INTO copied_move (message_id, mailbox_id, uidvalidity, uid) VALUES (?1, ?2, ?3, ?4)",
                params![doc_id as i64, dest.0, uidvalidity, uid_next],
            )?;
            Ok(CopiedMoveId(tx.last_insert_rowid()))
        })
    }

    /// Record that a noted copy was made, or that it may have been.
    ///
    /// Inputs: the note, and the copy's UIDVALIDITY and UID when the server
    /// named them (`COPYUID`); the noted ones stay otherwise. Nothing happens
    /// for a note that is gone.
    pub fn copied_move_made(&self, id: CopiedMoveId, copied: Option<(u32, u32)>) -> Result<()> {
        let (uidvalidity, uid) = copied.unzip();
        self.write(|tx| {
            tx.execute(
                "UPDATE copied_move SET made = 1, uidvalidity = coalesce(?2, uidvalidity), uid = coalesce(?3, uid)
                 WHERE id = ?1",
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

    /// The noted copies of which nobody knows whether they were made.
    ///
    /// Input: the account. Returns each note with the place its copy would
    /// have: that UID was the mailbox's next one before the COPY.
    pub fn unanswered_copied_moves(&self, account: AccountId) -> Result<Vec<(CopiedMoveId, ServerPlace)>> {
        self.read(|conn| {
            let mut stmt = conn.prepare(
                "SELECT c.mailbox_id, b.name, c.uidvalidity, c.uid, c.id
                 FROM copied_move c JOIN mailbox b ON b.id = c.mailbox_id
                 WHERE b.account_id = ?1 AND c.made = 0 ORDER BY c.id",
            )?;
            let rows = stmt.query_map([account.0], |row| Ok((CopiedMoveId(row.get(4)?), place(row)?)))?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        })
    }

    /// The newest note there is.
    ///
    /// Returns its id, zero without any. A sync takes it before it looks at
    /// the mailboxes: only what was noted up to then can be judged by it.
    pub fn latest_copied_move(&self) -> Result<CopiedMoveId> {
        self.read(|conn| {
            Ok(conn.query_row("SELECT coalesce(max(id), 0) FROM copied_move", [], |row| row.get(0).map(CopiedMoveId))?)
        })
    }

    /// The copies moves left behind that can go, after a complete sync.
    ///
    /// Inputs: the account and [`Store::latest_copied_move`] from before the
    /// sync. A message with a queued action waits. Of the others, a note is
    /// forgotten when its copy is not there (never made, moved on, the
    /// mailbox renumbered) or is the only one the message has. Returns the
    /// rest, each with a copy that stays.
    pub fn extra_copies(&self, account: AccountId, up_to: CopiedMoveId) -> Result<Vec<ExtraCopy>> {
        self.write(|tx| {
            let notes: Vec<CopiedMoveId> = tx
                .prepare_cached(
                    "SELECT c.id FROM copied_move c JOIN mailbox b ON b.id = c.mailbox_id
                     WHERE b.account_id = ?1 AND c.made = 1 AND c.id <= ?2
                       AND NOT EXISTS (SELECT 1 FROM action a
                                       WHERE a.message_id = c.message_id AND a.state = 'pending')
                     ORDER BY c.id",
                )?
                .query_map(params![account.0, up_to.0], |row| row.get(0).map(CopiedMoveId))?
                .collect::<rusqlite::Result<_>>()?;
            let mut extra = Vec::new();
            for id in notes {
                match find_extra(tx, id)? {
                    Some(copy) => extra.push(copy),
                    None => forget(tx, id)?,
                }
            }
            Ok(extra)
        })
    }

    /// Record that a copy a move left behind was removed on the server.
    ///
    /// Input: the copy. Its row goes with the note; the message stays, since
    /// it has another copy.
    pub fn extra_copy_removed(&self, copy: &ExtraCopy) -> Result<()> {
        self.write(|tx| {
            delete_copy(tx, copy.extra.mailbox, copy.extra.uid.into())?;
            forget(tx, copy.id)
        })
    }
}

/// Delete a note.
///
/// Inputs: the transaction and the note. Returns an error if the statement fails.
fn forget(tx: &Transaction<'_>, id: CopiedMoveId) -> Result<()> {
    tx.execute("DELETE FROM copied_move WHERE id = ?1", [id.0])?;
    Ok(())
}

/// Read a place from a row that starts with mailbox, name, UIDVALIDITY and UID.
///
/// Input: the row. Returns the place.
fn place(row: &Row<'_>) -> rusqlite::Result<ServerPlace> {
    Ok(ServerPlace {
        mailbox: MailboxId(row.get(0)?),
        name: row.get(1)?,
        uidvalidity: row.get(2)?,
        uid: row.get(3)?,
    })
}

/// The copy a note is about, if it is there and not the message's only one.
///
/// Inputs: the transaction and the note. Copies marked deleted do not count,
/// on either side. Returns it with the copy that stays: one in another
/// mailbox before one in the same, and the newest of those.
fn find_extra(tx: &Transaction<'_>, id: CopiedMoveId) -> Result<Option<ExtraCopy>> {
    let extra = tx
        .query_row(
            "SELECT c.mailbox_id, b.name, c.uidvalidity, c.uid, c.message_id
             FROM copied_move c JOIN mailbox b ON b.id = c.mailbox_id AND b.uidvalidity = c.uidvalidity
             JOIN mailbox_message mm ON mm.mailbox_id = c.mailbox_id AND mm.uid = c.uid AND mm.message_id = c.message_id
             WHERE c.id = ?1 AND mm.flags & ?2 = 0",
            params![id.0, Flags::DELETED.0],
            |row| Ok((place(row)?, row.get::<_, i64>(4)?)),
        )
        .optional()?;
    let Some((extra, message)) = extra else { return Ok(None) };
    let other = tx
        .query_row(
            "SELECT mm.mailbox_id, b.name, b.uidvalidity, mm.uid
             FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
             WHERE mm.message_id = ?1 AND mm.uid > 0 AND mm.flags & ?2 = 0 AND b.uidvalidity IS NOT NULL
               AND NOT (mm.mailbox_id = ?3 AND mm.uid = ?4)
               AND b.account_id = (SELECT account_id FROM mailbox WHERE id = ?3)
             ORDER BY mm.mailbox_id = ?3, mm.uid DESC LIMIT 1",
            params![message, Flags::DELETED.0, extra.mailbox.0, extra.uid],
            place,
        )
        .optional()?;
    Ok(other.map(|other| ExtraCopy { id, extra, other }))
}
