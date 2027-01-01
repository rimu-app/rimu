//! Accepted undos that had to be given up, until the user was told.
//!
//! An undo that comes while the server is carrying out the action waits for
//! the server's answer, and may come to nothing: the server never named the
//! copy to take back, that copy is gone or was replaced, the server refuses
//! the opposite, or its mailbox is numbered anew. The user saw it done by then.
//! Each is noted in `lost_undo` (migration 0092) in the transaction that gives
//! it up, and handed out once ([`Store::take_lost_undos`]) if something was
//! lost: not when the undo's effect is there all the same, when the undone
//! action turns out not to have been carried out, or when a later action of the
//! user settles where the message belongs.
//!
//! Such an action is written down with the undo when the server has carried it
//! out (`settling_actions`, migration 0095), also while the undo is still
//! queued. Its own row does not last until the undo is judged: it goes with the
//! folder it moved the message to, with the message, after a day, or when it is
//! undone, which the server may refuse. It counts as long as no undo of it is
//! queued or was carried out.
//!
//! A folder that is renamed on the server is deleted here and comes as a new
//! one. When it is the one the message was to be moved back from, a move out of the
//! new one counts only if that surely takes the same copy ([`note_found`]). It is
//! written down as a negative id, as it does not count any more once another folder
//! turns out to fit as well. Not recognized is a folder that was numbered anew before
//! it was deleted here, nor, where the server gives a renamed folder another
//! UIDVALIDITY, one of several with a copy: the undo is then told as lost although
//! the message was moved on.
//!
//! The user is told the subject a list may show by then ([`withheld!`]). The one
//! kept in the note is for a message that is gone.
//!
//! Undone flag changes are not noted.

use rimu_model::DocId;
use rusqlite::{params, OptionalExtension, Transaction};

use crate::actions::{action_from_row, Action, ActionId, ActionKind, ACTION_COLUMNS};
use crate::copied_moves::may_be_noted;
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::reading_order::{next_tick, read_since};
use crate::types::{AccountId, MailboxId, MailboxRole};
use crate::withheld::shown_subject;

/// What a lost undo was to do.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum LostUndoKind {
    /// Move the message back.
    MoveBack,
    /// Take a label off that had been added.
    RemoveLabel,
    /// Give a label back that had been taken off.
    AddLabel,
}

impl LostUndoKind {
    /// Every kind.
    pub const ALL: [LostUndoKind; 3] = [LostUndoKind::MoveBack, LostUndoKind::RemoveLabel, LostUndoKind::AddLabel];

    /// The name stored in the database.
    fn as_str(self) -> &'static str {
        match self {
            LostUndoKind::MoveBack => "move",
            LostUndoKind::RemoveLabel => "remove_label",
            LostUndoKind::AddLabel => "add_label",
        }
    }

    /// Read a stored name.
    ///
    /// Input: the name. Returns the kind, or [`StoreError::Corrupt`].
    fn parse(name: &str) -> Result<Self> {
        Self::ALL
            .into_iter()
            .find(|kind| kind.as_str() == name)
            .ok_or_else(|| StoreError::Corrupt(format!("lost undo kind {name:?}")))
    }
}

/// An accepted undo that did not happen.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LostUndo {
    /// The message.
    pub message: DocId,
    /// Its subject as a list may show it, empty when that is withheld.
    pub subject: String,
    /// What was to happen to it.
    pub kind: LostUndoKind,
    /// The mailbox it was to be moved back from, if it is there, else another
    /// one it is in. `None` for a label, and for a message that is nowhere.
    pub found_in: Option<MailboxId>,
    /// The mailbox it was to go back to, or the label's; `None` when that was
    /// deleted.
    pub target: Option<MailboxId>,
    /// The target's name on the server.
    pub target_name: String,
}

/// What is known when an undo is given up.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Outcome {
    /// The undone action stands.
    Known,
    /// It stands, but its mailbox has to be read again to find the message.
    Unread,
    /// Whether it, or the undo, was carried out shows only when the mailboxes
    /// are read again: from now on, or after this place in the reading order.
    Unsure {
        /// The place, `None` for now.
        since: Option<i64>,
    },
}

/// Note that an undo is given up.
///
/// Inputs: the transaction, the opposite that was to be sent and what is known
/// about the outcome. Nothing is noted for a flag change, which has no text to
/// tell it with, nor for a deletion, which is never an opposite.
pub(crate) fn note(tx: &Transaction<'_>, opposite: &Action, outcome: Outcome) -> Result<()> {
    let Some((kind, source, target)) = aim_of(opposite) else { return Ok(()) };
    let (read_after, unsure) = match outcome {
        Outcome::Known => (0, false),
        Outcome::Unread => (next_tick(tx)?, false),
        Outcome::Unsure { since: Some(since) } => (since, true),
        Outcome::Unsure { since: None } => (next_tick(tx)?, true),
    };
    tx.execute(
        concat!(
            "INSERT INTO lost_undo (account_id, action_id, message_id, subject, kind, source_mailbox_id,
                                    target_mailbox_id, target_name, read_after, unsure, settling_actions,
                                    newest_mailbox)
             SELECT ?1, ?2, m.id, ",
            shown_subject!("m"),
            ", ?4, ?5, b.id, b.name, ?7, ?8,
                    coalesce((SELECT settling_actions FROM action WHERE id = ?2), '[]'),
                    (SELECT id FROM mailbox_id_floor WHERE one = 1)
             FROM message m, mailbox b WHERE m.id = ?3 AND b.id = ?6"
        ),
        params![
            opposite.account.0,
            opposite.id.0,
            opposite.doc_id as i64,
            kind.as_str(),
            source.map(|mailbox| mailbox.0),
            target.0,
            read_after,
            unsure,
        ],
    )?;
    Ok(())
}

/// Take what may be from inside an encrypted message out of the notes, when that
/// may not be shown any more.
///
/// Input: the transaction that forbids it. A note gets the subject its message has
/// now if that is known to say nothing from inside, and otherwise none: nobody can
/// tell any more where the subject of a message that is gone was from.
pub(crate) fn forget_encrypted_subjects(tx: &Transaction<'_>) -> Result<()> {
    tx.execute(
        "UPDATE lost_undo SET subject = coalesce(
             (SELECT m.subject FROM message m WHERE m.id = lost_undo.message_id AND m.outside_only = 1), '')",
        [],
    )?;
    Ok(())
}

/// What an opposite is to do.
///
/// Input: the opposite. Returns the kind, where the message is to be moved back
/// from and where to, or the label's mailbox; `None` for a flag change and for a
/// deletion.
fn aim_of(opposite: &Action) -> Option<(LostUndoKind, Option<MailboxId>, MailboxId)> {
    match opposite.kind {
        ActionKind::Move { dest } => Some((LostUndoKind::MoveBack, Some(opposite.mailbox), dest)),
        ActionKind::RemoveLabel => Some((LostUndoKind::RemoveLabel, None, opposite.mailbox)),
        ActionKind::AddLabel { label } => Some((LostUndoKind::AddLabel, None, label)),
        ActionKind::SetFlags { .. } | ActionKind::Delete => None,
    }
}

/// Write down what an action that the server carried out means for the undos of
/// changes to the same message that came before it, given up or still queued.
///
/// Inputs: the transaction and the action. One that settles what such an undo
/// was about is added to it, with a negative id if only because of the new mailbox
/// that was taken for the source. An undo itself settles nothing: what it reversed is
/// taken out again, for good.
pub(crate) fn note_done(tx: &Transaction<'_>, action: &Action) -> Result<()> {
    let message = action.doc_id as i64;
    let reversed: Option<i64> =
        tx.prepare_cached("SELECT reverses FROM action WHERE id = ?1")?.query_row([action.id.0], |row| row.get(0))?;
    if let Some(reversed) = reversed {
        for table in ["lost_undo", "action"] {
            tx.prepare_cached(&format!(
                "UPDATE {table}
                 SET settling_actions = (SELECT json_group_array(value) FROM json_each(settling_actions)
                                         WHERE abs(value) <> ?2)
                 WHERE message_id = ?1 AND settling_actions <> '[]'"
            ))?
            .execute([message, reversed])?;
        }
        return Ok(());
    }
    let given_up = tx
        .prepare_cached(
            "SELECT id, source_mailbox_id, target_mailbox_id FROM lost_undo WHERE message_id = ?1 AND action_id < ?2",
        )?
        .query_map([message, action.id.0], |row| {
            let mailbox = |id: Option<i64>| id.map(MailboxId);
            Ok((row.get(0)?, mailbox(row.get(1)?), mailbox(row.get(2)?)))
        })?
        .collect::<rusqlite::Result<Vec<(i64, _, _)>>>()?;
    let queued = tx
        .prepare_cached(&format!(
            "SELECT {ACTION_COLUMNS} FROM action
             WHERE message_id = ?1 AND id < ?2 AND state = 'pending' AND reverses IS NOT NULL"
        ))?
        .query_map([message, action.id.0], action_from_row)?
        .collect::<rusqlite::Result<Result<Vec<_>>>>()??;
    let queued = queued.iter().filter_map(|undo| {
        let (_, source, target) = aim_of(undo)?;
        Some((undo.id.0, (source, false), Some(target)))
    });
    let mut undos = Vec::new();
    for (id, source, target) in given_up {
        undos.push(("lost_undo", (id, source_of(tx, (id, source), action)?, target)));
    }
    undos.extend(queued.map(|undo| ("action", undo)));
    for (table, (id, (source, is_taken), target)) in undos {
        if settles(tx, (source, target), action)? {
            let is_certain = !is_taken || settles(tx, (None, target), action)?;
            let entry = if is_certain { action.id.0 } else { -action.id.0 };
            tx.prepare_cached(&format!(
                "UPDATE {table} SET settling_actions = json_insert(settling_actions, '$[#]', ?2) WHERE id = ?1"
            ))?
            .execute([id, entry])?;
        }
    }
    Ok(())
}

/// Keep what tells a folder that is deleted here when it comes back under another
/// name, for the undos that were to move a message back from it.
///
/// Inputs: the transaction and the mailbox, which still has its copies. On Gmail
/// All Mail has each message as well, so none is only in one mailbox. One that was
/// itself taken for a deleted one ([`note_found`]) and does not have the message any
/// more says nothing new.
pub(crate) fn note_retired(tx: &Transaction<'_>, mailbox: MailboxId) -> Result<()> {
    tx.prepare_cached(
        "UPDATE lost_undo SET
             source_uidvalidity = (
                 SELECT b.uidvalidity FROM mailbox b WHERE b.id = ?1
                 AND NOT EXISTS (SELECT 1 FROM mailbox o WHERE o.account_id = b.account_id AND o.id <> b.id
                                 AND o.uidvalidity = b.uidvalidity)),
             source_uids = (SELECT json_group_array(mm.uid) FROM mailbox_message mm
                            WHERE mm.mailbox_id = ?1 AND mm.message_id = lost_undo.message_id AND mm.uid > 0),
             source_was_only =
                 EXISTS (SELECT 1 FROM mailbox_message mm
                         WHERE mm.message_id = lost_undo.message_id AND mm.mailbox_id = ?1)
                 AND NOT EXISTS (SELECT 1 FROM mailbox_message mm
                                 WHERE mm.message_id = lost_undo.message_id AND mm.mailbox_id <> ?1)
                 AND EXISTS (SELECT 1 FROM message m WHERE m.id = lost_undo.message_id AND m.gm_msgid IS NULL)
         WHERE source_mailbox_id = ?1 AND kind = ?2
           AND ((source_uidvalidity IS NULL AND NOT source_was_only)
                OR EXISTS (SELECT 1 FROM mailbox_message mm
                           WHERE mm.mailbox_id = ?1 AND mm.message_id = lost_undo.message_id))",
    )?
    .execute(params![mailbox.0, LostUndoKind::MoveBack.as_str()])?;
    Ok(())
}

/// Compare a copy that was found on the server with the sources that were deleted here.
///
/// Inputs: the transaction, the mailbox, the UID and the message. To be called for
/// every copy a reading stores, as it may be gone when the user moves another one on,
/// and again when the server answered ([`note_answer`]).
///
/// A new mailbox becomes the source of a note if the copy has the numbers of the old
/// one, or if that was the only one there was. When a second copy fits as well, nobody
/// can tell which is the one, and the note has no source any more. What moves out of a
/// mailbox that was taken for the source settled ([`note_done`]) is open again then.
/// The numbers say more than that there was one copy only. A copy that an action of
/// the user made is no other one: any where the server may have carried one out,
/// unless it named another UID, and any that is noted as the copy of a move whose
/// original it did not delete.
pub(crate) fn note_found(tx: &Transaction<'_>, mailbox: MailboxId, uid: i64, message: i64) -> Result<()> {
    let notes = tx
        .prepare_cached(&format!(
            "SELECT l.id, l.source_mailbox_id IS NOT NULL, l.source_was_only, b.id > l.newest_mailbox,
                    l.source_uidvalidity IS b.uidvalidity AND b.uidvalidity IS NOT NULL
                        AND EXISTS (SELECT 1 FROM json_each(l.source_uids) WHERE value = ?3),
                    EXISTS (SELECT 1 FROM action a WHERE a.message_id = l.message_id AND a.id > l.action_id
                            AND a.dest_mailbox_id = b.id AND (a.state = 'done' OR a.claimed > 0)
                            AND (a.new_uid IS NULL OR a.new_uid = ?3 OR a.new_uidvalidity IS NOT b.uidvalidity))
                    OR EXISTS (SELECT 1 FROM copied_move c WHERE c.message_id = l.message_id AND c.mailbox_id = b.id
                               AND iif(c.uid IS NULL, {}, c.uid = ?3 AND c.uidvalidity IS b.uidvalidity))
             FROM lost_undo l JOIN mailbox b ON b.id = ?2
             WHERE l.message_id = ?1 AND l.source_mailbox_id IS NOT b.id
               AND (l.source_uidvalidity IS NOT NULL OR l.source_was_only)",
            may_be_noted("?3", "b.uidvalidity")
        ))?
        .query_map(params![message, mailbox.0, uid], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?, row.get(5)?))
        })?
        .collect::<rusqlite::Result<Vec<(i64, bool, bool, bool, bool, bool)>>>()?;
    for (note, has_source, was_only, is_new, has_numbers, is_own) in notes {
        let has_numbers = is_new && has_numbers;
        if is_own || !(has_numbers || was_only) {
            continue;
        }
        // Whether the source it has was taken for the same reason.
        let is_second = has_source && was_only != has_numbers;
        let source = (is_new && !is_second).then_some(mailbox.0);
        tx.prepare_cached(
            "UPDATE lost_undo SET
                 source_mailbox_id = ?2,
                 source_uidvalidity = iif(?3 AND ?2 IS NULL, NULL, source_uidvalidity),
                 source_was_only = NOT ?3 AND ?2 IS NOT NULL,
                 settling_actions = (SELECT json_group_array(value) FROM json_each(settling_actions) WHERE value > 0)
             WHERE id = ?1",
        )?
        .execute(params![note, source, has_numbers])?;
    }
    Ok(())
}

/// Compare the copies in the mailbox an action was to put a message in once more
/// ([`note_found`]), now that the server's answer tells which of them it made. One that
/// was there only until then is not compared.
///
/// Inputs: the transaction and the action, whose row has the answer or is gone. To be
/// called before [`note_done`].
pub(crate) fn note_answer(tx: &Transaction<'_>, action: &Action) -> Result<()> {
    let Some(dest) = action.kind.copies_to() else { return Ok(()) };
    let message = action.doc_id as i64;
    let copies = tx
        .prepare_cached("SELECT uid FROM mailbox_message WHERE mailbox_id = ?1 AND message_id = ?2 AND uid > 0")?
        .query_map([dest.0, message], |row| row.get(0))?
        .collect::<rusqlite::Result<Vec<i64>>>()?;
    for uid in copies {
        note_found(tx, dest, uid, message)?;
    }
    Ok(())
}

/// Where a message was to be moved back from, as a later action on it sees it.
///
/// Inputs: the transaction, the note with its source, and the action. Returns the
/// source and whether that is a new mailbox taken for the one that was deleted here
/// ([`note_found`]). There is none if that was told by its numbers and the action
/// takes another copy out of it.
fn source_of(
    tx: &Transaction<'_>,
    (note, source): (i64, Option<MailboxId>),
    action: &Action,
) -> Result<(Option<MailboxId>, bool)> {
    let (is_taken, is_the_copy): (bool, bool) = tx
        .prepare_cached(
            "SELECT source_uidvalidity IS NOT NULL OR source_was_only,
                    source_uidvalidity IS NULL OR source_was_only
                        OR (source_uidvalidity IS ?2
                            AND EXISTS (SELECT 1 FROM json_each(source_uids) WHERE value = ?3))
             FROM lost_undo WHERE id = ?1",
        )?
        .query_row(params![note, action.uidvalidity, action.uid], |row| Ok((row.get(0)?, row.get(1)?)))?;
    Ok((source.filter(|_| is_the_copy), is_taken))
}

/// Whether an action is the opposite of another one.
///
/// Inputs: the transaction and the action.
pub(crate) fn is_undo(tx: &Transaction<'_>, id: ActionId) -> Result<bool> {
    Ok(tx.prepare_cached("SELECT 1 FROM action WHERE id = ?1 AND reverses IS NOT NULL")?.exists([id.0])?)
}

/// A noted undo as stored.
struct Noted {
    /// The note's id.
    id: i64,
    /// The undo's own action.
    action: i64,
    /// Where the message was to be moved from.
    source: Option<MailboxId>,
    /// The place in the reading order it waits for.
    read_after: i64,
    /// Whether only what is found counts.
    unsure: bool,
    /// What is told; `found_in` is not known yet.
    lost: LostUndo,
}

impl Store {
    /// The undos given up since the last call, each handed out once.
    ///
    /// Input: the account. To be called when a sync round or a delivery has
    /// come to its end and can tell the user. One of which nothing was lost is
    /// forgotten. One whose mailboxes have to be read first stays for a later
    /// call, and so does one that a queued action of the user would settle.
    /// Returns the others in the order they were given up, each message once
    /// for the same undo and with the subject a list may show of it now.
    pub fn take_lost_undos(&self, account: AccountId) -> Result<Vec<LostUndo>> {
        const NOTED: &str = concat!(
            "SELECT l.id, l.action_id, l.message_id, coalesce((SELECT ",
            shown_subject!("m"),
            " FROM message m WHERE m.id = l.message_id), l.subject), l.kind, l.source_mailbox_id,
                    l.target_mailbox_id, l.target_name, l.read_after, l.unsure
             FROM lost_undo l WHERE l.account_id = ?1 ORDER BY l.id"
        );
        if !self.read(|conn| Ok(conn.prepare_cached(NOTED)?.exists([account.0])?))? {
            return Ok(Vec::new());
        }
        self.write(|tx| {
            let notes = tx
                .prepare_cached(NOTED)?
                .query_map([account.0], noted_from_row)?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            let mut taken: Vec<LostUndo> = Vec::new();
            for noted in notes {
                let noted = noted?;
                if !was_read(tx, &noted)? {
                    continue;
                }
                let settled = settled_since(tx, &noted)?;
                if settled == Settled::Maybe {
                    continue;
                }
                tx.execute("DELETE FROM lost_undo WHERE id = ?1", [noted.id])?;
                if settled == Settled::Yes {
                    continue;
                }
                if let Some(lost) = what_was_lost(tx, noted)? {
                    if !taken.contains(&lost) {
                        taken.push(lost);
                    }
                }
            }
            Ok(taken)
        })
    }
}

/// Read a row of `lost_undo`, as [`Store::take_lost_undos`] selects it.
///
/// Input: the row. Returns the note; the inner error reports an unknown kind.
fn noted_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<Result<Noted>> {
    let kind = match LostUndoKind::parse(&row.get::<_, String>(4)?) {
        Ok(kind) => kind,
        Err(error) => return Ok(Err(error)),
    };
    Ok(Ok(Noted {
        id: row.get(0)?,
        action: row.get(1)?,
        source: row.get::<_, Option<i64>>(5)?.map(MailboxId),
        read_after: row.get(8)?,
        unsure: row.get(9)?,
        lost: LostUndo {
            message: row.get::<_, i64>(2)? as DocId,
            subject: row.get(3)?,
            kind,
            found_in: None,
            target: row.get::<_, Option<i64>>(6)?.map(MailboxId),
            target_name: row.get(7)?,
        },
    }))
}

/// Whether the mailboxes a note is about were read as far as it needs.
///
/// Inputs: the transaction and the note. One that is deleted holds nothing.
fn was_read(tx: &Transaction<'_>, noted: &Noted) -> Result<bool> {
    if noted.read_after == 0 {
        return Ok(true);
    }
    for mailbox in [noted.source, noted.lost.target].into_iter().flatten() {
        if !read_since(tx, mailbox, noted.read_after)? {
            return Ok(false);
        }
    }
    Ok(true)
}

/// Compare a given-up undo with where the message is.
///
/// Inputs: the transaction and the note, whose mailboxes were read and which
/// no later action settles. Returns what to tell, or `None` when the undo's
/// effect is there or there was nothing to undo.
fn what_was_lost(tx: &Transaction<'_>, noted: Noted) -> Result<Option<LostUndo>> {
    let Noted { source, unsure, mut lost, .. } = noted;
    let in_target = is_in(tx, lost.target, lost.message)?;
    match lost.kind {
        LostUndoKind::MoveBack => {
            let in_source = is_in(tx, source, lost.message)?;
            if in_target || (unsure && !in_source) {
                return Ok(None);
            }
            lost.found_in = if in_source { source } else { elsewhere(tx, lost.message)? };
        }
        LostUndoKind::RemoveLabel if !in_target => return Ok(None),
        LostUndoKind::AddLabel if in_target => return Ok(None),
        LostUndoKind::RemoveLabel | LostUndoKind::AddLabel => {}
    }
    Ok(Some(lost))
}

/// Whether the user has settled what a given-up undo was about.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Settled {
    /// No: the message is still where they did not want it.
    No,
    /// By an action that the server may still refuse or the user undo.
    Maybe,
    /// By an action that was carried out.
    Yes,
}

/// Whether an action after a given-up undo settles where the message belongs.
///
/// Inputs: the transaction and the note. An action that was refused or undone
/// does not count, nor does another undo: one gesture may undo the moves of
/// two copies. Those that were carried out are in the note ([`note_done`]).
fn settled_since(tx: &Transaction<'_>, noted: &Noted) -> Result<Settled> {
    let is_settled = tx
        .prepare_cached(
            "SELECT 1 FROM lost_undo l, json_each(l.settling_actions) s WHERE l.id = ?1
               AND NOT EXISTS (SELECT 1 FROM action o WHERE o.message_id = l.message_id AND o.reverses = abs(s.value))",
        )?
        .exists([noted.id])?;
    if is_settled {
        return Ok(Settled::Yes);
    }
    let queued = tx
        .prepare_cached(&format!(
            "SELECT {ACTION_COLUMNS} FROM action a
             WHERE message_id = ?1 AND id > ?2 AND state = 'pending' AND reverses IS NULL
               AND NOT EXISTS (SELECT 1 FROM action o WHERE o.message_id = ?1 AND o.reverses = a.id)"
        ))?
        .query_map(params![noted.lost.message as i64, noted.action], action_from_row)?
        .collect::<rusqlite::Result<Result<Vec<_>>>>()??;
    for action in queued {
        let (source, _) = source_of(tx, (noted.id, noted.source), &action)?;
        if settles(tx, (source, noted.lost.target), &action)? {
            return Ok(Settled::Maybe);
        }
    }
    Ok(Settled::No)
}

/// Whether an action, once carried out, settles what an undo was about.
///
/// Inputs: the transaction, the source and the target of the undo (of a label
/// only the target) and the action, a later one on the same message. It does
/// when it
///
/// - puts the message into the undo's target, or takes it out of there;
/// - moves it away from where it was to be moved back from, or deletes it there;
/// - takes a Gmail message out of all its mailboxes.
///
/// Anything else leaves the undo as undone as it was. A label is added through
/// a copy that stays, so the mailbox of that copy says nothing.
fn settles(
    tx: &Transaction<'_>,
    (source, target): (Option<MailboxId>, Option<MailboxId>),
    action: &Action,
) -> Result<bool> {
    let at = Some(action.mailbox);
    let from_target = at == target;
    // Only a move back has a source.
    let from_source = at == source;
    Ok(match action.kind {
        ActionKind::SetFlags { .. } => false,
        ActionKind::Move { dest } => {
            from_target
                || from_source
                || Some(dest) == target
                || (is_trash_or_junk(tx, dest)? && is_on_gmail(tx, action.doc_id)?)
        }
        ActionKind::AddLabel { label } => Some(label) == target,
        ActionKind::RemoveLabel => from_target,
        ActionKind::Delete => from_target || from_source || is_on_gmail(tx, action.doc_id)?,
    })
}

/// Whether a mailbox is a Trash or Spam. On Gmail a message in one of them is
/// in no other mailbox.
fn is_trash_or_junk(tx: &Transaction<'_>, mailbox: MailboxId) -> Result<bool> {
    Ok(tx.prepare_cached("SELECT 1 FROM mailbox WHERE id = ?1 AND role IN (?2, ?3)")?.exists(params![
        mailbox.0,
        MailboxRole::Trash.as_str(),
        MailboxRole::Junk.as_str()
    ])?)
}

/// Whether a message is on Gmail.
fn is_on_gmail(tx: &Transaction<'_>, message: DocId) -> Result<bool> {
    Ok(tx.prepare_cached("SELECT 1 FROM message WHERE id = ?1 AND gm_msgid IS NOT NULL")?.exists([message as i64])?)
}

/// Whether a message is listed in a mailbox; false for a deleted one.
fn is_in(tx: &Transaction<'_>, mailbox: Option<MailboxId>, message: DocId) -> Result<bool> {
    let Some(mailbox) = mailbox else { return Ok(false) };
    Ok(tx
        .prepare_cached("SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND message_id = ?2")?
        .exists(params![mailbox.0, message as i64])?)
}

/// Any mailbox a message is in, one that is not All Mail before that.
fn elsewhere(tx: &Transaction<'_>, message: DocId) -> Result<Option<MailboxId>> {
    Ok(tx
        .prepare_cached(
            "SELECT b.id FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
             WHERE mm.message_id = ?1 ORDER BY b.role IS ?2, b.id LIMIT 1",
        )?
        .query_row(params![message as i64, MailboxRole::All.as_str()], |row| row.get(0).map(MailboxId))
        .optional()?)
}
