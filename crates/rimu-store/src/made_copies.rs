//! Which copy of a message a move or an added label made.
//!
//! An undo of these acts on that copy and on no other: another client may
//! have put a copy of its own beside it, or in its place. So the copy is known
//! only when the server named it in the answer to that very command
//! (`COPYUID`), by its UID and UIDVALIDITY, and nothing here is searched. A
//! copy that was known in the destination before the command was sent is not
//! one it made, whatever the answer says ([`KnownUids`]). Without a name it is
//! too late to undo what the server has done.

use rusqlite::{params, OptionalExtension, Transaction};

use crate::actions::{copy_at, is_numbered, ActionId, CopyRow};
use crate::copied_moves;
use crate::error::Result;
use crate::reading_order::read_since;
use crate::types::MailboxId;

/// How far the destination of a move or an added label is known when the
/// command is sent.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct KnownUids {
    /// The UIDVALIDITY it was read under.
    uidvalidity: Option<u32>,
    /// The highest UID stored for it, 0 for none.
    highest: u32,
}

impl KnownUids {
    /// Whether a copy was there already, so that the command did not make it.
    ///
    /// Inputs: the copy's UIDVALIDITY and UID. A new copy gets a higher UID
    /// than every message before it.
    pub fn includes(&self, uidvalidity: u32, uid: u32) -> bool {
        self.uidvalidity == Some(uidvalidity) && uid <= self.highest
    }
}

/// How far a mailbox is known.
///
/// Inputs: the transaction and the mailbox.
pub(crate) fn known_uids(tx: &Transaction<'_>, mailbox: MailboxId) -> Result<KnownUids> {
    Ok(tx.query_row(
        "SELECT (SELECT uidvalidity FROM mailbox WHERE id = ?1),
                (SELECT coalesce(max(uid), 0) FROM mailbox_message WHERE mailbox_id = ?1 AND uid > 0)",
        [mailbox.0],
        |row| Ok(KnownUids { uidvalidity: row.get(0)?, highest: row.get(1)? }),
    )?)
}

/// What is recorded about the copy an action made, on the action itself or
/// on the opposite that waits for that copy.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Traces {
    /// The UID the server named, with its UIDVALIDITY.
    pub(crate) named: Option<(u32, Option<u32>)>,
    /// The UID the message had where it came from, with its UIDVALIDITY; only
    /// on an opposite.
    original: Option<(u32, Option<u32>)>,
    /// When the server had its last word on the action.
    pub(crate) answered_at: i64,
}

/// Read what is recorded about the copy an action made.
///
/// Inputs: the transaction and the action, or the opposite that waits.
pub(crate) fn traces(tx: &Transaction<'_>, id: ActionId) -> Result<Traces> {
    Ok(tx.query_row(
        "SELECT new_uid, new_uidvalidity, original_uid, original_uidvalidity, answered_at FROM action WHERE id = ?1",
        [id.0],
        |row| {
            let (named, named_under): (Option<u32>, Option<u32>) = (row.get(0)?, row.get(1)?);
            let (original, original_under): (Option<u32>, Option<u32>) = (row.get(2)?, row.get(3)?);
            Ok(Traces {
                named: named.map(|uid| (uid, named_under)),
                original: original.map(|uid| (uid, original_under)),
                answered_at: row.get(4)?,
            })
        },
    )?)
}

/// Tell the opposite that waits for an action's copy what the server's last
/// word on the action was.
///
/// Inputs: the transaction, the action, the opposite, when that was and the
/// copy the answer named. When it named none, an earlier attempt's copy may
/// have a name.
pub(crate) fn tell(
    tx: &Transaction<'_>,
    undone: ActionId,
    opposite: ActionId,
    answered_at: i64,
    named: Option<(u32, Option<u32>)>,
) -> Result<()> {
    let named = match named {
        Some(named) => Some(named),
        None => copied_moves::named_copy(tx, undone)?.map(|(uid, uidvalidity)| (uid, Some(uidvalidity))),
    };
    tx.execute(
        "UPDATE action SET answered_at = ?2, new_uid = ?3, new_uidvalidity = ?4 WHERE id = ?1",
        params![opposite.0, answered_at, named.map(|(uid, _)| uid), named.and_then(|(_, uidvalidity)| uidvalidity)],
    )?;
    Ok(())
}

/// Find the copy an action made.
///
/// Inputs: the transaction, what is recorded about it, the mailbox it was
/// made in, the message and the flags it had. One the server named under a
/// numbering that was not seen here yet has no row, and is known all the same.
/// Returns the copy with the UIDVALIDITY its UID belongs to, or `None` when
/// the server named none or it is gone from where the server put it.
pub(crate) fn find(
    tx: &Transaction<'_>,
    traces: &Traces,
    mailbox: MailboxId,
    message: i64,
    flags: u32,
) -> Result<Option<(CopyRow, Option<u32>)>> {
    let Some((uid, uidvalidity)) = traces.named else { return Ok(None) };
    let Some((account, stored)) = tx
        .query_row("SELECT account_id, uidvalidity FROM mailbox WHERE id = ?1", [mailbox.0], |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, Option<u32>>(1)?))
        })
        .optional()?
    else {
        return Ok(None);
    };
    if stored == uidvalidity {
        return Ok(exact_copy(tx, mailbox, uid, uidvalidity, message)?.map(|copy| (copy, stored)));
    }
    // Either Rimu has not seen the new numbering, or the name is an old one.
    if read_since(tx, mailbox, traces.answered_at)? {
        return Ok(None);
    }
    Ok(Some((CopyRow { account, uid: uid.into(), flags }, uidvalidity)))
}

/// Whether the message of a refused move is where it was before.
///
/// Inputs: the transaction, what is recorded on the opposite, the mailbox and
/// the message. Another copy of the message in that mailbox is not it.
pub(crate) fn is_home(tx: &Transaction<'_>, traces: &Traces, home: MailboxId, message: i64) -> Result<bool> {
    match traces.original {
        Some((uid, uidvalidity)) => Ok(exact_copy(tx, home, uid, uidvalidity, message)?.is_some()),
        None => Ok(false),
    }
}

/// The copy of a message with a UID under a UIDVALIDITY, if it is there.
///
/// Inputs: the transaction, the mailbox, the UID, its UIDVALIDITY (`None` when
/// it was not known) and the message. An undo acts on the very copy the action
/// was about: any other of the message, also a newer one in the same mailbox,
/// may be another client's. Returns `None` when that one is gone or the
/// mailbox was renumbered.
pub(crate) fn exact_copy(
    tx: &Transaction<'_>,
    mailbox: MailboxId,
    uid: u32,
    uidvalidity: Option<u32>,
    message: i64,
) -> Result<Option<CopyRow>> {
    if !is_numbered(tx, mailbox, uidvalidity)? {
        return Ok(None);
    }
    let is_there = tx
        .prepare_cached("SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2 AND message_id = ?3")?
        .exists(params![mailbox.0, uid, message])?;
    if is_there {
        copy_at(tx, mailbox, uid)
    } else {
        Ok(None)
    }
}

/// Record through which copy a label is taken off, or was.
///
/// Inputs: the transaction, the removal, and that copy's mailbox, UID and
/// UIDVALIDITY.
pub(crate) fn note_way(
    tx: &Transaction<'_>,
    removal: ActionId,
    mailbox: MailboxId,
    uid: u32,
    uidvalidity: Option<u32>,
) -> Result<()> {
    tx.execute(
        "UPDATE action SET via_mailbox_id = ?2, via_uid = ?3, via_uidvalidity = ?4
         WHERE id = ?1 AND kind = 'remove_label'",
        params![removal.0, mailbox.0, uid, uidvalidity],
    )?;
    Ok(())
}

/// The copy through which a label is taken off, or was ([`note_way`]).
///
/// Inputs: the transaction, the removal and its message. Returns the copy with
/// its mailbox, or `None` when none is recorded or it is gone.
pub(crate) fn way_of(tx: &Transaction<'_>, removal: ActionId, message: i64) -> Result<Option<(MailboxId, CopyRow)>> {
    type Way = (Option<i64>, Option<u32>, Option<u32>);
    let way: Way = tx.query_row(
        "SELECT via_mailbox_id, via_uid, via_uidvalidity FROM action WHERE id = ?1",
        [removal.0],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
    )?;
    let (Some(mailbox), Some(uid), uidvalidity) = way else { return Ok(None) };
    let mailbox = MailboxId(mailbox);
    Ok(exact_copy(tx, mailbox, uid, uidvalidity, message)?.map(|copy| (mailbox, copy)))
}
