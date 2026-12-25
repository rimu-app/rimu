//! Which copy of a message a move or an added label made.
//!
//! An undo of these acts on that copy and on no other: another client may
//! have put a copy of its own beside it. The server names it in the answer to
//! the command (`COPYUID`). Without that it is the only copy that was not
//! known in the destination before the command was sent, found once the
//! mailbox was read to its end after the answer ([`crate::reading_order`]).

use rusqlite::{params, OptionalExtension, Transaction};

use crate::actions::{copy_at, ActionId, CopyRow};
use crate::copied_moves;
use crate::error::Result;
use crate::reading_order::read_since;
use crate::types::MailboxId;

/// What is recorded about the copy an action made, on the action itself or
/// on the opposite that waits for that copy.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Traces {
    /// The UID the server named, with its UIDVALIDITY.
    named: Option<(u32, Option<u32>)>,
    /// The UIDVALIDITY of the destination when the action was first sent.
    known_uidvalidity: Option<u32>,
    /// The highest UID known there then.
    known_uid: u32,
    /// The highest UID known then in the mailbox the message came from.
    known_home_uid: u32,
    /// The UID the message had there; only on an opposite.
    original_uid: Option<u32>,
    /// When the server had its last word on the action.
    pub(crate) answered_at: i64,
}

/// What is known of the copy an action made.
#[derive(Debug)]
pub(crate) enum MadeCopy {
    /// It is this one, under this UIDVALIDITY.
    Known(CopyRow, Option<u32>),
    /// Nobody looked since, so there is no telling.
    NotLookedFor,
    /// The server has none that is new.
    None,
    /// It is gone from where the server put it, or there are several that it
    /// may be.
    NoTelling,
}

/// Read what is recorded about the copy an action made.
///
/// Inputs: the transaction and the action, or the opposite that waits.
pub(crate) fn traces(tx: &Transaction<'_>, id: ActionId) -> Result<Traces> {
    Ok(tx.query_row(
        "SELECT new_uid, new_uidvalidity, known_uidvalidity, coalesce(known_uid, 0), coalesce(known_home_uid, 0),
                original_uid, answered_at
         FROM action WHERE id = ?1",
        [id.0],
        |row| {
            let named: Option<u32> = row.get(0)?;
            let uidvalidity: Option<u32> = row.get(1)?;
            Ok(Traces {
                named: named.map(|uid| (uid, uidvalidity)),
                known_uidvalidity: row.get(2)?,
                known_uid: row.get(3)?,
                known_home_uid: row.get(4)?,
                original_uid: row.get(5)?,
                answered_at: row.get(6)?,
            })
        },
    )?)
}

/// Note how far both mailboxes of a move or an added label are known, right
/// before it is sent for the first time.
///
/// Inputs: the transaction and the action, not claimed yet. Nothing happens
/// for one that was sent before: that attempt may have made the copy.
pub(crate) fn note_what_is_known(tx: &Transaction<'_>, id: ActionId) -> Result<()> {
    tx.execute(
        "UPDATE action SET
             known_uidvalidity = (SELECT uidvalidity FROM mailbox WHERE id = action.dest_mailbox_id),
             known_uid = (SELECT max(uid) FROM mailbox_message WHERE mailbox_id = action.dest_mailbox_id AND uid > 0),
             known_home_uid = (SELECT max(uid) FROM mailbox_message WHERE mailbox_id = action.mailbox_id AND uid > 0)
         WHERE id = ?1 AND state = 'pending' AND claimed = 0 AND dest_mailbox_id IS NOT NULL",
        [id.0],
    )?;
    Ok(())
}

/// Hand what is recorded about an undone action to the opposite that waits
/// for the copy it made.
///
/// Inputs: the transaction, the action and the opposite.
pub(crate) fn hand_on(tx: &Transaction<'_>, undone: ActionId, opposite: ActionId) -> Result<()> {
    tx.execute(
        "UPDATE action SET (known_uidvalidity, known_uid, known_home_uid, original_uid) =
             (SELECT known_uidvalidity, known_uid, known_home_uid, uid FROM action WHERE id = ?1)
         WHERE id = ?2",
        params![undone.0, opposite.0],
    )?;
    Ok(())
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
/// made in, the message and the flags it had. A copy the server named under a
/// numbering that was not seen here yet has no row, and is known all the same.
pub(crate) fn find(
    tx: &Transaction<'_>,
    traces: &Traces,
    mailbox: MailboxId,
    message: i64,
    flags: u32,
) -> Result<MadeCopy> {
    let Some((account, stored)) = tx
        .query_row("SELECT account_id, uidvalidity FROM mailbox WHERE id = ?1", [mailbox.0], |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, Option<u32>>(1)?))
        })
        .optional()?
    else {
        return Ok(MadeCopy::NoTelling);
    };
    let looked = read_since(tx, mailbox, traces.answered_at)?;
    if let Some((uid, uidvalidity)) = traces.named {
        if stored == uidvalidity {
            return Ok(match copy_at(tx, mailbox, uid)? {
                Some(copy) if holds(tx, mailbox, uid, message)? => MadeCopy::Known(copy, stored),
                Some(_) | None => MadeCopy::NoTelling,
            });
        }
        // Either Rimu has not seen the new numbering, or the name is an old one.
        return Ok(if looked {
            MadeCopy::NoTelling
        } else {
            MadeCopy::Known(CopyRow { account, uid: uid.into(), flags }, uidvalidity)
        });
    }
    if !looked {
        return Ok(MadeCopy::NotLookedFor);
    }
    if traces.known_uidvalidity.is_some() && traces.known_uidvalidity != stored {
        return Ok(MadeCopy::NoTelling);
    }
    let mut new = tx
        .prepare_cached(
            "SELECT ?1, uid, flags FROM mailbox_message
             WHERE mailbox_id = ?2 AND message_id = ?3 AND uid > ?4 ORDER BY uid LIMIT 2",
        )?
        .query_map(params![account, mailbox.0, message, traces.known_uid], CopyRow::from_row)?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(match (new.pop(), new.pop()) {
        (Some(copy), None) => MadeCopy::Known(copy, stored),
        (Some(_), Some(_)) => MadeCopy::NoTelling,
        (None, _) => MadeCopy::None,
    })
}

/// Whether the message of a refused move is where it came from: there still,
/// or put back since.
///
/// Inputs: the transaction, what is recorded on the opposite, the mailbox and
/// the message. A copy that was known beside the original does not count.
pub(crate) fn is_home(tx: &Transaction<'_>, traces: &Traces, home: MailboxId, message: i64) -> Result<bool> {
    Ok(tx
        .prepare_cached(
            "SELECT 1 FROM mailbox_message
             WHERE mailbox_id = ?1 AND message_id = ?2 AND uid > 0 AND (?3 IS NULL OR uid = ?3 OR uid > ?4)",
        )?
        .exists(params![home.0, message, traces.original_uid, traces.known_home_uid])?)
}

/// Whether a UID in a mailbox is a copy of a message.
fn holds(tx: &Transaction<'_>, mailbox: MailboxId, uid: u32, message: i64) -> Result<bool> {
    Ok(tx
        .prepare_cached("SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2 AND message_id = ?3")?
        .exists(params![mailbox.0, uid, message])?)
}
