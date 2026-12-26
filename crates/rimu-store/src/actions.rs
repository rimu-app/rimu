//! The offline action queue.
//!
//! A user action (mark read, star, archive, delete, move) is applied to the
//! local rows at once, so the UI updates without waiting for the network, and
//! recorded in the `action` table. The sync engine later replays the queue to
//! the server and calls [`Store::complete_action`] or
//! [`Store::reject_action`]. Until an action is sent it can be undone with
//! [`Store::undo_action`], which restores the rows exactly; after it was sent
//! it can still be undone for a day with [`Store::reverse_action`], which
//! queues the opposite action.
//!
//! A moved message appears in the destination mailbox immediately as a
//! placeholder copy with a negative UID (`-action id`), because the server
//! has not assigned the real UID yet.
//!
//! Right before its first command goes out an action is claimed
//! ([`Store::claim_action`]): undone up to then it is not sent, and undone
//! later its opposite is queued behind it, since the server may carry it out
//! (or has). A claim holds nothing up: the action is due as before, and is
//! sent again when the connection broke or the app quit before the answer.
//! The opposite of a move or an added label acts on the copy these make,
//! whose UID is not known yet. It is queued with UID 0, is not due, and gets
//! the UID the server names in its answer, or is given up without one
//! ([`settle`]).
//!
//! On Gmail a mailbox is a label and one message can carry several. Adding a
//! label keeps the copy acted on and puts a placeholder in the label's
//! mailbox, like a move that leaves the source alone; removing a label drops
//! the copy in the label's mailbox and nothing else.

use std::collections::HashSet;

use rimu_model::DocId;
use rusqlite::{params, OptionalExtension, Row, Transaction};

use crate::accounts::begin_generation;
use crate::batches::{BatchId, RENUMBERED};
use crate::copied_moves::{self, ServerPlace};
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::lost_undos::{self, Outcome};
use crate::made_copies::{self, KnownUids};
use crate::reading_order::{next_tick, read_since};
use crate::query::{copy_elsewhere_in, OtherCopy};
use crate::types::{AccountId, Flags, MailboxId};

/// Row id of a queued action.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ActionId(pub i64);

/// What a queued action does on the server.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ActionKind {
    /// Add and remove flags on the copy.
    SetFlags {
        /// Flags to add.
        add: Flags,
        /// Flags to remove.
        remove: Flags,
    },
    /// Move the copy to another mailbox of the same account.
    Move {
        /// Destination mailbox.
        dest: MailboxId,
    },
    /// Give the message another label (Gmail): the copy acted on stays and a
    /// copy appears in the label's mailbox.
    AddLabel {
        /// The label's mailbox.
        label: MailboxId,
    },
    /// Take a label off the message (Gmail): the copy acted on is the one in
    /// the label's mailbox, and only that copy goes.
    RemoveLabel,
    /// Delete the copy for good (Trash and Spam only). Always part of a
    /// batch (see `deletions.rs`) and never reversible once sent.
    Delete,
}

impl ActionKind {
    /// The mailbox this puts a copy into, if it does.
    pub(crate) fn copies_to(self) -> Option<MailboxId> {
        match self {
            ActionKind::Move { dest } | ActionKind::AddLabel { label: dest } => Some(dest),
            ActionKind::SetFlags { .. } | ActionKind::RemoveLabel | ActionKind::Delete => None,
        }
    }
}

/// One queued action.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Action {
    /// Row id; actions are replayed in ascending id order.
    pub id: ActionId,
    /// Owning account.
    pub account: AccountId,
    /// Mailbox of the copy acted on.
    pub mailbox: MailboxId,
    /// UID of the copy acted on.
    pub uid: u32,
    /// The message.
    pub doc_id: DocId,
    /// What to do.
    pub kind: ActionKind,
    /// How many times sending was attempted.
    pub attempts: u32,
    /// The UIDVALIDITY stored for the copy's mailbox when the action was
    /// queued: the numbering `uid` belongs to (migration 0026). `None` for
    /// an action queued before that migration, or while the mailbox had none
    /// stored (copies left by an earlier version's unfinished first download).
    pub uidvalidity: Option<u32>,
    /// The batch it belongs to when it was queued with many others, which
    /// are sent and undone together (see `batches.rs`); `None` for an action
    /// on one message.
    pub batch: Option<BatchId>,
    /// Whether it is a flag change that takes back one the server refused
    /// and may have carried out in part (migration 0068). It has that one's
    /// id. Its flags are compared with the server's before anything is sent.
    pub takes_back: bool,
}

/// What of an action the server refused, which tells what it did of the rest.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refused {
    /// The first of the action's own commands: this attempt changed nothing.
    First,
    /// A later one, after it carried out those before.
    Later,
    /// Something that comes before them, like opening the mailbox: this
    /// attempt says nothing about the ones before it.
    Before,
}

/// How long a completed action stays reversible, in seconds.
pub(crate) const DONE_RETENTION_SECS: i64 = 86_400;

/// The shortest and longest pause before an action the server refused for a
/// passing reason is sent again, in seconds.
pub(crate) const REFUSED_PAUSE_SECS: std::ops::RangeInclusive<i64> = 60..=3_600;

/// How long such an action is tried before it counts as refused, in seconds.
pub(crate) const REFUSED_PATIENCE_SECS: i64 = 86_400;

/// SQL for `action.claimed` when an action is taken for sending: 1, or 2 when
/// an earlier claim got no answer, so the server may have carried it out.
pub(crate) const CLAIM: &str = "min(claimed + 1, 2)";

/// SQL for `action.claimed` after a passing refusal; `?5` is whether the
/// first of the action's own commands was refused. Only that ends a claim,
/// and only one made for that command.
pub(crate) const UNCLAIM: &str = "CASE WHEN ?5 AND claimed <= 1 THEN 0 ELSE claimed END";

/// Columns selected for an [`Action`], in the order [`action_from_row`] reads them.
pub(crate) const ACTION_COLUMNS: &str =
    "id, account_id, mailbox_id, uid, message_id, kind, add_flags, remove_flags, dest_mailbox_id, \
     attempts, uidvalidity, batch_id, takes_back";

/// Where a queued action is sent, as [`Store::action_to_send`] read it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActionTarget {
    /// The mailbox the command is sent in: the acted-on copy's, or for a
    /// removed Gmail label the mailbox of another copy of the message.
    pub mailbox: MailboxId,
    /// That mailbox's name as the server lists it.
    pub mailbox_name: String,
    /// The UID the command names there.
    pub uid: u32,
    /// The UIDVALIDITY that UID belongs to: recorded with the action, or for
    /// an action without one (and for the other copy of a removed label) the
    /// one stored for the mailbox, read together with the UID. `None` when
    /// it is not known.
    pub uidvalidity: Option<u32>,
    /// The action's other mailbox: the destination of a move or an added
    /// label, or the label's own mailbox for a removed label.
    pub other_name: Option<String>,
    /// For the undo of an added label, the copy that made: the label is taken
    /// off only while that copy is there.
    pub label_copy: Option<LabelCopy>,
}

/// The copy an added Gmail label made, to be taken away again.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LabelCopy {
    /// Where it is on the server.
    pub place: ServerPlace,
    /// Gmail's id of the message, by which another copy there is found.
    pub gmail_id: Option<u64>,
}

/// Whether and where a queued action can be sent ([`Store::action_to_send`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ToSend {
    /// It is no longer queued.
    NotQueued,
    /// A removed label whose message has no server copy in another mailbox
    /// to reach its labels from.
    NoOtherCopy,
    /// Send it there.
    Ready(ActionTarget),
}

/// Whether a command for an action may be sent ([`Store::claim_action_for`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Claim {
    /// No: it is no longer queued.
    NotQueued,
    /// There is nothing to send: the message has the label to be added.
    HasLabel,
    /// No: the label an undo is to take off was given again meanwhile, by
    /// another copy than the one the undone action made.
    LabelReplaced,
    /// Send it. A copy among these UIDs of the other mailbox is not one the
    /// command makes.
    Send(KnownUids),
}

/// What became of the opposites that waited for their copies
/// ([`Store::settle_undone_actions`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct UndoneActions {
    /// Those that can be sent now.
    pub ready: usize,
    /// Those given up because the server did not name the copy they are about,
    /// or it is gone: the undone action stands.
    pub given_up: usize,
}

/// The stored facts about a copy that an action needs.
#[derive(Debug)]
pub(crate) struct CopyRow {
    /// Owning account.
    pub(crate) account: i64,
    /// UID of the copy.
    pub(crate) uid: i64,
    /// Flags before the action.
    pub(crate) flags: u32,
}

impl CopyRow {
    /// Read a copy from a row of its account, UID and flags.
    ///
    /// Input: the row. Returns the copy.
    pub(crate) fn from_row(row: &Row<'_>) -> rusqlite::Result<Self> {
        Ok(Self { account: row.get(0)?, uid: row.get(1)?, flags: row.get(2)? })
    }
}

impl Store {
    /// Change the flags of a message's copy now and queue the change for the server.
    ///
    /// Inputs: the mailbox the user is looking at, the message, the flags to
    /// add and to remove, the current time in Unix seconds and the undo
    /// window in seconds (the action is not sent before `now + delay`).
    /// Returns the action id, `None` when the flags already have the wanted
    /// values, [`StoreError::NotFound`] when the message has no copy in that
    /// mailbox, or [`StoreError::MovePending`] for a placeholder copy. On
    /// Gmail the message's other copies change with it, since its flags are
    /// the same under every label.
    pub fn enqueue_set_flags(
        &self,
        mailbox: MailboxId,
        doc_id: DocId,
        add: Flags,
        remove: Flags,
        now: i64,
        delay: i64,
    ) -> Result<Option<ActionId>> {
        self.write(|tx| {
            let copy = find_copy(tx, mailbox, doc_id)?;
            queue_set_flags(tx, &copy, mailbox, doc_id, add, remove, now + delay)
        })
    }

    /// Move a message's copy to another mailbox now and queue the move for the server.
    ///
    /// Inputs: the source mailbox, the message, the destination mailbox (same
    /// account), the current time in Unix seconds and the undo window in
    /// seconds. The copy leaves the source at once and a placeholder appears
    /// in the destination, and a snooze of the message's conversation (or
    /// its returned marker) ends. Returns the action id, or the same errors
    /// as [`Store::enqueue_set_flags`]; a different-account or identical
    /// destination is [`StoreError::NotFound`].
    pub fn enqueue_move(
        &self,
        mailbox: MailboxId,
        doc_id: DocId,
        dest: MailboxId,
        now: i64,
        delay: i64,
    ) -> Result<ActionId> {
        self.write(|tx| queue_move(tx, mailbox, doc_id, dest, now + delay))
    }

    /// Give a message another label now and queue the change for the server.
    ///
    /// Inputs: the mailbox the user is looking at, the message, the label's
    /// mailbox (same account), the current time in Unix seconds and the undo
    /// window in seconds. The copy stays where it is and a placeholder
    /// appears in the label's mailbox. Returns the action id, `None` when
    /// the message already has a copy there, or the same errors as
    /// [`Store::enqueue_move`].
    pub fn enqueue_add_label(
        &self,
        mailbox: MailboxId,
        doc_id: DocId,
        label: MailboxId,
        now: i64,
        delay: i64,
    ) -> Result<Option<ActionId>> {
        self.write(|tx| queue_add_label(tx, mailbox, doc_id, label, now + delay))
    }

    /// Take a label off a message now and queue the change for the server.
    ///
    /// Inputs: the label's mailbox, the message, the current time in Unix
    /// seconds and the undo window in seconds. The copy in the label's
    /// mailbox goes at once; the message's other copies stay. Returns the
    /// action id, [`StoreError::NotFound`] when the message has no copy
    /// there, or [`StoreError::MovePending`] for a placeholder copy.
    pub fn enqueue_remove_label(&self, label: MailboxId, doc_id: DocId, now: i64, delay: i64) -> Result<ActionId> {
        self.write(|tx| queue_remove_label(tx, label, doc_id, now + delay))
    }

    /// Undo an action that is still queued.
    ///
    /// Input: the action id. The local rows go back to what they were before
    /// the action. One not claimed for sending yet leaves the queue; for a
    /// claimed one ([`Store::claim_action`]) the opposite is queued behind
    /// it. Returns true when it was undone, false when the action is no
    /// longer queued (already sent, rejected or undone), was undone before,
    /// cannot be reversed, or belongs to a batch, which is undone as a whole
    /// ([`Store::undo_batch`]).
    pub fn undo_action(&self, id: ActionId) -> Result<bool> {
        self.write(|tx| undo_queued(tx, id))
    }

    /// Undo several actions as one, such as those of a whole conversation.
    ///
    /// Inputs: the action ids in the order they were made, and the current
    /// time in Unix seconds. The newest is undone first: one still queued as
    /// by [`Store::undo_action`], one the server has applied as by
    /// [`Store::reverse_action`]. One that can no longer be undone either way
    /// stays as it is and does not keep the others from it. Returns true only
    /// if every one was undone, or an error with none of them undone.
    pub fn undo_actions(&self, ids: &[ActionId], now: i64) -> Result<bool> {
        self.write(|tx| {
            let mut all = true;
            for id in ids.iter().rev() {
                all &= undo_queued(tx, *id)? || reverse_done(tx, *id, now)?.is_some();
            }
            Ok(all)
        })
    }

    /// Take a queued action for sending, right before its first command.
    ///
    /// Input: the action id. One statement decides between this and an undo:
    /// from here on the action is not taken back, only refused by the server
    /// or followed by its opposite ([`Store::undo_action`]). An action
    /// claimed before (its connection broke, or the app quit, before the
    /// server's answer) is claimed again. Returns false when it is no longer
    /// queued and must not be sent.
    pub fn claim_action(&self, id: ActionId) -> Result<bool> {
        self.write(|tx| claim(tx, id))
    }

    /// [`Store::claim_action`] with the copy its command names.
    ///
    /// Inputs: the action id and where it is sent
    /// ([`Store::action_to_send`]). A label is taken off through a copy in
    /// another mailbox; which one that was is kept for an undo, which gives
    /// the label back through it. A label the message has by now is not
    /// claimed, since adding it again changes nothing; one that is given back
    /// is, as nobody knows whether a removal without an answer was carried out.
    /// Nor is the undo of an added label claimed once a sync has recorded
    /// another copy there than the one that label made: the server was asked
    /// for that one before the mailbox of the command was opened.
    /// Returns whether to send the command, and for one that makes a copy which
    /// UIDs were there before.
    pub fn claim_action_for(&self, id: ActionId, target: &ActionTarget) -> Result<Claim> {
        self.write(|tx| {
            let Some(Queued { action, .. }) = load_action(tx, id)? else { return Ok(Claim::NotQueued) };
            let known = match action.kind {
                ActionKind::AddLabel { label } if has_label(tx, id, label, action.doc_id)? => {
                    return Ok(Claim::HasLabel);
                }
                ActionKind::AddLabel { label: dest } | ActionKind::Move { dest } => made_copies::known_uids(tx, dest)?,
                ActionKind::SetFlags { .. } | ActionKind::RemoveLabel | ActionKind::Delete => KnownUids::default(),
            };
            if let Some(copy) = &target.label_copy {
                if label_replaced(tx, copy, action.doc_id)? {
                    return Ok(Claim::LabelReplaced);
                }
            }
            made_copies::note_way(tx, id, target.mailbox, target.uid, target.uidvalidity)?;
            Ok(if claim(tx, id)? { Claim::Send(known) } else { Claim::NotQueued })
        })
    }

    /// Give the opposites of undone moves and added labels the copy they act
    /// on, or give them up, once the server had its last word on those.
    ///
    /// Input: the account. Called after such an action was sent, before the
    /// due actions are read and at the end of a sync; see `settle`. Returns how
    /// many can be sent now that could not before, and how many were given up.
    pub fn settle_undone_actions(&self, account: AccountId) -> Result<UndoneActions> {
        const WAITING: &str = "SELECT id FROM action WHERE account_id = ?1 AND state = 'pending' AND uid = 0 ORDER BY id";
        if !self.read(|conn| Ok(conn.prepare_cached(WAITING)?.exists([account.0])?))? {
            return Ok(UndoneActions::default());
        }
        self.write(|tx| {
            let waiting: Vec<i64> =
                tx.prepare_cached(WAITING)?.query_map([account.0], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
            let mut settled = UndoneActions::default();
            for id in waiting {
                match settle(tx, ActionId(id))? {
                    Settled::Ready => settled.ready += 1,
                    Settled::GivenUp => settled.given_up += 1,
                    Settled::Waits | Settled::Pointless => {}
                }
            }
            Ok(settled)
        })
    }

    /// Queued actions of an account that are due, oldest first.
    ///
    /// Inputs: the account and the current time in Unix seconds. Actions
    /// still inside their undo window are left out, and so are those waiting
    /// after a passing refusal ([`Store::postpone_action`]) with every later
    /// action on the same message, since changes to a message keep their
    /// order, and an opposite whose copy is not known yet
    /// ([`Store::settle_undone_actions`]).
    pub fn due_actions(&self, account: AccountId, now: i64) -> Result<Vec<Action>> {
        self.read(|conn| {
            let sql =
                format!("SELECT {ACTION_COLUMNS} FROM action a WHERE account_id = ?1 AND state = 'pending' AND not_before <= ?2 AND uid > 0
                 AND NOT EXISTS (SELECT 1 FROM action w WHERE w.message_id = a.message_id AND w.state = 'pending'
                                 AND w.id < a.id AND w.refused_since IS NOT NULL AND w.not_before > ?2)
                 ORDER BY id");
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows =
                stmt.query_map(params![account.0, now], action_from_row)?.collect::<rusqlite::Result<Vec<_>>>()?;
            rows.into_iter().collect()
        })
    }

    /// UIDs in a mailbox that have a queued action.
    ///
    /// Input: the mailbox. Sync must not touch these copies: the server does
    /// not know about the local change yet, so its view would undo it. On
    /// Gmail that holds for every copy of a message whose flags change.
    pub fn pending_uids(&self, mailbox: MailboxId) -> Result<HashSet<u32>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT uid FROM action WHERE mailbox_id = ?1 AND state = 'pending'
                 UNION
                 SELECT mm.uid FROM action a
                 JOIN message m ON m.id = a.message_id JOIN mailbox_message mm ON mm.message_id = m.id
                 WHERE a.state = 'pending' AND a.kind = 'set_flags' AND m.gm_msgid IS NOT NULL
                   AND mm.mailbox_id = ?1 AND mm.uid > 0",
            )?;
            let rows = stmt.query_map([mailbox.0], |row| row.get(0))?.collect::<rusqlite::Result<HashSet<u32>>>()?;
            Ok(rows)
        })
    }

    /// Record that the server accepted an action.
    ///
    /// Inputs: the action id and, for a move or an added label, the UID the
    /// server gave the copy in the destination, if it said. With a UID the placeholder
    /// becomes a real copy; without one the placeholder is dropped and the
    /// next sync of the destination finds the copy. Returns
    /// [`StoreError::NotFound`] for an unknown action.
    pub fn complete_action(&self, id: ActionId, new_uid: Option<u32>) -> Result<()> {
        self.write(|tx| {
            let queued = load_action(tx, id)?.ok_or(StoreError::NotFound("action"))?;
            let named = match (queued.action.kind.copies_to(), new_uid) {
                (Some(dest), Some(uid)) => Some((uid, numbering(tx, dest)?)),
                (Some(_), None) | (None, _) => None,
            };
            complete(tx, &queued.action, queued.prev_flags, named, new_uid)
        })
    }

    /// Record that the server accepted a move or an added label and named
    /// the destination copy (`COPYUID`).
    ///
    /// Inputs: the action id, the destination UIDVALIDITY `COPYUID` named
    /// and the UID it gave. In the same transaction the UID is kept only
    /// under the UIDVALIDITY stored for the destination: recorded now when
    /// none was and the destination holds no copy with a server UID yet
    /// (see [`Store::begin_mailbox_generation`]). Otherwise (the server
    /// renumbered the destination since it was downloaded, or its numbering
    /// is unknown) the placeholder is dropped and the next sync of the
    /// destination finds the copy. An undo knows it by both numbers either way. For any other kind of action the UID is
    /// ignored. Returns the UID recorded, if any, or [`StoreError::NotFound`]
    /// for an action that is not queued.
    pub fn complete_copied_action(&self, id: ActionId, uidvalidity: u32, uid: u32) -> Result<Option<u32>> {
        self.write(|tx| {
            let Queued { action, prev_flags, .. } = load_action(tx, id)?.ok_or(StoreError::NotFound("action"))?;
            let (named, new_uid) = match action.kind.copies_to() {
                Some(dest) => (
                    Some((uid, Some(uidvalidity))),
                    begin_generation(tx, dest, uidvalidity, false)?.then_some(uid),
                ),
                None => (None, None),
            };
            complete(tx, &action, prev_flags, named, new_uid)?;
            Ok(new_uid)
        })
    }

    /// What sending a queued action needs, read in one snapshot.
    ///
    /// Input: the action as it was read from the queue. Returns
    /// [`ToSend::NotQueued`] when it is no longer queued (undone, dropped
    /// with its mailbox's copies after a renumbering, or gone with its
    /// account), [`ToSend::NoOtherCopy`] for a removed label whose message
    /// has no server copy in another mailbox, and otherwise where to send it
    /// ([`ActionTarget`]).
    pub fn action_to_send(&self, action: &Action) -> Result<ToSend> {
        self.read(|conn| {
            let tx = conn.unchecked_transaction()?;
            let queued: Option<(Option<u32>, String, Option<String>)> = tx
                .query_row(
                    "SELECT coalesce(a.uidvalidity, m.uidvalidity), m.name, d.name
                     FROM action a JOIN mailbox m ON m.id = a.mailbox_id
                     LEFT JOIN mailbox d ON d.id = a.dest_mailbox_id
                     WHERE a.id = ?1 AND a.state = 'pending'",
                    [action.id.0],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
                )
                .optional()?;
            let Some((uidvalidity, own_name, dest_name)) = queued else {
                return Ok(ToSend::NotQueued);
            };
            let target = match action.kind {
                ActionKind::SetFlags { .. } | ActionKind::Delete => ActionTarget {
                    mailbox: action.mailbox,
                    mailbox_name: own_name,
                    uid: action.uid,
                    uidvalidity,
                    other_name: None,
                    label_copy: None,
                },
                ActionKind::Move { .. } | ActionKind::AddLabel { .. } => ActionTarget {
                    mailbox: action.mailbox,
                    mailbox_name: own_name,
                    uid: action.uid,
                    uidvalidity,
                    other_name: Some(dest_name.ok_or(StoreError::NotFound("destination mailbox"))?),
                    label_copy: None,
                },
                ActionKind::RemoveLabel => match way_to_label(&tx, action)? {
                    Some(other) => ActionTarget {
                        mailbox: other.mailbox,
                        mailbox_name: other.name,
                        uid: other.uid,
                        uidvalidity: other.uidvalidity,
                        label_copy: label_copy(&tx, action, &own_name)?,
                        other_name: Some(own_name),
                    },
                    None => return Ok(ToSend::NoOtherCopy),
                },
            };
            Ok(ToSend::Ready(target))
        })
    }

    /// Undo an action the server has already applied, by queueing its opposite.
    ///
    /// Inputs: the action id and the current time in Unix seconds. A flag
    /// change is reversed on the copy it was made on, as far as it changed
    /// anything; a move is reversed
    /// with a move back of the copy it made, which the server has to have
    /// named (see `made_copies.rs`); an added label is removed
    /// again and a removed label is added again through the copy it was
    /// removed through. No other copy stands in for one that is gone. The opposite action is applied locally at once and sent on
    /// the next sync. Returns the id of the new
    /// action, or `None` when the action is not a completed one, changed
    /// nothing that can be reversed, its copy is gone, or the server did not
    /// name the copy it made.
    pub fn reverse_action(&self, id: ActionId, now: i64) -> Result<Option<ActionId>> {
        self.write(|tx| reverse_done(tx, id, now))
    }

    /// Record that the server refused an action for good.
    ///
    /// Input: the action id. The local change is rolled back and the action
    /// leaves the queue. Returns
    /// [`StoreError::NotFound`] for an unknown action.
    pub fn reject_action(&self, id: ActionId) -> Result<()> {
        self.reject_sent_action(id, Refused::First).map(drop)
    }

    /// Record that the server refused an action for good, when it may have
    /// carried out a part of it.
    ///
    /// Inputs: the action id, and what was refused. As
    /// [`Store::reject_action`]. Flags to add and flags to remove go in two
    /// commands: when only the second was refused, the flags the first added
    /// are taken off again on the server too. When an earlier attempt had no
    /// answer, it may have done both, and both are taken back as far as the
    /// server's flags show them ([`Action::takes_back`]). An opposite that
    /// waits for the copy of a move or an added label goes with it, unless an
    /// earlier attempt made one the server named (see `settle`). An undo that is
    /// lost with this is noted for [`Store::take_lost_undos`]. Returns the change
    /// queued for that, to be sent next, if any.
    pub fn reject_sent_action(&self, id: ActionId, refused: Refused) -> Result<Option<Action>> {
        self.write(|tx| {
            let queued = load_action(tx, id)?.ok_or(StoreError::NotFound("action"))?;
            let claims: i64 = tx.query_row("SELECT claimed FROM action WHERE id = ?1", [id.0], |row| row.get(0))?;
            // The claims whose outcome this refusal does not tell.
            let unknown = match refused {
                Refused::First | Refused::Later => claims > 1,
                Refused::Before => claims > 0,
            };
            if let Some(opposite) = waiting_opposite(tx, &queued.action)? {
                if copied_moves::named_copy(tx, id)?.is_none() {
                    if let (true, Some(waiting)) = (unknown, load_action(tx, opposite)?) {
                        lost_undos::note(tx, &waiting.action, Outcome::Unsure { since: None })?;
                    }
                    drop_queued(tx, opposite)?;
                }
            } else if lost_undos::is_undo(tx, id)? {
                let in_part = refused == Refused::Later;
                let outcome = if unknown || in_part { Outcome::Unsure { since: None } } else { Outcome::Known };
                lost_undos::note(tx, &queued.action, outcome)?;
            }
            revert(tx, &queued.action, queued.prev_flags)?;
            // It made no copy, or it is noted which.
            if (!unknown && refused != Refused::Later) || copied_moves::has_notes(tx, id)? {
                lost_undos::note_answer(tx, &queued.action)?;
            }
            match (unknown, refused) {
                (true, Refused::First | Refused::Later | Refused::Before) => {
                    change_back(tx, &queued.action, queued.prev_flags, true)
                }
                (false, Refused::Later) => change_back(tx, &queued.action, queued.prev_flags, false),
                (false, Refused::First | Refused::Before) => Ok(None),
            }
        })
    }

    /// Record that the server refused an action for a reason that may pass.
    ///
    /// Inputs: the action id, the server's reason, whether it refused the
    /// first of the action's own commands (not only to open the mailbox, nor
    /// after it carried out another of them) and the
    /// current time in Unix seconds. The action stays queued and is due again
    /// after a pause as long as it has been refused so far, from a minute to
    /// an hour. A refused command ends the claim, unless an earlier attempt
    /// had no answer; a move or an added label undone meanwhile is then
    /// dropped with its opposite, as nothing was changed. Returns false,
    /// changing nothing, once it has been refused for a day: the caller then
    /// rejects it ([`Store::reject_action`]).
    pub fn postpone_action(&self, id: ActionId, reason: &str, tried: bool, now: i64) -> Result<bool> {
        self.write(|tx| {
            let since: Option<i64> = tx
                .query_row("SELECT refused_since FROM action WHERE id = ?1 AND state = 'pending'", [id.0], |row| row.get(0))
                .optional()?
                .ok_or(StoreError::NotFound("action"))?;
            let refused_for = now - since.unwrap_or(now);
            if refused_for >= REFUSED_PATIENCE_SECS {
                return Ok(false);
            }
            let pause = refused_for.clamp(*REFUSED_PAUSE_SECS.start(), *REFUSED_PAUSE_SECS.end());
            tx.execute(
                &format!(
                    "UPDATE action SET attempts = attempts + 1, last_error = ?2, refused_since = ?3, not_before = ?4,
                                       claimed = {UNCLAIM} WHERE id = ?1"
                ),
                params![id.0, reason, since.unwrap_or(now), now + pause, tried],
            )?;
            let queued = load_action(tx, id)?.ok_or(StoreError::NotFound("action"))?;
            if !queued.claimed {
                if let Some(opposite) = waiting_opposite(tx, &queued.action)? {
                    drop_queued(tx, opposite)?;
                    revert(tx, &queued.action, queued.prev_flags)?;
                }
                // It made no copy.
                lost_undos::note_answer(tx, &queued.action)?;
            }
            Ok(true)
        })
    }

    /// Record a failed attempt that should be retried later.
    ///
    /// Inputs: the action id and the error text. The action stays queued.
    pub fn retry_action_later(&self, id: ActionId, error: &str) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE action SET attempts = attempts + 1, last_error = ?2 WHERE id = ?1",
                params![id.0, error],
            )?;
            Ok(())
        })
    }
}

/// The body of [`Store::claim_action`], in a transaction.
///
/// Inputs: the transaction and the action id. Returns as there.
fn claim(tx: &Transaction<'_>, id: ActionId) -> Result<bool> {
    let sql = format!("UPDATE action SET claimed = {CLAIM} WHERE id = ?1 AND state = 'pending'");
    Ok(tx.execute(&sql, [id.0])? > 0)
}

/// The copy through which a label is taken off.
///
/// Inputs: the transaction and the removal. It is the one recorded for it (for
/// the undo of an added label, the copy that got the label), or any other
/// outside the label's mailbox once that is gone: on Gmail they are one
/// message. Returns `None` when there is none.
fn way_to_label(tx: &Transaction<'_>, action: &Action) -> Result<Option<OtherCopy>> {
    let Some((mailbox, copy)) = made_copies::way_of(tx, action.id, action.doc_id as i64)? else {
        return copy_elsewhere_in(tx, action.doc_id, action.mailbox);
    };
    Ok(tx
        .query_row("SELECT name, uidvalidity FROM mailbox WHERE id = ?1", [mailbox.0], |row| {
            Ok(OtherCopy { mailbox, name: row.get(0)?, uid: copy.uid as u32, uidvalidity: row.get(1)? })
        })
        .optional()?)
}

/// The copy an undo takes a label off for, `None` for a removal that is no undo.
///
/// Inputs: the transaction, the removal and the name of the label's mailbox.
fn label_copy(tx: &Transaction<'_>, removal: &Action, name: &str) -> Result<Option<LabelCopy>> {
    let row = tx
        .query_row(
            "SELECT coalesce(a.uidvalidity, b.uidvalidity), m.gm_msgid
             FROM action a JOIN mailbox b ON b.id = a.mailbox_id JOIN message m ON m.id = a.message_id
             WHERE a.id = ?1 AND a.reverses IS NOT NULL",
            [removal.id.0],
            |row| Ok((row.get::<_, Option<u32>>(0)?, row.get::<_, Option<i64>>(1)?)),
        )
        .optional()?;
    Ok(row.map(|(uidvalidity, gmail_id)| LabelCopy {
        // No mailbox has 0: a copy whose numbering is not known is not found.
        place: ServerPlace {
            mailbox: removal.mailbox,
            name: name.to_string(),
            uidvalidity: uidvalidity.unwrap_or(0),
            uid: removal.uid,
        },
        gmail_id: gmail_id.map(|id| id as u64),
    }))
}

/// Mark a loaded action as applied by the server, in a transaction.
///
/// Inputs: the transaction, the action, its copy's flags before it, the
/// destination copy the server named (its UID and UIDVALIDITY) and the UID to
/// record for it now (see [`Store::complete_action`]). Returns an
/// error if a statement fails.
fn complete(
    tx: &Transaction<'_>,
    action: &Action,
    prev_flags: u32,
    named: Option<(u32, Option<u32>)>,
    new_uid: Option<u32>,
) -> Result<()> {
    if let Some(dest) = action.kind.copies_to() {
        delete_copy(tx, dest, -action.id.0)?;
        if let Some(uid) = new_uid {
            insert_copy(tx, dest, i64::from(uid), action.doc_id, prev_flags)?;
        }
        copied_moves::came_back(tx, action, dest)?;
    }
    let undone = waiting_opposite(tx, action)?;
    let answered_at = note_last_word(tx, action, named)?;
    // The copy it made is where it belongs.
    copied_moves::forget_named(tx, action.id)?;
    // Keep the row as "done" so the action can still be reversed, and
    // drop completed actions older than a day.
    tx.execute(
        "UPDATE action SET state = 'done', claimed = 0, done_at = unixepoch(), answered_at = ?2,
                           new_uid = ?3, new_uidvalidity = ?4
         WHERE id = ?1",
        params![
            action.id.0,
            answered_at,
            named.map(|(uid, _)| uid),
            named.and_then(|(_, uidvalidity)| uidvalidity)
        ],
    )?;
    lost_undos::note_answer(tx, action)?;
    lost_undos::note_done(tx, action)?;
    if let (Some(opposite), Some(_)) = (undone, named) {
        settle(tx, opposite)?;
    }
    forget_old_done(tx)
}

/// Record the server's last word on an action, in a transaction.
///
/// Inputs: the transaction, the action and the copy the server named, if it
/// did. What a sync did not find in a
/// mailbox it opened before this moment says nothing about the action
/// ([`crate::reading_order`]): the opposite that waits for its copy keeps it.
/// So do all notes about copies of the message, whichever move made them:
/// they count its copies, so they wait until each change to those was seen.
/// Returns its place in the order.
fn note_last_word(tx: &Transaction<'_>, action: &Action, named: Option<(u32, Option<u32>)>) -> Result<i64> {
    let answered_at = next_tick(tx)?;
    if let Some(opposite) = waiting_opposite(tx, action)? {
        made_copies::tell(tx, action.id, opposite, answered_at, named)?;
    }
    match action.kind {
        ActionKind::Move { .. } | ActionKind::AddLabel { .. } | ActionKind::RemoveLabel | ActionKind::Delete => {
            tx.execute(
                "UPDATE copied_move SET answered_at = ?2 WHERE message_id = ?1",
                params![action.doc_id as i64, answered_at],
            )?;
        }
        // Moves no copy.
        ActionKind::SetFlags { .. } => {}
    }
    Ok(answered_at)
}

/// Drop completed actions older than a day.
///
/// Input: the transaction. Those of a message without a copy stay until the
/// purge takes the message or a copy is found: a deletion is what hides the
/// message until then, and a move says where it may be. Returns an error if the
/// statement fails.
pub(crate) fn forget_old_done(tx: &Transaction<'_>) -> Result<()> {
    tx.execute(
        "DELETE FROM action WHERE state = 'done' AND done_at < unixepoch() - ?1
           AND EXISTS (SELECT 1 FROM mailbox_message mm WHERE mm.message_id = action.message_id)",
        [DONE_RETENTION_SECS],
    )?;
    Ok(())
}

/// Whether a message has the label already that an action is to add.
///
/// Inputs: the transaction, the action, the label's mailbox and the message.
/// A placeholder does not count, and nothing does for the opposite of a
/// removal: the copy may be listed only because that one was refused.
fn has_label(tx: &Transaction<'_>, id: ActionId, label: MailboxId, doc_id: DocId) -> Result<bool> {
    Ok(tx
        .prepare_cached(
            "SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND message_id = ?2 AND uid > 0
               AND (SELECT reverses FROM action WHERE id = ?3) IS NULL",
        )?
        .exists(params![label.0, doc_id as i64, id.0])?)
}

/// Whether a label's mailbox is known to have another copy of a message than
/// the one an added label made.
///
/// Inputs: the transaction, the copy that label made and the message. True
/// also when the mailbox was numbered anew since. A placeholder does not
/// count.
fn label_replaced(tx: &Transaction<'_>, copy: &LabelCopy, doc_id: DocId) -> Result<bool> {
    let ServerPlace { mailbox, name: _, uidvalidity, uid } = &copy.place;
    Ok(tx
        .prepare_cached(
            "SELECT 1 FROM mailbox WHERE id = ?1 AND uidvalidity <> ?2
             UNION ALL
             SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND message_id = ?3 AND uid > 0 AND uid <> ?4",
        )?
        .exists(params![mailbox.0, uidvalidity, doc_id as i64, uid])?)
}

/// Find the copy of a message in a mailbox.
///
/// Inputs: the transaction, the mailbox and the message. Returns the copy,
/// [`StoreError::NotFound`] if there is none, or [`StoreError::MovePending`]
/// if it is a placeholder.
pub(crate) fn find_copy(tx: &Transaction<'_>, mailbox: MailboxId, doc_id: DocId) -> Result<CopyRow> {
    let copy = tx
        .query_row(
            "SELECT b.account_id, mm.uid, mm.flags FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
             WHERE mm.mailbox_id = ?1 AND mm.message_id = ?2 ORDER BY mm.uid DESC LIMIT 1",
            params![mailbox.0, doc_id as i64],
            CopyRow::from_row,
        )
        .optional()?
        .ok_or(StoreError::NotFound("message in that mailbox"))?;
    if copy.uid <= 0 {
        return Err(StoreError::MovePending);
    }
    Ok(copy)
}

/// Change the flags of a server copy and queue the change, in a transaction.
///
/// Inputs: the transaction, the copy, its mailbox and message, the flags to
/// add and to remove and the time before which the change is not sent, Unix
/// seconds. On Gmail the message's other copies change with it. Returns the
/// action id, or `None`, with nothing changed, when the copy's flags have
/// the wanted values already.
pub(crate) fn queue_set_flags(
    tx: &Transaction<'_>,
    copy: &CopyRow,
    mailbox: MailboxId,
    doc_id: DocId,
    add: Flags,
    remove: Flags,
    not_before: i64,
) -> Result<Option<ActionId>> {
    let new_flags = Flags(copy.flags).with(add).without(remove);
    if new_flags.0 == copy.flags {
        return Ok(None);
    }
    tx.execute(
        "UPDATE mailbox_message SET flags = ?3 WHERE mailbox_id = ?1 AND uid = ?2",
        params![mailbox.0, copy.uid, new_flags.0],
    )?;
    change_gmail_copies(tx, doc_id, add, remove)?;
    tx.execute(
        "INSERT INTO action (account_id, kind, mailbox_id, uid, message_id, prev_flags,
                             add_flags, remove_flags, not_before, uidvalidity)
         VALUES (?1, 'set_flags', ?2, ?3, ?4, ?5, ?6, ?7, ?8, (SELECT uidvalidity FROM mailbox WHERE id = ?2))",
        params![copy.account, mailbox.0, copy.uid, doc_id as i64, copy.flags, add.0, remove.0, not_before],
    )?;
    Ok(Some(ActionId(tx.last_insert_rowid())))
}

/// Move a message's copy to another mailbox and queue the move, in a transaction.
///
/// Inputs: the transaction, the source mailbox, the message, the destination
/// mailbox and the time before which the move is not sent, Unix seconds.
/// Returns the action id, or the errors of [`Store::enqueue_move`].
pub(crate) fn queue_move(
    tx: &Transaction<'_>,
    mailbox: MailboxId,
    doc_id: DocId,
    dest: MailboxId,
    not_before: i64,
) -> Result<ActionId> {
    let copy = find_copy(tx, mailbox, doc_id)?;
    let uidvalidity = numbering(tx, mailbox)?;
    queue_move_of(tx, &copy, uidvalidity, mailbox, doc_id, dest, not_before)
}

/// [`queue_move`] for one copy of the message.
///
/// Inputs: the transaction, the copy with the UIDVALIDITY its UID belongs to,
/// and the rest as there. Under another UIDVALIDITY than the stored one the
/// copy has no row here yet.
fn queue_move_of(
    tx: &Transaction<'_>,
    copy: &CopyRow,
    uidvalidity: Option<u32>,
    mailbox: MailboxId,
    doc_id: DocId,
    dest: MailboxId,
    not_before: i64,
) -> Result<ActionId> {
    let dest_account: Option<i64> =
        tx.query_row("SELECT account_id FROM mailbox WHERE id = ?1", [dest.0], |row| row.get(0)).optional()?;
    if dest_account != Some(copy.account) || dest == mailbox {
        return Err(StoreError::NotFound("destination mailbox"));
    }
    tx.execute(
        "INSERT INTO action (account_id, kind, mailbox_id, uid, message_id, prev_flags, dest_mailbox_id, not_before,
                             uidvalidity)
         VALUES (?1, 'move', ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
        params![copy.account, mailbox.0, copy.uid, doc_id as i64, copy.flags, dest.0, not_before, uidvalidity],
    )?;
    let action = tx.last_insert_rowid();
    if is_numbered(tx, mailbox, uidvalidity)? {
        delete_copy(tx, mailbox, copy.uid)?;
    }
    insert_copy(tx, dest, -action, doc_id, copy.flags)?;
    // A moved conversation is no longer snoozed (undoing the move
    // does not snooze it again).
    crate::snooze::end_snooze_of_message(tx, doc_id as i64)?;
    Ok(ActionId(action))
}

/// Give a message another label and queue the change, in a transaction.
///
/// Inputs: the transaction, the mailbox of the copy acted on, the message,
/// the label's mailbox and the time before which the change is not sent,
/// Unix seconds. Returns the action id, `None` when the message has the
/// label already, or the errors of [`Store::enqueue_add_label`].
pub(crate) fn queue_add_label(
    tx: &Transaction<'_>,
    mailbox: MailboxId,
    doc_id: DocId,
    label: MailboxId,
    not_before: i64,
) -> Result<Option<ActionId>> {
    let copy = find_copy(tx, mailbox, doc_id)?;
    queue_add_label_to(tx, &copy, mailbox, doc_id, label, not_before)
}

/// [`queue_add_label`] for one copy of the message.
///
/// Inputs: the transaction, the copy, and the rest as there.
fn queue_add_label_to(
    tx: &Transaction<'_>,
    copy: &CopyRow,
    mailbox: MailboxId,
    doc_id: DocId,
    label: MailboxId,
    not_before: i64,
) -> Result<Option<ActionId>> {
    let label_account: Option<i64> =
        tx.query_row("SELECT account_id FROM mailbox WHERE id = ?1", [label.0], |row| row.get(0)).optional()?;
    if label_account != Some(copy.account) || label == mailbox {
        return Err(StoreError::NotFound("label mailbox"));
    }
    let labelled: bool = tx.query_row(
        "SELECT EXISTS (SELECT 1 FROM mailbox_message WHERE mailbox_id = ?1 AND message_id = ?2)",
        params![label.0, doc_id as i64],
        |row| row.get(0),
    )?;
    if labelled {
        return Ok(None);
    }
    tx.execute(
        "INSERT INTO action (account_id, kind, mailbox_id, uid, message_id, prev_flags, dest_mailbox_id, not_before,
                             uidvalidity)
         VALUES (?1, 'add_label', ?2, ?3, ?4, ?5, ?6, ?7, (SELECT uidvalidity FROM mailbox WHERE id = ?2))",
        params![copy.account, mailbox.0, copy.uid, doc_id as i64, copy.flags, label.0, not_before],
    )?;
    let action = tx.last_insert_rowid();
    insert_copy(tx, label, -action, doc_id, copy.flags)?;
    Ok(Some(ActionId(action)))
}

/// Undo an action that is still queued, in a transaction.
///
/// Inputs: the transaction and the action id. Returns as
/// [`Store::undo_action`]; false with nothing changed.
fn undo_queued(tx: &Transaction<'_>, id: ActionId) -> Result<bool> {
    let Some(queued) = load_action(tx, id)? else { return Ok(false) };
    // An opposite still without its copy's UID is not undone itself, nor is
    // a change that takes back this one after a refusal.
    if queued.action.batch.is_some() || queued.action.uid == 0 || queued.action.takes_back {
        return Ok(false);
    }
    if queued.claimed {
        let undone = queue_opposite(tx, &queued.action, queued.prev_flags)?;
        if undone {
            drop_paused_flags(tx, &queued.action)?;
        }
        return Ok(undone);
    }
    revert(tx, &queued.action, queued.prev_flags)?;
    Ok(true)
}

/// Queue changing back on the server what a refused flag change did there.
///
/// Inputs: the transaction, the action, whose change is undone here and which
/// is out of the queue already, its copy's flags before it, and whether its
/// second half may have been carried out as well as its first. If not, the
/// flags it added are taken off. If so, those it removed are also put back.
/// Either way the server's flags are compared first ([`Action::takes_back`]).
/// A change with one half was refused whole, and one that takes back another
/// is not taken back itself; every other kind of action has its own way back.
/// Flags that a later queued change sets anyhow are left to that one. The new
/// action takes the id and so the turn of the refused one: a move queued
/// since takes the message away only after it. Returns it, or `None` when
/// there is nothing to change.
fn change_back(tx: &Transaction<'_>, action: &Action, prev_flags: u32, both: bool) -> Result<Option<Action>> {
    let (added, removed) = match action.kind {
        ActionKind::SetFlags { .. } if action.takes_back => return Ok(None),
        ActionKind::SetFlags { add, remove } if add != Flags::default() && remove != Flags::default() => {
            let removed = if both { Flags(remove.0 & prev_flags) } else { Flags::default() };
            (add.without(Flags(prev_flags)), removed)
        }
        ActionKind::SetFlags { .. }
        | ActionKind::Move { .. }
        | ActionKind::AddLabel { .. }
        | ActionKind::RemoveLabel
        | ActionKind::Delete => return Ok(None),
    };
    let later = later_actions(tx, action)?;
    let set_later = later.iter().fold(Flags::default(), |all, (_, sets)| all.with(*sets));
    let (added, removed) = (added.without(set_later), removed.without(set_later));
    // A queued move, removed label or deletion has taken the row, not the message.
    let is_there = copy_at(tx, action.mailbox, action.uid)?.is_some()
        || later.iter().any(|(later, _)| match later.kind {
            ActionKind::Move { .. } | ActionKind::RemoveLabel | ActionKind::Delete => true,
            ActionKind::SetFlags { .. } | ActionKind::AddLabel { .. } => false,
        });
    if (added == Flags::default() && removed == Flags::default()) || !is_there {
        return Ok(None);
    }
    tx.execute(
        "INSERT INTO action (id, account_id, kind, mailbox_id, uid, message_id, prev_flags, add_flags, remove_flags,
                             not_before, uidvalidity, takes_back)
         VALUES (?1, ?2, 'set_flags', ?3, ?4, ?5, ?6, ?7, ?8, 0, ?9, 1)",
        params![
            action.id.0,
            action.account.0,
            action.mailbox.0,
            action.uid,
            action.doc_id as i64,
            // What the copy goes back to if this is refused as well.
            Flags(prev_flags).with(added).without(removed).0,
            removed.0,
            added.0,
            action.uidvalidity,
        ],
    )?;
    Ok(load_action(tx, action.id)?.map(|queued| queued.action))
}

/// The queued actions on the same copy that come after an action, in order,
/// each with the flags it sets or takes off.
///
/// Inputs: the transaction and the action.
fn later_actions(tx: &Transaction<'_>, action: &Action) -> Result<Vec<(Action, Flags)>> {
    let sql = format!(
        "SELECT {ACTION_COLUMNS} FROM action
         WHERE mailbox_id = ?1 AND uid = ?2 AND state = 'pending' AND id > ?3 ORDER BY id"
    );
    let rows = tx
        .prepare_cached(&sql)?
        .query_map(params![action.mailbox.0, action.uid, action.id.0], action_from_row)?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    rows.into_iter()
        .map(|later| {
            let later = later?;
            let sets = match later.kind {
                ActionKind::SetFlags { add, remove } => add.with(remove),
                ActionKind::Move { .. }
                | ActionKind::AddLabel { .. }
                | ActionKind::RemoveLabel
                | ActionKind::Delete => Flags::default(),
            };
            Ok((later, sets))
        })
        .collect()
}

/// Take back here what a flag change did, wherever the message shows by now.
///
/// Inputs: the transaction, the action, the flags it added and removed, and
/// its copy's flags before it. Flags that a later queued change sets stay as
/// that leaves them. A move or an added label queued since shows the message
/// with the flags it had then, and gives them to the copy it makes, so both
/// are put right, as are those of an opposite that waits for that copy.
fn take_back_flags(tx: &Transaction<'_>, action: &Action, add: Flags, remove: Flags, prev_flags: u32) -> Result<()> {
    let before = Flags(prev_flags);
    let (mut restored, mut taken) = (Flags(remove.0 & before.0), add.without(before));
    let mut remember = tx.prepare_cached("UPDATE action SET prev_flags = (prev_flags | ?2) & ~?3 WHERE id = ?1")?;
    let mut show = tx.prepare_cached(
        "UPDATE mailbox_message SET flags = (flags | ?3) & ~?4 WHERE mailbox_id = ?1 AND uid = ?2",
    )?;
    for (later, sets) in later_actions(tx, action)? {
        remember.execute(params![later.id.0, restored.0, taken.0])?;
        (restored, taken) = (restored.without(sets), taken.without(sets));
        if let Some(dest) = later.kind.copies_to() {
            show.execute(params![dest.0, -later.id.0, restored.0, taken.0])?;
        }
        if let Some(opposite) = waiting_opposite(tx, &later)? {
            remember.execute(params![opposite.0, restored.0, taken.0])?;
            show.execute(params![later.mailbox.0, -opposite.0, restored.0, taken.0])?;
        }
    }
    change_gmail_copies(tx, action.doc_id, restored, taken)?;
    show.execute(params![action.mailbox.0, action.uid, restored.0, taken.0])?;
    Ok(())
}

/// Drop a flag change that waits after a passing refusal, once its opposite
/// is queued.
///
/// Inputs: the transaction and the action. The opposite sets every flag the
/// change may have changed, so there is nothing left to repeat, and it need
/// not wait for that. A change that may be under way stays, as does every
/// other kind of action. Returns an error if the statement fails.
fn drop_paused_flags(tx: &Transaction<'_>, action: &Action) -> Result<()> {
    match action.kind {
        ActionKind::SetFlags { .. } => {
            tx.execute(
                "DELETE FROM action WHERE id = ?1 AND refused_since IS NOT NULL AND not_before > unixepoch()",
                [action.id.0],
            )?;
        }
        ActionKind::Move { .. } | ActionKind::AddLabel { .. } | ActionKind::RemoveLabel | ActionKind::Delete => {}
    }
    Ok(())
}

/// Queue the opposite of an action the server has applied, in a transaction.
///
/// Inputs: the transaction, the action id and the current time in Unix
/// seconds. Returns as [`Store::reverse_action`]; `None` with nothing changed.
fn reverse_done(tx: &Transaction<'_>, id: ActionId, now: i64) -> Result<Option<ActionId>> {
    let sql =
        format!("SELECT {ACTION_COLUMNS}, prev_flags FROM action WHERE id = ?1 AND state = 'done' AND batch_id IS NULL");
    let row = tx.query_row(&sql, [id.0], |row| Ok((action_from_row(row)?, row.get(13)?))).optional()?;
    let Some((action, prev_flags)) = row else { return Ok(None) };
    let action = action?;
    if action.takes_back {
        // The server refused the change that had this id.
        return Ok(None);
    }
    let doc_id = action.doc_id;
    let queued = match action.kind {
        ActionKind::SetFlags { add, remove } => queue_flags_back(tx, &action, add, remove, prev_flags, now),
        ActionKind::Move { dest } => match made_by(tx, &action, dest)? {
            Some((copy, uidvalidity)) => {
                queue_move_of(tx, &copy, uidvalidity, dest, doc_id, action.mailbox, now).map(Some)
            }
            None => Ok(None),
        },
        ActionKind::AddLabel { label } => match made_by(tx, &action, label)? {
            Some((copy, uidvalidity)) => {
                let removal = queue_remove_label_of(tx, &copy, uidvalidity, label, doc_id, now)?;
                made_copies::note_way(tx, removal, action.mailbox, action.uid, action.uidvalidity)?;
                Ok(Some(removal))
            }
            None => Ok(None),
        },
        ActionKind::RemoveLabel => queue_label_back(tx, &action, now),
        // The server does not have the message any more.
        ActionKind::Delete => Ok(None),
    };
    let opposite = match queued {
        Ok(opposite) => opposite,
        // The copy is not where the action left it, or not known yet. These
        // are found out before anything is changed.
        Err(StoreError::NotFound(_) | StoreError::MovePending) => None,
        Err(error) => return Err(error),
    };
    if let Some(opposite) = opposite {
        link(tx, opposite, id)?;
        tx.execute("DELETE FROM action WHERE id = ?1 AND state = 'done'", [id.0])?;
    }
    Ok(opposite)
}

/// Queue changing back the flags of the copy an action changed.
///
/// Inputs: the transaction, the action, the flags it added and removed, the
/// flags its copy had before it and the time before which the change is not
/// sent, Unix seconds. Only what the action changed is changed back. Returns
/// the opposite, or `None` when that copy is gone or is as before already.
fn queue_flags_back(
    tx: &Transaction<'_>,
    action: &Action,
    add: Flags,
    remove: Flags,
    prev_flags: u32,
    not_before: i64,
) -> Result<Option<ActionId>> {
    let doc = action.doc_id as i64;
    let Some(copy) = made_copies::exact_copy(tx, action.mailbox, action.uid, action.uidvalidity, doc)? else {
        return Ok(None);
    };
    let before = Flags(prev_flags);
    let (add, remove) = (Flags(remove.0 & before.0), add.without(before));
    queue_set_flags(tx, &copy, action.mailbox, action.doc_id, add, remove, not_before)
}

/// Queue giving a label back through the copy it was taken off through.
///
/// Inputs: the transaction, the removal and the time before which the change
/// is not sent, Unix seconds. Returns the opposite, or `None` when that copy
/// is gone or the message has the label.
fn queue_label_back(tx: &Transaction<'_>, removal: &Action, not_before: i64) -> Result<Option<ActionId>> {
    let Some((mailbox, copy)) = made_copies::way_of(tx, removal.id, removal.doc_id as i64)? else { return Ok(None) };
    queue_add_label_to(tx, &copy, mailbox, removal.doc_id, removal.mailbox, not_before)
}

/// Record which action an opposite reverses.
///
/// Inputs: the transaction, the opposite and that action. Everything that
/// needs one of them for the other goes by this: several copies of a message
/// may each have an action, and an opposite, between the same mailboxes.
fn link(tx: &Transaction<'_>, opposite: ActionId, reversed: ActionId) -> Result<()> {
    tx.execute("UPDATE action SET reverses = ?2 WHERE id = ?1", params![opposite.0, reversed.0])?;
    Ok(())
}

/// The copy that a move or an added label the server applied made, if it is
/// known.
///
/// Inputs: the transaction, the action and the mailbox it copied to. Returns
/// the copy and the UIDVALIDITY its UID belongs to.
fn made_by(tx: &Transaction<'_>, action: &Action, dest: MailboxId) -> Result<Option<(CopyRow, Option<u32>)>> {
    let traces = made_copies::traces(tx, action.id)?;
    let flags = tx.query_row("SELECT prev_flags FROM action WHERE id = ?1", [action.id.0], |row| row.get(0))?;
    made_copies::find(tx, &traces, dest, action.doc_id as i64, flags)
}

/// Undo a claimed action: show the message as before it and queue the
/// opposite, to be sent after it.
///
/// Inputs: the transaction, the action and its copy's flags before it. Only
/// what the action changed is changed back. Returns false, with nothing
/// changed, when it was undone before or has no opposite any more (its copy
/// left the mailbox, or the one a label was taken off through is gone, or it
/// is a deletion).
fn queue_opposite(tx: &Transaction<'_>, action: &Action, prev_flags: u32) -> Result<bool> {
    let opposite = match action.kind {
        ActionKind::SetFlags { add, remove } => queue_flags_back(tx, action, add, remove, prev_flags, 0)?,
        ActionKind::RemoveLabel => queue_label_back(tx, action, 0)?,
        ActionKind::Move { dest } => {
            if !delete_copy(tx, dest, -action.id.0)? {
                return Ok(false);
            }
            let opposite = queue_waiting(tx, action, "move", dest, Some(action.mailbox), prev_flags)?;
            insert_copy(tx, action.mailbox, -opposite.0, action.doc_id, prev_flags)?;
            Some(opposite)
        }
        ActionKind::AddLabel { label } => {
            if !delete_copy(tx, label, -action.id.0)? {
                return Ok(false);
            }
            let removal = queue_waiting(tx, action, "remove_label", label, None, prev_flags)?;
            made_copies::note_way(tx, removal, action.mailbox, action.uid, action.uidvalidity)?;
            Some(removal)
        }
        ActionKind::Delete => None,
    };
    if let Some(opposite) = opposite {
        link(tx, opposite, action.id)?;
    }
    Ok(opposite.is_some())
}

/// Queue the opposite of an action before the copy it acts on is known.
///
/// Inputs: the transaction, the action to reverse, the opposite's kind as
/// stored, the mailbox the copy will be in, where it goes back to if it is
/// moved, and its flags. Returns the action id; its UID is 0 until [`settle`].
fn queue_waiting(
    tx: &Transaction<'_>,
    action: &Action,
    kind: &str,
    mailbox: MailboxId,
    back_to: Option<MailboxId>,
    flags: u32,
) -> Result<ActionId> {
    tx.execute(
        "INSERT INTO action (account_id, kind, mailbox_id, uid, message_id, prev_flags, dest_mailbox_id, not_before,
                             original_uid, original_uidvalidity)
         VALUES (?1, ?2, ?3, 0, ?4, ?5, ?6, unixepoch(), ?7, ?8)",
        params![
            action.account.0,
            kind,
            mailbox.0,
            action.doc_id as i64,
            flags,
            back_to.map(|mailbox| mailbox.0),
            action.uid,
            action.uidvalidity,
        ],
    )?;
    Ok(ActionId(tx.last_insert_rowid()))
}

/// The opposite that waits for the copy a move or an added label makes.
///
/// Inputs: the transaction and the action. Returns the opposite, or `None`
/// when the action was not undone after its claim or makes no copy.
fn waiting_opposite(tx: &Transaction<'_>, action: &Action) -> Result<Option<ActionId>> {
    let Some(made_in) = action.kind.copies_to() else { return Ok(None) };
    Ok(tx
        .query_row(
            "SELECT id FROM action
             WHERE reverses = ?1 AND mailbox_id = ?2 AND uid = 0 AND state = 'pending'",
            params![action.id.0, made_in.0],
            |row| row.get(0).map(ActionId),
        )
        .optional()?)
}

/// What became of an opposite that waited for its copy ([`settle`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Settled {
    /// It waits on.
    Waits,
    /// It can be sent now.
    Ready,
    /// It is dropped, and the message is where the user wants it.
    Pointless,
    /// It is dropped, and the action it was to reverse stands.
    GivenUp,
}

/// Give an opposite that waits for its copy the copy's UID, or give it up.
///
/// Inputs: the transaction and the opposite (UID 0, see [`queue_opposite`]). It
/// waits as long as the action it reverses is queued. Then it becomes an
/// ordinary action on the copy the server named ([`made_copies::find`]), which
/// leaves the list there. It is given up when the server named none or that
/// copy is gone ([`lost_undos::note`]), and dropped when the user did the same again with that
/// message since ([`was_repeated`]). A refused move may have made a named copy
/// in an earlier attempt: whether the message is still where it was, so that
/// there is nothing to reverse, only a sync can say that opened both mailboxes
/// after the refusal and read them to the end. Until then the opposite waits,
/// however long the device is offline. Returns what became of it.
fn settle(tx: &Transaction<'_>, id: ActionId) -> Result<Settled> {
    let Some(Queued { action, prev_flags, .. }) = load_action(tx, id)? else { return Ok(Settled::Waits) };
    let back_to = match action.kind {
        ActionKind::Move { dest } => Some(dest),
        ActionKind::RemoveLabel => None,
        // Their opposites are queued on a copy that is known.
        ActionKind::SetFlags { .. } | ActionKind::AddLabel { .. } | ActionKind::Delete => return Ok(Settled::Waits),
    };
    let doc = action.doc_id as i64;
    let is_queued = "SELECT 1 FROM action o JOIN action a ON a.id = o.reverses WHERE o.id = ?1 AND a.state = 'pending'";
    if tx.prepare_cached(is_queued)?.exists([id.0])? {
        return Ok(Settled::Waits);
    }
    if was_repeated(tx, id)? {
        revert(tx, &action, prev_flags)?;
        return Ok(Settled::Pointless);
    }
    let traces = made_copies::traces(tx, id)?;
    // How `revert` leaves the opposite of a move the server refused.
    let refused_home = match back_to {
        Some(home) if copy_at(tx, home, -id.0)?.is_none() => Some(home),
        Some(_) | None => None,
    };
    if let (Some(home), Some(_)) = (refused_home, traces.named) {
        if !read_since(tx, action.mailbox, traces.answered_at)? || !read_since(tx, home, traces.answered_at)? {
            return Ok(Settled::Waits);
        }
        if made_copies::is_home(tx, &traces, home, doc)? {
            revert(tx, &action, prev_flags)?;
            return Ok(Settled::Pointless);
        }
    }
    let Some((copy, uidvalidity)) = made_copies::find(tx, &traces, action.mailbox, doc, prev_flags)? else {
        let outcome = match traces.named {
            Some(_) => Outcome::Known,
            None => Outcome::Unsure { since: Some(traces.answered_at) },
        };
        lost_undos::note(tx, &action, outcome)?;
        revert(tx, &action, prev_flags)?;
        return Ok(Settled::GivenUp);
    };
    if is_numbered(tx, action.mailbox, uidvalidity)? {
        delete_copy(tx, action.mailbox, copy.uid)?;
    }
    if let Some(home) = back_to {
        insert_copy(tx, home, -id.0, action.doc_id, copy.flags)?;
    }
    tx.execute(
        "UPDATE action SET uid = ?2, prev_flags = ?3, not_before = 0, uidvalidity = ?4, new_uid = NULL, new_uidvalidity = NULL
         WHERE id = ?1",
        params![id.0, copy.uid, copy.flags, uidvalidity],
    )?;
    Ok(Settled::Ready)
}

/// Whether the user did again what an opposite that waits is to reverse.
///
/// Inputs: the transaction and the opposite. A later move of another copy to
/// the same mailbox is not that. On Gmail, as with labels, all copies are one
/// message.
fn was_repeated(tx: &Transaction<'_>, opposite: ActionId) -> Result<bool> {
    Ok(tx
        .prepare_cached(
            "SELECT 1 FROM action o JOIN action a ON a.message_id = o.message_id AND a.dest_mailbox_id = o.mailbox_id
             WHERE o.id = ?1 AND a.id > o.id AND a.kind IN ('move', 'add_label')
               AND (o.kind = 'remove_label' OR (a.mailbox_id = o.dest_mailbox_id AND a.uid = o.original_uid)
                    OR EXISTS (SELECT 1 FROM message m WHERE m.id = o.message_id AND m.gm_msgid IS NOT NULL))",
        )?
        .exists([opposite.0])?)
}

/// The copy with a UID in a mailbox, if it is there.
///
/// Inputs: the transaction, the mailbox and the UID (negative for a
/// placeholder).
pub(crate) fn copy_at(tx: &Transaction<'_>, mailbox: MailboxId, uid: impl Into<i64>) -> Result<Option<CopyRow>> {
    Ok(tx
        .query_row(
            "SELECT b.account_id, mm.uid, mm.flags FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
             WHERE mm.mailbox_id = ?1 AND mm.uid = ?2",
            params![mailbox.0, uid.into()],
            CopyRow::from_row,
        )
        .optional()?)
}

/// Delete the copy with a UID in a mailbox (negative for a placeholder).
///
/// Inputs: the transaction, the mailbox and the UID. Returns whether there
/// was one.
pub(crate) fn delete_copy(tx: &Transaction<'_>, mailbox: MailboxId, uid: i64) -> Result<bool> {
    let sql = "DELETE FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2";
    Ok(tx.execute(sql, params![mailbox.0, uid])? > 0)
}

/// Take a label off a message and queue the change, in a transaction.
///
/// Inputs: the transaction, the label's mailbox, the message and the time
/// before which the change is not sent, Unix seconds. Returns the action id,
/// or the errors of [`Store::enqueue_remove_label`].
pub(crate) fn queue_remove_label(
    tx: &Transaction<'_>,
    label: MailboxId,
    doc_id: DocId,
    not_before: i64,
) -> Result<ActionId> {
    let copy = find_copy(tx, label, doc_id)?;
    let uidvalidity = numbering(tx, label)?;
    queue_remove_label_of(tx, &copy, uidvalidity, label, doc_id, not_before)
}

/// [`queue_remove_label`] for one copy of the message.
///
/// Inputs: the transaction, the copy with the UIDVALIDITY its UID belongs to
/// (as in [`queue_move_of`]), and the rest as there. Returns the action id.
fn queue_remove_label_of(
    tx: &Transaction<'_>,
    copy: &CopyRow,
    uidvalidity: Option<u32>,
    label: MailboxId,
    doc_id: DocId,
    not_before: i64,
) -> Result<ActionId> {
    tx.execute(
        "INSERT INTO action (account_id, kind, mailbox_id, uid, message_id, prev_flags, not_before, uidvalidity)
         VALUES (?1, 'remove_label', ?2, ?3, ?4, ?5, ?6, ?7)",
        params![copy.account, label.0, copy.uid, doc_id as i64, copy.flags, not_before, uidvalidity],
    )?;
    let action = ActionId(tx.last_insert_rowid());
    if let Some(other) = copy_elsewhere_in(tx, doc_id, label)? {
        made_copies::note_way(tx, action, other.mailbox, other.uid, other.uidvalidity)?;
    }
    if is_numbered(tx, label, uidvalidity)? {
        delete_copy(tx, label, copy.uid)?;
    }
    Ok(action)
}

/// Whether the copies stored for a mailbox are numbered under a UIDVALIDITY.
///
/// Inputs: the transaction, the mailbox and the UIDVALIDITY of an action's
/// UID, `None` for one queued before that was recorded.
pub(crate) fn is_numbered(tx: &Transaction<'_>, mailbox: MailboxId, uidvalidity: Option<u32>) -> Result<bool> {
    let stored = numbering(tx, mailbox)?;
    Ok(uidvalidity.is_none() || stored.is_none() || stored == uidvalidity)
}

/// The UIDVALIDITY stored for a mailbox, if it is known.
fn numbering(tx: &Transaction<'_>, mailbox: MailboxId) -> Result<Option<u32>> {
    Ok(tx
        .prepare_cached("SELECT uidvalidity FROM mailbox WHERE id = ?1")?
        .query_row([mailbox.0], |row| row.get(0))
        .optional()?
        .flatten())
}

/// Change the flags of every copy of a Gmail message.
///
/// Inputs: the transaction, the message and the flags to add and to remove.
/// Gmail shows one message under each of its labels, so a star on one copy
/// is on all of them. Anywhere else copies are messages of their own, and
/// nothing changes. Returns an error if the update fails.
fn change_gmail_copies(tx: &Transaction<'_>, doc_id: DocId, add: Flags, remove: Flags) -> Result<()> {
    tx.execute(
        "UPDATE mailbox_message SET flags = (flags | ?2) & ~?3
         WHERE message_id = (SELECT id FROM message WHERE id = ?1 AND gm_msgid IS NOT NULL)
           AND flags <> (flags | ?2) & ~?3",
        params![doc_id as i64, add.0, remove.0],
    )?;
    Ok(())
}

/// Insert a copy row, taking the list date from the message.
///
/// Inputs: the transaction, the mailbox, the UID (negative for a
/// placeholder), the message and its flags. Returns an error if the insert
/// fails.
fn insert_copy(tx: &Transaction<'_>, mailbox: MailboxId, uid: i64, doc_id: DocId, flags: u32) -> Result<()> {
    tx.execute(
        "INSERT OR REPLACE INTO mailbox_message (mailbox_id, uid, message_id, flags, date)
         VALUES (?1, ?2, ?3, ?4, (SELECT date FROM message WHERE id = ?3))",
        params![mailbox.0, uid, doc_id as i64, flags],
    )?;
    Ok(())
}

/// A queued action with what is needed to take it back.
struct Queued {
    /// The action.
    action: Action,
    /// The flags its copy had before it.
    prev_flags: u32,
    /// Whether the server may have carried it out ([`Store::claim_action`]).
    claimed: bool,
}

/// Load a queued action.
///
/// Inputs: the transaction and the action id. Returns `None` when the action
/// is not queued.
fn load_action(tx: &Transaction<'_>, id: ActionId) -> Result<Option<Queued>> {
    let sql = format!(
        "SELECT {ACTION_COLUMNS}, prev_flags, claimed > 0 FROM action WHERE id = ?1 AND state = 'pending'"
    );
    let row = tx
        .query_row(&sql, [id.0], |row| Ok((action_from_row(row)?, row.get(13)?, row.get(14)?)))
        .optional()?;
    match row {
        Some((action, prev_flags, claimed)) => Ok(Some(Queued { action: action?, prev_flags, claimed })),
        None => Ok(None),
    }
}

/// Remove an action from the queue and its placeholder, if it has one.
///
/// Inputs: the transaction and the action. Returns an error if a statement
/// fails.
fn drop_queued(tx: &Transaction<'_>, id: ActionId) -> Result<()> {
    tx.execute(
        "DELETE FROM mailbox_message WHERE uid = -?1
           AND mailbox_id = (SELECT dest_mailbox_id FROM action WHERE id = ?1)",
        [id.0],
    )?;
    tx.execute("DELETE FROM action WHERE id = ?1", [id.0])?;
    Ok(())
}

/// Drop the queued actions on copies in a mailbox, undoing their local change.
///
/// Inputs: the transaction and the mailbox. Used when the server renumbered
/// the mailbox (a new UIDVALIDITY): the stored UIDs of these actions now
/// name other messages, so they must never be sent. Each is reverted as a
/// refused action is ([`revert`]); the copies this puts back in the mailbox
/// carry old UIDs and are for the caller to remove. A batch they belong to
/// counts them as refused. An opposite that waits for its copy names no UID
/// yet and stays, and so does the opposite of a move whose copy the server
/// named under a UIDVALIDITY that is not the old one. A dropped undo is noted
/// ([`lost_undos::note`]). Returns the number of actions dropped.
pub(crate) fn drop_pending_actions_in(tx: &Transaction<'_>, mailbox: MailboxId) -> Result<usize> {
    let ids: Vec<i64> = {
        let mut stmt =
            tx.prepare_cached(
                "SELECT id FROM action WHERE mailbox_id = ?1 AND state = 'pending' AND uid > 0
                   AND NOT EXISTS (SELECT 1 FROM mailbox m
                                   WHERE m.id = action.mailbox_id AND m.uidvalidity <> action.uidvalidity)
                 ORDER BY id DESC",
            )?;
        let rows = stmt.query_map([mailbox.0], |row| row.get(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        rows
    };
    tx.execute(
        "UPDATE action_batch SET last_error = ?2, refused = refused + (
             SELECT count(*) FROM action WHERE batch_id = action_batch.id AND mailbox_id = ?1 AND state = 'pending')
         WHERE id IN (SELECT batch_id FROM action WHERE mailbox_id = ?1 AND state = 'pending')",
        params![mailbox.0, RENUMBERED],
    )?;
    for id in &ids {
        if let Some(queued) = load_action(tx, ActionId(*id))? {
            if lost_undos::is_undo(tx, queued.action.id)? {
                let outcome = if queued.claimed { Outcome::Unsure { since: None } } else { Outcome::Unread };
                lost_undos::note(tx, &queued.action, outcome)?;
            }
            revert(tx, &queued.action, queued.prev_flags)?;
        }
    }
    Ok(ids.len())
}

/// Put the local rows back to their state before an action and delete it.
///
/// Inputs: the transaction, the action and the copy's flags before it. An
/// opposite of it that waits for the copy it was to make stays for [`settle`]
/// to decide on, which learns of this by a move's no longer showing. Returns
/// an error if a statement fails.
fn revert(tx: &Transaction<'_>, action: &Action, prev_flags: u32) -> Result<()> {
    // One without a UID was never sent.
    if action.uid > 0 {
        note_last_word(tx, action, None)?;
    }
    // A copy goes back only among those of its own numbering.
    let had_copy = action.uid > 0 && is_numbered(tx, action.mailbox, action.uidvalidity)?;
    match action.kind {
        ActionKind::SetFlags { add, remove } => {
            take_back_flags(tx, action, add, remove, prev_flags)?;
        }
        ActionKind::Move { dest } => {
            tx.execute(
                "DELETE FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2",
                params![dest.0, -action.id.0],
            )?;
            if let Some(opposite) = waiting_opposite(tx, action)? {
                delete_copy(tx, action.mailbox, -opposite.0)?;
            }
            if had_copy {
                insert_copy(tx, action.mailbox, i64::from(action.uid), action.doc_id, prev_flags)?;
            }
        }
        ActionKind::AddLabel { label } => {
            tx.execute(
                "DELETE FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2",
                params![label.0, -action.id.0],
            )?;
        }
        ActionKind::RemoveLabel | ActionKind::Delete => {
            if had_copy {
                insert_copy(tx, action.mailbox, i64::from(action.uid), action.doc_id, prev_flags)?;
            }
        }
    }
    tx.execute("DELETE FROM action WHERE id = ?1", [action.id.0])?;
    Ok(())
}

/// Build an [`Action`] from a row selected with [`ACTION_COLUMNS`].
///
/// Input: the row. Returns the action; the inner error reports an unknown
/// kind or a move without a destination.
pub(crate) fn action_from_row(row: &Row<'_>) -> rusqlite::Result<Result<Action>> {
    let kind_name: String = row.get(5)?;
    let dest: Option<i64> = row.get(8)?;
    let kind = match (kind_name.as_str(), dest) {
        ("set_flags", _) => ActionKind::SetFlags { add: Flags(row.get(6)?), remove: Flags(row.get(7)?) },
        ("move", Some(dest)) => ActionKind::Move { dest: MailboxId(dest) },
        ("add_label", Some(label)) => ActionKind::AddLabel { label: MailboxId(label) },
        ("remove_label", _) => ActionKind::RemoveLabel,
        ("delete", _) => ActionKind::Delete,
        // Kind names are text in the database, an open domain: anything else is corruption.
        (other, _) => return Ok(Err(StoreError::Corrupt(format!("action kind {other:?}")))),
    };
    Ok(Ok(Action {
        id: ActionId(row.get(0)?),
        account: AccountId(row.get(1)?),
        mailbox: MailboxId(row.get(2)?),
        uid: row.get(3)?,
        doc_id: row.get::<_, i64>(4)? as DocId,
        kind,
        attempts: row.get(9)?,
        uidvalidity: row.get(10)?,
        batch: row.get::<_, Option<i64>>(11)?.map(BatchId),
        takes_back: row.get(12)?,
    }))
}
