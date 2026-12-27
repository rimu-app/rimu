//! Replaying the offline action queue to the server.

use std::collections::HashSet;

use async_imap::imap_proto::rfc4315::UidSetMember;
use async_imap::imap_proto::{Outcome, Response, ResponseCode, Status};
use async_imap::Session;
use rimu_core::Core;
use rimu_store::{
    AccountId, Action, ActionKind, Claim, Fenced, Flags, KnownUids, MailboxId, PassFence, Refused, StoreError,
    Superseded, ToSend,
};

use crate::batches::{works, Flush, Work};
use crate::commands;
use crate::connect::ImapStream;
use crate::copied_moves::{self, CopyMove, LabelFound};
use crate::error::{Result, SyncError};
use crate::forwarded::{keeps_forwarded, FORWARDED_KEYWORD};
use crate::refusals::is_temporary;
use crate::sync::{account_removed, flags_of};
use crate::timeout::{self, within};

/// What one replay of the queue did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct FlushReport {
    /// Actions the server accepted.
    pub applied: usize,
    /// Actions the server refused for good; their local change was rolled back.
    pub rejected: usize,
}

/// Outcome of sending one action, or several together.
pub(crate) enum Sent {
    /// Accepted, or nothing to do; for a move or an added label, the copy it
    /// made if the server named it (`COPYUID`).
    Applied(Option<CopiedUid>),
    /// Refused by the server with this explanation, or refused here
    /// because the copy's UID no longer names it on the server.
    Rejected {
        /// The explanation.
        reason: String,
        /// What was refused.
        refused: Refused,
    },
    /// Refused by the server for a reason that may pass ([`is_temporary`]):
    /// it is sent again after a pause.
    Postponed {
        /// The server's explanation.
        reason: String,
        /// What was refused.
        refused: Refused,
    },
    /// Not sent, for this reason, and left queued for a later flush.
    Held(&'static str),
    /// Not sent: no longer queued since the flush read it (undone, or
    /// dropped with the copies of its mailbox when another pass found it
    /// renumbered).
    Gone,
}

impl Sent {
    /// The outcome of a command the server refused.
    ///
    /// Input: the server's reason. Nothing may have been changed by the
    /// action's earlier commands ([`Sent::refused_after_change`]).
    pub(crate) fn refused(reason: String) -> Sent {
        Sent::refused_when(reason, Refused::First)
    }

    /// The outcome of a command the server refused after it carried out
    /// others of the same action, all of them harmless to repeat.
    ///
    /// Input: the server's reason. The action stays claimed, so that an undo
    /// sends the opposite.
    pub(crate) fn refused_after_change(reason: String) -> Sent {
        Sent::refused_when(reason, Refused::Later)
    }

    /// The outcome when the server refused what comes before an action's own
    /// commands.
    ///
    /// Input: the server's reason.
    pub(crate) fn refused_before(reason: String) -> Sent {
        Sent::refused_when(reason, Refused::Before)
    }

    /// The outcome of an action that is refused here, without a command.
    ///
    /// Input: the reason.
    pub(crate) fn refused_unsent(reason: impl Into<String>) -> Sent {
        Sent::Rejected { reason: reason.into(), refused: Refused::Before }
    }

    /// A refusal, by whether its reason may pass.
    ///
    /// Inputs: the server's reason and what it refused.
    fn refused_when(reason: String, refused: Refused) -> Sent {
        if is_temporary(&reason) {
            Sent::Postponed { reason, refused }
        } else {
            Sent::Rejected { reason, refused }
        }
    }
}

/// The destination of a copy or move as `COPYUID` names it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct CopiedUid {
    /// The destination mailbox's UIDVALIDITY the UID belongs to.
    pub(crate) uidvalidity: u32,
    /// The copy's UID there.
    pub(crate) uid: u32,
}

/// Why an action on a renumbered mailbox is refused without being sent.
pub(crate) const RENUMBERED: &str = "the mailbox was renumbered on the server";

/// Why the undo of an added label is refused without being sent.
const LABEL_GIVEN_AGAIN: &str = "the label was given again meanwhile";

/// Why an action is held: its copy was stored by an earlier version of the
/// app during a first download that did not finish, without the UIDVALIDITY.
pub(crate) const NUMBERING_UNKNOWN: &str = "the mailbox's numbering is not known yet; it is checked by the next sync";

/// One lock per account for applying actions, so two passes that overlap
/// never apply the same queued action twice.
pub(crate) fn flush_lock(account: AccountId) -> std::sync::Arc<tokio::sync::Mutex<()>> {
    static LOCKS: std::sync::OnceLock<
        std::sync::Mutex<std::collections::HashMap<i64, std::sync::Arc<tokio::sync::Mutex<()>>>>,
    > = std::sync::OnceLock::new();
    let mut locks = LOCKS.get_or_init(Default::default).lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    locks.entry(account.0).or_default().clone()
}

/// Send every due action of an account to the server, oldest first.
///
/// Inputs: the core, the account, an authenticated session and the current
/// time in Unix seconds (actions inside their undo window are skipped). An
/// action the server refuses (`NO` or `BAD`) is rolled back locally, unless
/// the refusal is one that may pass: then it stays queued and is sent again
/// after a pause, for up to a day ([`rimu_store::Store::postpone_action`]).
/// A flag change of which the server took only the first half is changed back
/// there in the same flush ([`rimu_store::Store::reject_sent_action`]).
/// Rolled back is also one whose mailbox the server renumbered (a new UIDVALIDITY) since its
/// copy was downloaded, without any command being sent for it. One whose
/// mailbox has no UIDVALIDITY stored stays queued, unsent (see `send`).
/// A destination UID from `COPYUID` is recorded only under the UIDVALIDITY
/// stored for that mailbox, checked in the transaction that records it
/// ([`rimu_store::Store::complete_copied_action`]). A connection failure
/// (also a STORE, EXPUNGE or SELECT answer cut off by a closed connection,
/// see `send`) leaves the action queued and ends the flush with that
/// error; a server that refuses `CAPABILITY` is sent actions without the
/// extensions (MOVE, UIDPLUS, Gmail labels).
/// Actions of a batch ("mark all as read") on one mailbox are sent together,
/// some hundreds of UIDs in a command (see `batches.rs`).
/// The due actions are read after the account's flush lock is taken, and
/// the account is the one with this id when the flush starts (see
/// `flush_fenced`). Returns how many actions were applied and rejected.
pub async fn flush_actions<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    now: i64,
) -> Result<FlushReport> {
    let fence = blocking(|| core.store().fence_account(account, None))?;
    flush_fenced(core, &fence, session, now).await
}

/// [`flush_actions`] for the account of a pass's fence.
///
/// Inputs: the fence the pass took on its account
/// ([`rimu_store::Store::fence_account`]), the session and the current time.
/// Each action is read again right before it is sent and claimed, and nothing
/// is sent for one no longer queued; nor, once the account was removed after the
/// fence was taken (its ids may name another account's rows by then), for
/// any: the flush ends with [`StoreError::NotFound`]. What the server did is
/// recorded under the fence. Returns as [`flush_actions`].
pub(crate) async fn flush_fenced<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    session: &mut Session<S>,
    now: i64,
) -> Result<FlushReport> {
    let account = fence.account();
    // One flush per account at a time: a sync round and a delivery pass may overlap.
    let lock = flush_lock(account);
    let _flushing = lock.lock().await;
    let mut report = FlushReport::default();
    let actions = blocking(|| {
        core.store().queue_waiting_marks(account, now)?;
        report.rejected += core.store().settle_undone_actions(account)?.given_up;
        core.store().due_actions(account, now)
    })?;
    if actions.is_empty() {
        return Ok(report);
    }
    let asking = within("asking for capabilities", timeout::COMMAND, commands::capabilities(session)).await;
    let capabilities = commands::refusal(asking)?.unwrap_or_else(|reason| {
        // Without the list, nothing optional is used and labels are not removed.
        tracing::warn!(reason, "the server refused CAPABILITY; sending actions without extensions");
        HashSet::new()
    });
    let server = Server {
        can_move: capabilities.contains("MOVE"),
        has_uidplus: capabilities.contains("UIDPLUS"),
        is_gmail: capabilities.contains("X-GM-EXT-1"),
    };
    let mut selected: Option<Opened> = None;
    // Messages with a change that waits: later changes to them wait too.
    let mut waiting = HashSet::new();

    let mut works = std::collections::VecDeque::from(works(actions));
    while let Some(work) = works.pop_front() {
        let action = match work {
            Work::One(action) => action,
            Work::Together(mut actions) => {
                actions.retain(|action| !waiting.contains(&action.doc_id));
                let mut flush = Flush { core, fence, now, waiting: &mut waiting, report: &mut report };
                flush.send_together(&actions, session, &mut selected, server).await?;
                continue;
            }
        };
        if waiting.contains(&action.doc_id) {
            continue;
        }
        let started = std::time::Instant::now();
        let outcome = within(
            "sending a queued action",
            timeout::COMMAND,
            send(core, fence, &action, session, &mut selected, server),
        )
        .await;
        tracing::debug!(action = action.id.0, kind = ?action.kind, elapsed = ?started.elapsed(), "action sent");
        match outcome {
            Ok(Sent::Applied(copied)) => {
                let recorded = under_fence(core, fence, || match copied {
                    Some(copied) => core.store().complete_copied_action(action.id, copied.uidvalidity, copied.uid),
                    None => core.store().complete_action(action.id, None).map(|()| None),
                })?;
                tracing::debug!(action = action.id.0, ?copied, ?recorded, "action applied");
                report.applied += 1;
                // Undone meanwhile, it is taken back now, or not at all.
                report.rejected += blocking(|| core.store().settle_undone_actions(account))?.given_up;
            }
            Ok(Sent::Rejected { reason, refused }) => {
                tracing::warn!(action = action.id.0, reason, "server refused an action; rolling it back");
                let half = under_fence(core, fence, || core.store().reject_sent_action(action.id, refused))?;
                // Next, before a later move takes the message away.
                half.into_iter().for_each(|half| works.push_front(Work::One(half)));
                report.rejected += 1;
            }
            Ok(Sent::Postponed { reason, refused }) => {
                let waits = under_fence(core, fence, || {
                    core.store().postpone_action(action.id, &reason, refused == Refused::First, now).map(Some)
                })?;
                if waits == Some(false) {
                    tracing::warn!(action = action.id.0, reason, "server kept refusing an action; rolling it back");
                    let half = under_fence(core, fence, || core.store().reject_sent_action(action.id, refused))?;
                    half.into_iter().for_each(|half| works.push_front(Work::One(half)));
                    report.rejected += 1;
                } else {
                    waiting.insert(action.doc_id);
                    tracing::info!(action = action.id.0, reason, "server refused an action for now");
                }
            }
            Ok(Sent::Held(reason)) => {
                tracing::info!(action = action.id.0, reason, "action not sent yet");
            }
            Ok(Sent::Gone) => {
                tracing::debug!(action = action.id.0, "action no longer queued; not sent");
            }
            Err(e) => {
                // Superseded or not, the error that ended the flush is the one to report.
                blocking(|| core.store().fenced(fence, || core.store().retry_action_later(action.id, &e.to_string())))?;
                return Err(e);
            }
        }
    }
    Ok(report)
}

/// Record what the server did with an action, under the flush's fence.
///
/// Inputs: the core, the fence and the store write. The action may have
/// left the queue since it was sent (dropped with its mailbox's copies by
/// another pass that found the mailbox renumbered): its local change is
/// already undone then, and nothing is left to record. Returns the write's
/// result (`None` also for an action no longer queued), or
/// [`StoreError::NotFound`] for the account when it was removed since the
/// fence was taken.
pub(crate) fn under_fence<T>(
    core: &Core,
    fence: &PassFence,
    write: impl FnOnce() -> rimu_store::Result<Option<T>>,
) -> Result<Option<T>> {
    match blocking(|| core.store().fenced(fence, write)) {
        Ok(Fenced::Done(recorded)) => Ok(recorded),
        Ok(Fenced::Superseded(Superseded::AccountRemoved | Superseded::MailboxChanged)) => Err(account_removed()),
        Err(StoreError::NotFound(_)) => Ok(None),
        Err(
            e @ (StoreError::Sqlite(_)
            | StoreError::Io { .. }
            | StoreError::SchemaTooNew { .. }
            | StoreError::Damaged(_)
            | StoreError::MovePending
            | StoreError::NotDeletable
            | StoreError::Corrupt(_)),
        ) => Err(e.into()),
    }
}

/// What the server can do, as far as sending actions cares.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Server {
    /// Has `MOVE` (RFC 6851).
    pub(crate) can_move: bool,
    /// Has `UIDPLUS` (RFC 4315): `UID EXPUNGE` and `COPYUID`.
    pub(crate) has_uidplus: bool,
    /// Is Gmail (`X-GM-EXT-1`), where mailboxes are labels.
    pub(crate) is_gmail: bool,
}

/// Send one action.
///
/// Inputs: the core, the flush's fence on the account, the action as the
/// flush read it, the session, the mailbox currently selected read-write
/// with what the server reported for it (updated here), and what
/// the server can do. The action is read again first, with everything the
/// command needs, in one snapshot ([`rimu_store::Store::action_to_send`]):
/// one no longer queued is not sent. Before any command for the action, the
/// account is checked to be the fence's still (no removal since: the rows
/// just read were its own), and the UIDVALIDITY of the mailbox actually
/// selected (for a removed Gmail label, the one holding the other copy) is
/// compared with the one the UID belongs to: the one recorded with the
/// action when it was queued (for an action queued before that was
/// recorded, and for the other copy of a removed label, the one stored for
/// the mailbox, read with the UID). A different one means the UID may now
/// name another message, so the action is refused unsent; that holds also
/// when another pass reset the mailbox under a new UIDVALIDITY after the
/// action was read. Sync stores the UIDVALIDITY before the first copy of a
/// download (also one that does not finish), so the action is sent during
/// an unfinished first download when the server still has that numbering.
/// None known while the server reports one means the copy was stored by an
/// earlier version of the app, which kept it only at the end of a download,
/// during one that did not finish: its numbering is unknown, so the action
/// is held, unsent and queued, until the next sync of the mailbox has
/// checked the copies against the server and stored the UIDVALIDITY (or
/// dropped them with their actions). A SELECT answer without a UIDVALIDITY
/// (which async-imap also gives for a connection that closed during SELECT)
/// is a protocol error, as for EXAMINE in the sync, never a renumbering.
/// Last before its first command the action is claimed
/// ([`rimu_store::Store::claim_action_for`]): one undone up to then is not
/// sent, nor is a label the message has by then. The undo of an added label
/// is sent only while the copy that made is in the label's mailbox: Gmail takes
/// a label off the message, whichever copy stands for it. The server is asked
/// before the other mailbox is opened, and what a sync recorded since counts
/// at the claim.
/// Each command's tagged answer is read: a STORE or EXPUNGE refused with NO
/// or BAD rejects the action, a closed connection is an error. Returns
/// whether the server applied or refused it, or that it is held or gone;
/// an account removed since the fence is [`StoreError::NotFound`], and
/// other errors mean the connection is unusable.
async fn send<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    action: &Action,
    session: &mut Session<S>,
    selected: &mut Option<Opened>,
    server: Server,
) -> Result<Sent> {
    if action.kind == ActionKind::RemoveLabel && !server.is_gmail {
        return Ok(Sent::refused_unsent("only Gmail has labels to remove"));
    }
    // The copy the command is sent for: the one acted on, except that Gmail
    // takes a label off only through a copy in another mailbox (a mailbox's
    // own label is not among the labels of the messages seen in it, so a
    // STORE there answers OK and changes nothing).
    let target = match blocking(|| core.store().action_to_send(action))? {
        ToSend::Ready(target) => target,
        ToSend::NotQueued => return Ok(Sent::Gone),
        ToSend::NoOtherCopy => {
            return Ok(Sent::refused_unsent("the message is in no other mailbox to reach its labels from"))
        }
    };
    let (mailbox, uid) = (target.mailbox, target.uid);
    if let Some(copy) = &target.label_copy {
        *selected = None;
        match copied_moves::label_still_there(session, copy).await? {
            LabelFound::Own => {}
            LabelFound::None => return Ok(Sent::Applied(None)),
            LabelFound::Another => return Ok(Sent::refused_unsent(LABEL_GIVEN_AGAIN)),
            LabelFound::Refused(reason) => return Ok(Sent::refused_before(reason)),
        }
    }
    let made = match action.kind {
        ActionKind::Move { .. } => {
            match copied_moves::copy_still_there(core, fence, session, selected, action).await? {
                Ok(made) => made,
                Err(refused) => return Ok(refused),
            }
        }
        ActionKind::SetFlags { .. } | ActionKind::AddLabel { .. } | ActionKind::RemoveLabel | ActionKind::Delete => {
            None
        }
    };
    let opened = match open_to_change(session, selected, mailbox, &target.mailbox_name).await? {
        Ok(opened) => opened,
        Err(refused) => return Ok(refused),
    };
    if let Some(reason) = core.store().fence_broken(fence) {
        tracing::info!(action = action.id.0, ?reason, "the account was removed; not sending its actions");
        return Err(account_removed());
    }
    match target.uidvalidity {
        Some(downloaded_under) if downloaded_under != opened.uidvalidity => {
            return Ok(Sent::refused_unsent(RENUMBERED));
        }
        Some(_) => {}
        None => return Ok(Sent::Held(NUMBERING_UNKNOWN)),
    }
    let known = match under_fence(core, fence, || core.store().claim_action_for(action.id, &target).map(Some))? {
        Some(Claim::Send(known)) => known,
        Some(Claim::HasLabel) => return Ok(Sent::Applied(None)),
        Some(Claim::LabelReplaced) => return Ok(Sent::refused_unsent(LABEL_GIVEN_AGAIN)),
        Some(Claim::NotQueued) | None => return Ok(Sent::Gone),
    };
    match action.kind {
        ActionKind::SetFlags { add, remove } => {
            let (add, remove) = if action.takes_back {
                match still_to_take_back(session, uid, add, remove).await? {
                    Ok(left) => left,
                    Err(reason) => return Ok(Sent::refused(reason)),
                }
            } else {
                (add, remove)
            };
            let mut changed = false;
            for (sign, flags) in [('+', add), ('-', remove)] {
                // A server without the keyword is not asked for it: the mark
                // is kept here (`Store::mark_original`).
                let flags = if opened.keeps_forwarded { flags } else { flags.without(Flags::FORWARDED) };
                if flags == Flags::default() {
                    continue;
                }
                let query = format!("{sign}FLAGS.SILENT ({})", flag_names(flags));
                if let Some(reason) = refusal(store(session, uid, &query).await)? {
                    // A STORE that was done already is harmless to repeat.
                    return Ok(if changed { Sent::refused_after_change(reason) } else { Sent::refused(reason) });
                }
                changed = true;
            }
            Ok(Sent::Applied(None))
        }
        ActionKind::Move { dest } => {
            let dest_name = quote(&other_name(&target)?);
            if made.is_none() && copied_moves::was_done(core, session, action.id, uid).await? {
                return Ok(Sent::Applied(None));
            }
            // A move that has a copy already goes on from it: MOVE would make
            // another one.
            if server.can_move && made.is_none() {
                return copy_command(session, "MOVE", uid, &dest_name, known).await;
            }
            let (made, has_uidplus) = (made.as_ref(), server.has_uidplus);
            let moved = CopyMove { action, opened, uid, dest, dest_name: &dest_name, known, made, has_uidplus };
            copied_moves::copy_and_delete(core, fence, session, moved).await
        }
        ActionKind::AddLabel { .. } => {
            // On Gmail a copy into a label's mailbox gives the message that label.
            let label_name = quote(&other_name(&target)?);
            copy_command(session, "COPY", uid, &label_name, known).await
        }
        // Always queued in a batch, whose own checks come before the command.
        ActionKind::Delete => Ok(Sent::Held("a deletion is sent only as part of a batch")),
        ActionKind::RemoveLabel => {
            // Taking the label off removes the message from the label's
            // mailbox and leaves its other labels (and All Mail) alone.
            // Marking the copy there deleted instead could delete the message
            // for good, depending on the account's settings.
            let query = format!("-X-GM-LABELS ({})", gmail_label(&other_name(&target)?));
            match refusal(store(session, uid, &query).await)? {
                Some(reason) => Ok(Sent::refused(reason)),
                None => Ok(Sent::Applied(None)),
            }
        }
    }
}

/// What is left to do of a flag change that takes back another one.
///
/// That one added flags, then removed others, and nobody knows how far it
/// came. Inputs: the session with the mailbox selected, the message's UID,
/// the flags to put back and those to take off. The message's flags are read:
/// without any of the flags to take off, the first command was not carried
/// out (or this was done before), so the second was not either, and whatever
/// is missing was taken off by someone else. Returns both sets without what
/// is right already, empty ones for a message that is gone, or the reason
/// when the server refused to say. Errors mean the connection is unusable.
async fn still_to_take_back<S: ImapStream>(
    session: &mut Session<S>,
    uid: u32,
    put_back: Flags,
    take_off: Flags,
) -> Result<std::result::Result<(Flags, Flags), String>> {
    let nothing = (Flags::default(), Flags::default());
    let answer = commands::uid_fetch(session, &uid.to_string(), "(UID FLAGS)").await?;
    if let Some(reason) = answer.refused {
        return Ok(Err(reason));
    }
    let Some(found) = answer.fetches.iter().find(|fetched| fetched.uid == Some(uid)).map(flags_of) else {
        return Ok(Ok(nothing));
    };
    let there = Flags(take_off.0 & found.0);
    if take_off != Flags::default() && there == Flags::default() {
        return Ok(Ok(nothing));
    }
    Ok(Ok((put_back.without(found), there)))
}

/// The mailbox a flush has open read-write.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Opened {
    /// The mailbox.
    pub(crate) mailbox: MailboxId,
    /// The UIDVALIDITY the server reported for it.
    pub(crate) uidvalidity: u32,
    /// Whether it keeps the forwarded keyword ([`keeps_forwarded`]).
    pub(crate) keeps_forwarded: bool,
}

/// Open a mailbox read-write, unless it is the one open already.
///
/// Inputs: the session, the mailbox currently selected read-write (updated
/// here), and the mailbox with its name. Returns the open mailbox, or the
/// outcome for the actions waiting for it when the server refused; an answer
/// without a UIDVALIDITY and a broken connection are errors.
pub(crate) async fn open_to_change<S: ImapStream>(
    session: &mut Session<S>,
    selected: &mut Option<Opened>,
    mailbox: MailboxId,
    name: &str,
) -> Result<std::result::Result<Opened, Sent>> {
    if let Some(opened) = selected.filter(|opened| opened.mailbox == mailbox) {
        return Ok(Ok(opened));
    }
    *selected = None;
    let opened = match session.select(name).await {
        Ok(answer) => Opened {
            mailbox,
            uidvalidity: answer.uid_validity.ok_or_else(|| {
                // Every server gives it; a connection that closed during
                // SELECT reads as an answer without it.
                SyncError::Protocol(format!("no UIDVALIDITY for the mailbox {name}"))
            })?,
            keeps_forwarded: keeps_forwarded(&answer.permanent_flags),
        },
        Err(async_imap::error::Error::No(reason) | async_imap::error::Error::Bad(reason)) => {
            return Ok(Err(Sent::refused_before(reason)))
        }
        // Everything else (network, protocol; the enum is
        // non-exhaustive) leaves the connection unusable, as in `refusal`.
        Err(e) => return Err(e.into()),
    };
    *selected = Some(opened);
    Ok(Ok(opened))
}

/// The name of an action's other mailbox (destination or label).
///
/// Input: where the action is sent. Returns the name, or
/// [`StoreError::NotFound`] when the store gave none (a move or label
/// action always has one).
fn other_name(target: &rimu_store::ActionTarget) -> Result<String> {
    Ok(target.other_name.clone().ok_or(StoreError::NotFound("destination mailbox"))?)
}

/// The `X-GM-LABELS` name of a Gmail mailbox.
///
/// Input: the mailbox name as the server lists it (modified UTF-7, which is
/// also how Gmail writes labels). Returns `\Inbox` for the inbox and the
/// quoted name for every other mailbox.
fn gmail_label(mailbox: &str) -> String {
    if mailbox.eq_ignore_ascii_case("INBOX") {
        "\\Inbox".to_string()
    } else {
        quote(mailbox)
    }
}

/// Run `UID STORE` and read its answer to the tagged line.
///
/// Inputs: the session, the UID or UID set and the STORE query (a `.SILENT`
/// one, or Gmail's `-X-GM-LABELS`; the untagged FETCH responses are not read).
/// Returns `Ok` only once the server answered OK; a NO or BAD answer is
/// `Error::No` or `Bad`, and a connection that closes first is
/// `ConnectionLost` (async-imap's own `uid_store` takes both for success).
pub(crate) async fn store<S: ImapStream>(
    session: &mut Session<S>,
    uids: impl std::fmt::Display,
    query: &str,
) -> async_imap::error::Result<()> {
    session.run_command_and_check_ok(format!("UID STORE {uids} {query}")).await
}

/// Split an IMAP result into "refused by the server" and real failures.
///
/// Input: the result of a command. Returns `Ok(None)` on success,
/// `Ok(Some(reason))` when the server answered `NO` or `BAD`, and an error
/// for anything else (network, protocol).
pub(crate) fn refusal(result: async_imap::error::Result<()>) -> Result<Option<String>> {
    match result {
        Ok(()) => Ok(None),
        Err(async_imap::error::Error::No(reason) | async_imap::error::Error::Bad(reason)) => Ok(Some(reason)),
        Err(e) => Err(e.into()),
    }
}

/// Run `UID MOVE` or `UID COPY` for one message and read which copy it made.
///
/// Inputs: the session, `MOVE` or `COPY`, the message's UID, the destination's
/// quoted name and the UIDs known there before. async-imap's own `uid_mv`
/// discards the `COPYUID` response code, so the responses are read here: it
/// comes with the tagged OK, or before it with an untagged one, as `MOVE` has
/// to send it. Returns the outcome, with the copy when all that the server
/// said of it agrees ([`copied_uid`]) and it was not there before.
pub(crate) async fn copy_command<S: ImapStream>(
    session: &mut Session<S>,
    verb: &'static str,
    uid: u32,
    dest_name: &str,
    known: KnownUids,
) -> Result<Sent> {
    let tag = session.run_command(format!("UID {verb} {uid} {dest_name}")).await?;
    // What each `COPYUID` said; `None` for one that makes no sense.
    let mut named: Vec<Option<CopiedUid>> = Vec::new();
    loop {
        let response = session
            .read_response()
            .await?
            .ok_or_else(|| SyncError::Protocol("connection closed while moving a message".into()))?;
        match response.parsed() {
            Response::Data { status: Status::Ok, outcome } => named.extend(copied_uid(outcome, uid)),
            Response::Done { tag: done, status, outcome } if *done == tag => {
                let text = || outcome.information.as_deref().unwrap_or("no reason given").to_string();
                return match status {
                    Status::Ok => {
                        named.extend(copied_uid(outcome, uid));
                        let copy = named
                            .first()
                            .copied()
                            .flatten()
                            .filter(|first| named.iter().all(|n| n.as_ref() == Some(first)));
                        Ok(Sent::Applied(copy.filter(|copy| !known.includes(copy.uidvalidity, copy.uid))))
                    }
                    Status::No | Status::Bad => Ok(Sent::refused(text())),
                    Status::PreAuth | Status::Bye => {
                        Err(SyncError::Protocol(format!("unexpected reply to UID {verb}")))
                    }
                };
            }
            // Untagged EXPUNGE, EXISTS, FETCH and the like that arrive
            // alongside are not about this command; `Response` is also a
            // non-exhaustive enum of imap-proto.
            _ => {}
        }
    }
}

/// What a `COPYUID` response code says of one message's copy.
///
/// Inputs: the outcome of a response, and the UID of the message that was
/// copied. The code has two sets of UIDs as long as each other, in which the
/// messages and their copies stand at the same places. Returns `None` for a
/// response without that code, and `Some(None)` for one that does not say
/// where this message went: it leaves it out, the sets do not match, a number
/// anywhere is 0 or in its set twice, or it cannot be read at all.
fn copied_uid(outcome: &Outcome<'_>, uid: u32) -> Option<Option<CopiedUid>> {
    let Some(ResponseCode::CopyUid(uidvalidity, from, to)) = &outcome.code else {
        // A code that cannot be read is left in the text.
        let text = outcome.information.as_deref().unwrap_or_default();
        return text.get(..8).is_some_and(|start| start.eq_ignore_ascii_case("[COPYUID")).then_some(None);
    };
    let ranges = |set: &[UidSetMember]| -> Vec<std::ops::RangeInclusive<u32>> {
        set.iter()
            .map(|member| match member {
                UidSetMember::Uid(uid) => *uid..=*uid,
                UidSetMember::UidRange(range) => range.clone(),
            })
            .collect()
    };
    let (from, to) = (ranges(from), ranges(to));
    let length = |range: &std::ops::RangeInclusive<u32>| u64::from(range.end() - range.start()) + 1;
    let total = |set: &[std::ops::RangeInclusive<u32>]| set.iter().map(length).sum::<u64>();
    let has_each_once = |set: &[std::ops::RangeInclusive<u32>]| {
        let mut sorted: Vec<_> = set.iter().collect();
        sorted.sort_by_key(|range| *range.start());
        sorted.iter().all(|range| *range.start() > 0) && sorted.windows(2).all(|two| two[0].end() < two[1].start())
    };
    if total(&from) != total(&to) || !has_each_once(&from) || !has_each_once(&to) || *uidvalidity == 0 {
        return Some(None);
    }
    let Some(at) = from.iter().position(|range| range.contains(&uid)) else { return Some(None) };
    let mut place = total(&from[..at]) + u64::from(uid - from[at].start());
    for range in &to {
        if place < length(range) {
            return Some(Some(CopiedUid { uidvalidity: *uidvalidity, uid: range.start() + place as u32 }));
        }
        place -= length(range);
    }
    Some(None)
}

/// IMAP names of the flags in a set, space separated.
///
/// Input: the flags. Returns e.g. `\Seen \Flagged`.
pub(crate) fn flag_names(flags: Flags) -> String {
    [
        (Flags::SEEN, "\\Seen"),
        (Flags::FLAGGED, "\\Flagged"),
        (Flags::ANSWERED, "\\Answered"),
        (Flags::DRAFT, "\\Draft"),
        (Flags::DELETED, "\\Deleted"),
        (Flags::FORWARDED, FORWARDED_KEYWORD),
    ]
    .into_iter()
    .filter(|(flag, _)| flags.contains(*flag))
    .map(|(_, name)| name)
    .collect::<Vec<_>>()
    .join(" ")
}

/// Quote a mailbox name for use in a command.
///
/// Input: the name. Returns it as an IMAP quoted string.
fn quote(name: &str) -> String {
    format!("\"{}\"", name.replace('\\', "\\\\").replace('"', "\\\""))
}

/// Run a blocking store call from async code (see `sync::blocking`).
pub(crate) fn blocking<T>(f: impl FnOnce() -> T) -> T {
    tokio::task::block_in_place(f)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flag_names_and_quoting() {
        assert_eq!(flag_names(Flags::SEEN.with(Flags::FLAGGED)), "\\Seen \\Flagged");
        assert_eq!(flag_names(Flags::DELETED), "\\Deleted");
        assert_eq!(quote("Work/\"Big\" deal"), "\"Work/\\\"Big\\\" deal\"");
    }

    /// The copy is the one at the message's place among the copies, and there
    /// is none when that place cannot be told.
    #[test]
    fn copyuid_names_the_copy_at_the_messages_place() {
        let (one, range) = (UidSetMember::Uid, |from, to| UidSetMember::UidRange(from..=to));
        let cases = [
            (1, vec![one(5)], vec![one(42)], Some(42)),
            (1, vec![range(3, 6)], vec![range(42, 45)], Some(44)),
            (1, vec![one(9), range(4, 5)], vec![one(50), one(7), one(60)], Some(60)),
            (1, vec![one(5)], vec![range(42, 43)], None),
            (1, vec![range(5, 6)], vec![one(42)], None),
            (1, vec![one(4)], vec![one(42)], None),
            (1, vec![one(5), range(4, 6)], vec![range(42, 45)], None),
            (1, vec![one(5)], vec![one(0)], None),
            (0, vec![one(5)], vec![one(42)], None),
            (1, vec![range(1, u32::MAX), one(5)], vec![range(1, u32::MAX), one(5)], None),
            (1, vec![range(1, u32::MAX)], vec![range(1, u32::MAX)], Some(5)),
            // A number that is no UID, or is there twice, anywhere in a set.
            (1, vec![one(0), one(5)], vec![one(42), one(43)], None),
            (1, vec![range(0, 5)], vec![range(42, 47)], None),
            (1, vec![one(5), one(6)], vec![one(42), one(0)], None),
            (1, vec![range(5, 6)], vec![range(0, 1)], None),
            (1, vec![one(5), one(6)], vec![one(42), one(42)], None),
            (1, vec![one(6), one(5), one(6)], vec![range(42, 44)], None),
            (1, vec![one(5), range(8, 9), range(9, 10)], vec![range(42, 46)], None),
            (1, vec![range(5, 8)], vec![range(42, 44), one(43)], None),
            (1, vec![one(5), range(7, 9)], vec![one(43), range(40, 42)], Some(43)),
        ];
        for (uidvalidity, from, to, expected) in cases {
            let case = format!("{uidvalidity} {from:?} {to:?}");
            let outcome = Outcome { code: Some(ResponseCode::CopyUid(uidvalidity, from, to)), information: None };
            let expected = expected.map(|uid| CopiedUid { uidvalidity, uid });
            assert_eq!(copied_uid(&outcome, 5), Some(expected), "{case}");
        }
        for (code, text, expected) in [
            (None, None, None),
            (Some(ResponseCode::ReadOnly), Some("COPYUID"), None),
            (None, Some("[COPYUID 1 5] done"), Some(None)),
            (None, Some("moved"), None),
        ] {
            assert_eq!(copied_uid(&Outcome { code, information: text.map(Into::into) }, 5), expected, "{text:?}");
        }
    }
}
