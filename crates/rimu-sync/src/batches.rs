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
use rimu_store::{Action, ActionId, ActionKind, Flags, MailboxId, PassFence};

use crate::actions::{
    blocking, flag_names, open_to_change, refusal, store, under_fence, FlushReport, Sent, NUMBERING_UNKNOWN, RENUMBERED,
};
use crate::connect::ImapStream;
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

/// Send the actions of one group and record what the server did.
///
/// Inputs: the core, the flush's fence on the account, the actions (see
/// [`Work::Together`]), the session, the mailbox currently selected
/// read-write with its UIDVALIDITY (updated here), the current time, the
/// messages with a change that waits (those of a group refused for now are
/// added) and the flush's report (added to). An error means the connection
/// is unusable or the account was removed; the actions stay queued then.
#[allow(clippy::too_many_arguments)]
pub(crate) async fn send_together<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    actions: &[Action],
    session: &mut Session<S>,
    selected: &mut Option<(MailboxId, u32)>,
    now: i64,
    waiting: &mut HashSet<u64>,
    report: &mut FlushReport,
) -> Result<()> {
    let Some(first) = actions.first() else { return Ok(()) };
    let ids: Vec<ActionId> = actions.iter().map(|action| action.id).collect();
    let started = std::time::Instant::now();
    let sending = send(core, fence, first.kind, &ids, session, selected);
    let outcome = within("sending queued actions", timeout::TRANSFER, sending).await;
    let elapsed = started.elapsed();
    tracing::debug!(batch = ?first.batch, kind = ?first.kind, actions = ids.len(), ?elapsed, "actions sent");
    let sent = match outcome {
        Ok(sent) => sent,
        Err(e) => {
            // Superseded or not, the error that ended the flush is the one to report.
            blocking(|| core.store().fenced(fence, || core.store().retry_batch_later(&ids, &e.to_string())))?;
            return Err(e);
        }
    };
    match sent {
        // A batch has no moves, so there is no destination UID to record.
        Sent::Applied(_) => {
            let done = under_fence(core, fence, || core.store().complete_batch(&ids).map(Some))?;
            report.applied += done.unwrap_or(0);
        }
        Sent::Rejected(reason) => {
            tracing::warn!(batch = ?first.batch, reason, "server refused actions; rolling them back");
            let dropped = under_fence(core, fence, || core.store().reject_batch(&ids, &reason).map(Some))?;
            report.rejected += dropped.unwrap_or(0);
        }
        Sent::Postponed(reason) => {
            let waits = under_fence(core, fence, || core.store().postpone_batch(&ids, &reason, now).map(Some))?;
            if waits == Some(false) {
                tracing::warn!(batch = ?first.batch, reason, "server kept refusing actions; rolling them back");
                let dropped = under_fence(core, fence, || core.store().reject_batch(&ids, &reason).map(Some))?;
                report.rejected += dropped.unwrap_or(0);
            } else {
                waiting.extend(actions.iter().map(|action| action.doc_id));
                tracing::info!(batch = ?first.batch, reason, "server refused actions for now");
            }
        }
        Sent::Held(reason) => tracing::info!(batch = ?first.batch, reason, "actions not sent yet"),
        Sent::Gone => tracing::debug!(batch = ?first.batch, "actions no longer queued; not sent"),
    }
    Ok(())
}

/// Send the commands for the actions of one group.
///
/// Inputs: as [`send_together`], with the actions' kind and ids. The same
/// checks as for a single action come first (`actions::send`): the actions
/// are still queued, the account is the fence's still, and the UIDVALIDITY
/// the server reports is the one their UIDs belong to. Then they are claimed
/// ([`rimu_store::Store::claim_batch`]), and only those still queued at that
/// moment are named in a command. Returns the outcome for the group.
async fn send<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    kind: ActionKind,
    ids: &[ActionId],
    session: &mut Session<S>,
    selected: &mut Option<(MailboxId, u32)>,
) -> Result<Sent> {
    let Some(target) = blocking(|| core.store().batch_to_send(ids))? else { return Ok(Sent::Gone) };
    let server_validity = match open_to_change(session, selected, target.mailbox, &target.mailbox_name).await? {
        Ok(validity) => validity,
        Err(refused) => return Ok(refused),
    };
    if core.store().fence_broken(fence).is_some() {
        return Err(account_removed());
    }
    match target.uidvalidity {
        Some(downloaded_under) if downloaded_under != server_validity => return Ok(Sent::Rejected(RENUMBERED.into())),
        Some(_) => {}
        None => return Ok(Sent::Held(NUMBERING_UNKNOWN)),
    }
    let claimed = under_fence(core, fence, || core.store().claim_batch(ids).map(Some))?.unwrap_or_default();
    let uids: Vec<u32> = claimed.into_iter().map(|(_, uid)| uid).collect();
    if uids.is_empty() {
        return Ok(Sent::Gone);
    }
    match kind {
        ActionKind::SetFlags { add, remove } => set_flags(session, &uids, add, remove).await,
        // Queued one at a time, never in a batch.
        ActionKind::Move { .. } | ActionKind::AddLabel { .. } | ActionKind::RemoveLabel => {
            Ok(Sent::Held("this kind of action is not sent in a batch"))
        }
    }
}

/// Add and remove flags on messages of the selected mailbox.
///
/// Inputs: the session, the UIDs and the flags. A UID the server no longer
/// has is passed over by it (RFC 3501). Returns the outcome.
async fn set_flags<S: ImapStream>(
    session: &mut Session<S>,
    uids: &[u32],
    add: Flags,
    remove: Flags,
) -> Result<Sent> {
    let set = uid_ranges(uids);
    for (sign, flags) in [('+', add), ('-', remove)] {
        if flags == Flags::default() {
            continue;
        }
        let query = format!("{sign}FLAGS.SILENT ({})", flag_names(flags));
        if let Some(reason) = refusal(store(session, &set, &query).await)? {
            // A STORE that was done already is harmless to repeat.
            return Ok(Sent::refused(reason));
        }
    }
    Ok(Sent::Applied(None))
}

/// Write UIDs as an IMAP sequence set, neighbours as ranges.
///
/// Input: the UIDs, in any order. Returns e.g. `3:5,9`. A range covers only
/// UIDs that were all given: one the store does not know may be a message
/// the user never saw, so a gap always ends a range.
fn uid_ranges(uids: &[u32]) -> String {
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
    use rimu_store::{AccountId, BatchId};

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
