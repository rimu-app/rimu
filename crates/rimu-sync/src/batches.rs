//! Sending the queued actions of a batch together.
//!
//! A batch ("mark all as read") may hold tens of thousands of actions on one
//! mailbox. They go out in groups of [`GROUP`], each as commands over a UID
//! set, and what the server said about a group is recorded before the next
//! one is sent. So a connection that breaks in the middle loses nothing: the
//! groups done stay done and the next flush goes on with the rest. A group
//! the server refuses is rolled back (or sent again later) by itself.

use std::collections::HashSet;

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{may_delete_for_good, Action, ActionId, ActionKind, Flags, PassFence, Refused};

use crate::actions::{
    blocking, flag_names, open_to_change, refusal, store, under_fence, FlushReport, Opened, Sent, Server,
    NUMBERING_UNKNOWN, RENUMBERED,
};
use crate::connect::ImapStream;
use crate::deletions;
use crate::error::Result;
use crate::sync::account_removed;
use crate::timeout::{self, within};

/// Most actions sent together. A UID has at most ten digits, so the command
/// line stays under 6 KB, which every server takes.
const GROUP: usize = 500;

/// One step of a flush.
pub(crate) enum Work {
    /// One action, sent on its own.
    One(Action),
    /// Actions of one batch that go out in the same commands: the same kind,
    /// mailbox and UIDVALIDITY; at most [`GROUP`].
    Together(Vec<Action>),
}

/// Divide due actions into the steps they are sent in.
///
/// Input: the due actions, oldest first. Only neighbours are sent together,
/// so changes to a message keep their order. Returns the steps in order.
pub(crate) fn works(actions: Vec<Action>) -> Vec<Work> {
    let same = |a: &Action, b: &Action| {
        (a.batch, a.kind, a.mailbox, a.uidvalidity) == (b.batch, b.kind, b.mailbox, b.uidvalidity)
    };
    let mut works: Vec<Work> = Vec::new();
    for action in actions {
        match works.last_mut() {
            Some(Work::Together(group)) if group.len() < GROUP && same(&group[0], &action) => group.push(action),
            Some(Work::Together(_) | Work::One(_)) | None => works.push(match action.batch {
                Some(_) => Work::Together(vec![action]),
                None => Work::One(action),
            }),
        }
    }
    works
}

/// What a flush carries from one group of actions to the next.
pub(crate) struct Flush<'a> {
    /// The core.
    pub(crate) core: &'a Core,
    /// The flush's fence on the account.
    pub(crate) fence: &'a PassFence,
    /// The current time in Unix seconds.
    pub(crate) now: i64,
    /// The messages with a change that waits; later changes to them wait too.
    pub(crate) waiting: &'a mut HashSet<u64>,
    /// What was applied and rejected so far.
    pub(crate) report: &'a mut FlushReport,
}

/// What became of some actions of a group. A group is one outcome, except
/// for deletions on Gmail, where some may be refused before the rest is sent.
pub(crate) type Outcome = (Vec<ActionId>, Sent);

impl Flush<'_> {
    /// Send the actions of one group and record what the server did.
    ///
    /// Inputs: the actions (see [`Work::Together`]), the session, the
    /// mailbox currently selected read-write (updated
    /// here) and what the server can do. An error means the connection is
    /// unusable or the account was removed; the actions stay queued then.
    pub(crate) async fn send_together<S: ImapStream>(
        &mut self,
        actions: &[Action],
        session: &mut Session<S>,
        selected: &mut Option<Opened>,
        server: Server,
    ) -> Result<()> {
        let Some(first) = actions.first() else { return Ok(()) };
        let started = std::time::Instant::now();
        let sending = send(self.core, self.fence, first.kind, actions, session, selected, server);
        let outcome = within("sending queued actions", timeout::TRANSFER, sending).await;
        let elapsed = started.elapsed();
        tracing::debug!(batch = ?first.batch, kind = ?first.kind, actions = actions.len(), ?elapsed, "actions sent");
        match outcome {
            Ok(outcomes) => {
                for (ids, sent) in outcomes {
                    self.record(actions, &ids, sent)?;
                }
                Ok(())
            }
            Err(e) => {
                let (ids, store) = (ids_of(actions), self.core.store());
                // Superseded or not, the error that ended the flush is the one to report.
                blocking(|| store.fenced(self.fence, || store.retry_batch_later(&ids, &e.to_string())))?;
                Err(e)
            }
        }
    }

    /// Record what the server did with some actions of a group.
    ///
    /// Inputs: the group, the actions the outcome is for and the outcome.
    /// Returns an error when the account was removed or the store failed.
    fn record(&mut self, group: &[Action], ids: &[ActionId], sent: Sent) -> Result<()> {
        let (core, fence, batch) = (self.core, self.fence, group.first().and_then(|action| action.batch));
        match sent {
            // A batch has no moves, so there is no destination UID to record.
            Sent::Applied(_) => {
                let done = under_fence(core, fence, || core.store().complete_batch(ids).map(Some))?;
                self.report.applied += done.unwrap_or(0);
            }
            // A batch changes flags one way only, so there is no half to change back.
            Sent::Rejected { reason, refused: _ } => {
                tracing::warn!(?batch, reason, "server refused actions; rolling them back");
                let dropped = under_fence(core, fence, || core.store().reject_batch(ids, &reason).map(Some))?;
                self.report.rejected += dropped.unwrap_or(0);
            }
            Sent::Postponed { reason, refused } => {
                let now = self.now;
                let waits = under_fence(core, fence, || {
                    core.store().postpone_batch(ids, &reason, refused == Refused::First, now).map(Some)
                })?;
                if waits == Some(false) {
                    return self.record(group, ids, Sent::Rejected { reason, refused });
                }
                tracing::info!(?batch, reason, "server refused actions for now");
                self.waiting.extend(group.iter().filter(|a| ids.contains(&a.id)).map(|a| a.doc_id));
            }
            Sent::Held(reason) => tracing::info!(?batch, reason, "actions not sent yet"),
            Sent::Gone => tracing::debug!(?batch, "actions no longer queued; not sent"),
        }
        Ok(())
    }
}

/// The ids of actions, in their order.
fn ids_of(actions: &[Action]) -> Vec<ActionId> {
    actions.iter().map(|action| action.id).collect()
}

/// Send the commands for the actions of one group.
///
/// Inputs: the core, the flush's fence on the account, the actions with the
/// kind they share, the session, the mailbox currently selected read-write
/// (updated here) and what the server can do. The same checks as for a
/// single action come first (`actions::send`): the actions are still queued,
/// the account is the fence's still, and the UIDVALIDITY the server reports
/// is the one their UIDs belong to; a deletion has more (`deletions.rs`).
/// Then they are claimed ([`rimu_store::Store::claim_batch`]), and only
/// those still queued at that moment are named in a command. Returns the
/// outcomes.
async fn send<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    kind: ActionKind,
    actions: &[Action],
    session: &mut Session<S>,
    selected: &mut Option<Opened>,
    server: Server,
) -> Result<Vec<Outcome>> {
    let mut ids = ids_of(actions);
    let mut outcomes = Vec::new();
    let Some(target) = blocking(|| core.store().batch_to_send(&ids))? else { return Ok(vec![(ids, Sent::Gone)]) };
    if kind == ActionKind::Delete {
        if !may_delete_for_good(target.role) {
            return Ok(vec![(ids, Sent::refused_unsent(rimu_store::StoreError::NotDeletable.to_string()))]);
        }
        if server.is_gmail {
            ids = deletions::sort_out_elsewhere(core, ids, session, selected, &mut outcomes).await?;
        }
        if ids.is_empty() {
            return Ok(outcomes);
        }
    }
    let server_validity = match open_to_change(session, selected, target.mailbox, &target.mailbox_name).await? {
        Ok(opened) => opened.uidvalidity,
        Err(refused) => {
            outcomes.push((ids, refused));
            return Ok(outcomes);
        }
    };
    if core.store().fence_broken(fence).is_some() {
        return Err(account_removed());
    }
    let numbering = match target.uidvalidity {
        Some(downloaded_under) if downloaded_under != server_validity => Some(Sent::refused_unsent(RENUMBERED)),
        Some(_) => None,
        None => Some(Sent::Held(NUMBERING_UNKNOWN)),
    };
    if let Some(refused) = numbering {
        outcomes.push((ids, refused));
        return Ok(outcomes);
    }
    let claim = || -> Result<Vec<u32>> {
        let claimed = under_fence(core, fence, || core.store().claim_batch(&ids).map(Some))?.unwrap_or_default();
        Ok(claimed.into_iter().map(|(_, uid)| uid).collect())
    };
    let sent = match kind {
        ActionKind::SetFlags { add, remove } => match claim()? {
            uids if uids.is_empty() => Sent::Gone,
            uids => set_flags(session, &uids, add, remove).await?,
        },
        ActionKind::Delete => {
            let uids: Vec<u32> = actions.iter().filter(|a| ids.contains(&a.id)).map(|a| a.uid).collect();
            deletions::delete(session, &uids, server.has_uidplus, claim).await?
        }
        // Queued one at a time, never in a batch.
        ActionKind::Move { .. } | ActionKind::AddLabel { .. } | ActionKind::RemoveLabel => {
            Sent::Held("this kind of action is not sent in a batch")
        }
    };
    outcomes.push((ids, sent));
    Ok(outcomes)
}

/// Add and remove flags on messages of the selected mailbox.
///
/// Inputs: the session, the UIDs and the flags. A UID the server no longer
/// has is passed over by it (RFC 3501). Returns the outcome.
async fn set_flags<S: ImapStream>(session: &mut Session<S>, uids: &[u32], add: Flags, remove: Flags) -> Result<Sent> {
    let set = uid_ranges(uids);
    let mut changed = false;
    for (sign, flags) in [('+', add), ('-', remove)] {
        if flags == Flags::default() {
            continue;
        }
        let query = format!("{sign}FLAGS.SILENT ({})", flag_names(flags));
        if let Some(reason) = refusal(store(session, &set, &query).await)? {
            // A STORE that was done already is harmless to repeat.
            return Ok(if changed { Sent::refused_after_change(reason) } else { Sent::refused(reason) });
        }
        changed = true;
    }
    Ok(Sent::Applied(None))
}

/// Write UIDs as an IMAP sequence set, neighbours as ranges.
///
/// Input: the UIDs, in any order. Returns e.g. `3:5,9`. A range covers only
/// UIDs that were all given: one the store does not know may be a message
/// the user never saw, so a gap always ends a range.
pub(crate) fn uid_ranges(uids: &[u32]) -> String {
    let mut sorted = uids.to_vec();
    sorted.sort_unstable();
    sorted.dedup();
    let mut ranges: Vec<(u32, u32)> = Vec::new();
    for uid in sorted {
        match ranges.last_mut() {
            Some((_, last)) if *last + 1 == uid => *last = uid,
            Some(_) | None => ranges.push((uid, uid)),
        }
    }
    let written = |(first, last): &(u32, u32)| {
        if first == last {
            first.to_string()
        } else {
            format!("{first}:{last}")
        }
    };
    ranges.iter().map(written).collect::<Vec<_>>().join(",")
}

#[cfg(test)]
mod tests {
    use rimu_store::{AccountId, BatchId, MailboxId};

    use super::*;

    /// A queued action that marks a message read.
    fn action(id: i64, mailbox: i64, batch: Option<i64>) -> Action {
        Action {
            id: ActionId(id),
            account: AccountId(1),
            mailbox: MailboxId(mailbox),
            uid: id as u32,
            doc_id: id as u64,
            kind: ActionKind::SetFlags { add: Flags::SEEN, remove: Flags::default() },
            attempts: 0,
            uidvalidity: Some(1),
            batch: batch.map(BatchId),
            takes_back: false,
        }
    }

    #[test]
    fn a_range_never_covers_a_uid_that_was_not_given() {
        assert_eq!(uid_ranges(&[9, 4, 3, 5, 4]), "3:5,9");
        assert_eq!(uid_ranges(&[1, 3, 5]), "1,3,5");
        assert_eq!(uid_ranges(&[u32::MAX, u32::MAX - 1]), format!("{}:{}", u32::MAX - 1, u32::MAX));
        assert_eq!(uid_ranges(&[]), "");
    }

    #[test]
    fn a_batch_is_sent_in_groups_by_mailbox_and_other_actions_alone_and_in_order() {
        let mut actions = vec![action(1, 1, None), action(2, 1, None)];
        actions.extend((3..1_203).map(|id| action(id, 1, Some(7))));
        actions.extend([action(2_000, 2, Some(7)), action(2_001, 2, Some(8)), action(2_002, 2, None)]);
        let sizes: Vec<usize> = works(actions)
            .iter()
            .map(|work| match work {
                Work::One(_) => 0,
                Work::Together(group) => group.len(),
            })
            .collect();
        assert_eq!(sizes, vec![0, 0, 500, 500, 200, 1, 1, 0]);
    }
}
