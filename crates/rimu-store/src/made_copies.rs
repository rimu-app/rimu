//! Which copy of a message a move or an added label made.
//!
//! An undo of these acts on that copy and on no other: another client may
//! have put a copy of its own beside it. The server names it in the answer to
//! the command (`COPYUID`). Without that it is the only copy that was not
//! known in the destination before the command was sent and that no change of
//! another copy of the message can have made, if nothing that came there since
//! is gone again: that may have been the copy. The first reading of
//! that mailbox to its end after the answer ([`crate::reading_order`]) tells,
//! for undone actions and all others, and what it showed is recorded
//! ([`record_findings`]) and stays: a copy that turns up later, or takes the
//! place of one that is gone, is somebody else's.

use rusqlite::{params, OptionalExtension, Transaction};

use crate::actions::{copy_at, is_numbered, ActionId, CopyRow};
use crate::copied_moves;
use crate::error::{Result, StoreError};
use crate::reading_order::read_since;
use crate::types::MailboxId;

/// What is recorded about the copy an action made, on the action itself or
/// on the opposite that waits for that copy.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Traces {
    /// The UID the server named, with its UIDVALIDITY.
    named: Option<(u32, Option<u32>)>,
    /// What the first whole reading of the destination since showed.
    finding: Finding,
    /// The UID the message had where it came from, with its UIDVALIDITY; only
    /// on an opposite.
    original: Option<(u32, Option<u32>)>,
    /// When the server had its last word on the action.
    pub(crate) answered_at: i64,
}

/// What the first whole reading after the server's answer showed of the copy
/// an action made, as recorded in `action.made` (migration 0073).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Finding {
    /// Nobody looked yet.
    NotLooked,
    /// The copy is the one in `new_uid`, or the server named it.
    Known,
    /// There was none.
    None,
    /// There were several, or one that it may have been was gone by then.
    Unclear,
}

impl Finding {
    /// Every finding.
    const ALL: [Finding; 4] = [Finding::NotLooked, Finding::Known, Finding::None, Finding::Unclear];

    /// The number stored in the database.
    fn as_number(self) -> i64 {
        match self {
            Finding::NotLooked => 0,
            Finding::Known => 1,
            Finding::None => 2,
            Finding::Unclear => 3,
        }
    }

    /// Read a stored number.
    ///
    /// Input: the number. Returns the finding, or [`StoreError::Corrupt`].
    fn parse(number: i64) -> Result<Self> {
        Self::ALL
            .into_iter()
            .find(|finding| finding.as_number() == number)
            .ok_or_else(|| StoreError::Corrupt(format!("made copy {number}")))
    }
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
    let (named, finding, original, answered_at) = tx.query_row(
        "SELECT new_uid, new_uidvalidity, made, original_uid, original_uidvalidity, answered_at
         FROM action WHERE id = ?1",
        [id.0],
        |row| {
            let named: Option<u32> = row.get(0)?;
            let uidvalidity: Option<u32> = row.get(1)?;
            let named = named.map(|uid| (uid, uidvalidity));
            let original: Option<u32> = row.get(3)?;
            let numbered: Option<u32> = row.get(4)?;
            Ok((named, row.get(2)?, original.map(|uid| (uid, numbered)), row.get(5)?))
        },
    )?;
    Ok(Traces { named, finding: Finding::parse(finding)?, original, answered_at })
}

/// Note how far the destination of a move or an added label is known, right
/// before it is sent for the first time.
///
/// Inputs: the transaction and the action, not claimed yet. Nothing happens
/// for one that was sent before: that attempt may have made the copy. What
/// was found after one that the server refused is of no interest any more.
pub(crate) fn note_what_is_known(tx: &Transaction<'_>, id: ActionId) -> Result<()> {
    tx.execute(
        "UPDATE action SET made = 0,
             known_uidvalidity = (SELECT uidvalidity FROM mailbox WHERE id = action.dest_mailbox_id),
             known_uid = (SELECT max(uid) FROM mailbox_message WHERE mailbox_id = action.dest_mailbox_id AND uid > 0),
             known_uidnext = (SELECT nullif(uidnext, 0) FROM mailbox WHERE id = action.dest_mailbox_id)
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
        "UPDATE action SET (known_uidvalidity, known_uid, known_uidnext, original_uid, original_uidvalidity, made) =
             (SELECT known_uidvalidity, known_uid, known_uidnext, uid, uidvalidity, made FROM action WHERE id = ?1)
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
        "UPDATE action SET answered_at = ?2, new_uid = ?3, new_uidvalidity = ?4,
                           made = CASE WHEN ?3 IS NULL THEN made ELSE 1 END
         WHERE id = ?1",
        params![opposite.0, answered_at, named.map(|(uid, _)| uid), named.and_then(|(_, uidvalidity)| uidvalidity)],
    )?;
    Ok(())
}

/// The copies ?2 of a message ?3 in a mailbox ?1 that are known to be made by
/// another action than ?4 or the one ?4 reverses: the server named it, or it
/// was found, or the opposite of that action acts on it by now, or a note says
/// so ([`copied_moves`]).
const MADE_BY_ANOTHER: &str = "
    EXISTS (SELECT 1 FROM action o
            WHERE o.message_id = ?3 AND o.id != ?4 AND o.id IS NOT (SELECT reverses FROM action WHERE id = ?4)
              AND ((o.new_uid = ?2 AND o.made = 1
                    AND (o.dest_mailbox_id = ?1 OR (o.mailbox_id = ?1 AND o.uid = 0)))
                   OR (o.reverses IS NOT NULL AND o.reverses != ?4 AND o.mailbox_id = ?1 AND o.uid = ?2)))
    OR EXISTS (SELECT 1 FROM copied_move c
               WHERE c.message_id = ?3 AND c.mailbox_id = ?1 AND c.uid = ?2
                 AND c.uidvalidity = (SELECT uidvalidity FROM mailbox WHERE id = ?1)
                 AND c.action_id != ?4 AND c.action_id IS NOT (SELECT reverses FROM action WHERE id = ?4))";

/// Whether another action than ?4 may have made the copy ?2 of a message ?3 in
/// a mailbox ?1, although nobody knows which copy that one made.
const MAY_BE_ANOTHERS: &str = "
    EXISTS (SELECT 1 FROM action o
            WHERE o.message_id = ?3 AND o.id != ?4 AND o.id IS NOT (SELECT reverses FROM action WHERE id = ?4)
              AND o.reverses IS NOT ?4 AND o.made IN (0, 3) AND o.new_uid IS NULL AND ?2 > coalesce(o.known_uid, 0)
              AND ((o.dest_mailbox_id = ?1 AND o.kind IN ('move', 'add_label') AND (o.state = 'done' OR o.claimed > 0))
                   OR (o.mailbox_id = ?1 AND o.uid = 0 AND o.state = 'pending')))
    OR EXISTS (SELECT 1 FROM copied_move c
               WHERE c.message_id = ?3 AND c.mailbox_id = ?1 AND c.uid IS NULL AND ?2 > coalesce(c.known_uid, 0)
                 AND c.action_id != ?4 AND c.action_id IS NOT (SELECT reverses FROM action WHERE id = ?4))";

/// Whether something is gone that came to a mailbox ?1 since the action ?4 was
/// first sent: a UID from the UIDNEXT of that time on, up to the present one
/// and beyond ?2, which nothing has. Copies that an action here took away, or
/// that another action made, are known not to be the one looked for.
const IS_ONE_GONE: &str = "
    (WITH span AS (SELECT a.known_uidnext AS low, max(coalesce(b.uidnext, 0), ?2 + 1) AS high
                   FROM action a JOIN mailbox b ON b.id = ?1 WHERE a.id = ?4)
     SELECT low IS NOT NULL AND high - low >
            (SELECT count(*) FROM (
                SELECT uid FROM mailbox_message WHERE mailbox_id = ?1 AND uid >= low AND uid < high
                UNION SELECT uid FROM action WHERE mailbox_id = ?1 AND uid >= low AND uid < high
                UNION SELECT new_uid FROM action
                      WHERE id != ?4 AND made = 1 AND new_uid >= low AND new_uid < high
                        AND (dest_mailbox_id = ?1 OR (mailbox_id = ?1 AND uid = 0))))
     FROM span)";

/// Record which copy each action made that went to a mailbox, as far as the
/// server named none, now that the mailbox was read to its end.
///
/// Inputs: the transaction and the mailbox. That holds for actions the server
/// has done and for opposites that wait for the copy. Only those are looked at
/// whose answer came before that reading began, and only once: a finding is
/// not changed again. Returns an error if a statement fails.
pub(crate) fn record_findings(tx: &Transaction<'_>, mailbox: MailboxId) -> Result<()> {
    type Row = (i64, i64, Option<u32>, Option<u32>, u32);
    let open: Vec<Row> = tx
        .prepare_cached(
            "SELECT a.id, a.message_id, a.known_uidvalidity, b.uidvalidity, coalesce(a.known_uid, 0)
             FROM mailbox b CROSS JOIN action a
             WHERE b.id = ?1 AND a.made = 0 AND a.answered_at < b.read_at
               AND ((a.state = 'done' AND a.dest_mailbox_id = b.id AND a.kind IN ('move', 'add_label'))
                    OR (a.state = 'pending' AND a.mailbox_id = b.id AND a.uid = 0
                        AND NOT EXISTS (SELECT 1 FROM action r WHERE r.id = a.reverses AND r.state = 'pending')))",
        )?
        .query_map([mailbox.0], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?)))?
        .collect::<rusqlite::Result<_>>()?;
    for (id, message, known_uidvalidity, stored, known_uid) in open {
        let (finding, uid) = if known_uidvalidity.is_some() && known_uidvalidity != stored {
            (Finding::Unclear, None)
        } else {
            let there = tx
                .prepare_cached(
                    "SELECT uid FROM mailbox_message WHERE mailbox_id = ?1 AND message_id = ?2 AND uid > ?3 ORDER BY uid",
                )?
                .query_map(params![mailbox.0, message, known_uid], |row| row.get(0))?
                .collect::<rusqlite::Result<Vec<u32>>>()?;
            let holds = |condition: &str, uid: u32| -> rusqlite::Result<bool> {
                tx.prepare_cached(&format!("SELECT {condition}"))?
                    .query_row(params![mailbox.0, uid, message, id], |row| row.get(0))
            };
            let mut new = Vec::new();
            for uid in there {
                if !holds(MADE_BY_ANOTHER, uid)? {
                    new.push(uid);
                }
            }
            match new[..] {
                [] => (Finding::None, None),
                [uid] if !holds(MAY_BE_ANOTHERS, uid)? && !holds(IS_ONE_GONE, uid)? => (Finding::Known, Some(uid)),
                [_, ..] => (Finding::Unclear, None),
            }
        };
        tx.execute(
            "UPDATE action SET made = ?2, new_uid = ?3, new_uidvalidity = ?4 WHERE id = ?1",
            params![id, finding.as_number(), uid, uid.and(stored)],
        )?;
    }
    Ok(())
}

/// Find the copy an action made.
///
/// Inputs: the transaction, what is recorded about it, the mailbox it was
/// made in, the message and the flags it had. Nothing is searched: it is the
/// one that was named or found. One the server named under a numbering that was
/// not seen here yet has no row, and is known all the same.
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
    if let Some((uid, uidvalidity)) = traces.named {
        if stored == uidvalidity {
            return Ok(match exact_copy(tx, mailbox, uid, uidvalidity, message)? {
                Some(copy) => MadeCopy::Known(copy, stored),
                None => MadeCopy::NoTelling,
            });
        }
        // Either Rimu has not seen the new numbering, or the name is an old one.
        return Ok(if read_since(tx, mailbox, traces.answered_at)? {
            MadeCopy::NoTelling
        } else {
            MadeCopy::Known(CopyRow { account, uid: uid.into(), flags }, uidvalidity)
        });
    }
    Ok(match traces.finding {
        Finding::NotLooked => MadeCopy::NotLookedFor,
        Finding::None => MadeCopy::None,
        // One that is known has a UID.
        Finding::Unclear | Finding::Known => MadeCopy::NoTelling,
    })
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
    if is_there { copy_at(tx, mailbox, uid) } else { Ok(None) }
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
    let way: Way =
        tx.query_row("SELECT via_mailbox_id, via_uid, via_uidvalidity FROM action WHERE id = ?1", [removal.0], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?;
    let (Some(mailbox), Some(uid), uidvalidity) = way else { return Ok(None) };
    let mailbox = MailboxId(mailbox);
    Ok(exact_copy(tx, mailbox, uid, uidvalidity, message)?.map(|copy| (mailbox, copy)))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every finding is stored as a number that reads back as itself.
    #[test]
    fn every_finding_round_trips() {
        for finding in Finding::ALL {
            assert_eq!(Finding::parse(finding.as_number()).unwrap(), finding);
        }
        assert!(Finding::parse(4).is_err());
    }
}
