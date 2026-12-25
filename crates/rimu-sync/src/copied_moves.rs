//! Moves on a server without `MOVE`, and the copies they may leave behind.
//!
//! Such a move is a `UID COPY`, a deletion mark on the original and, where the
//! server can, its `UID EXPUNGE`. It may stop after the COPY: the answer is
//! lost and the user undoes the move, or the server refuses the rest. The copy
//! is noted before it is made ([`rimu_store::Store::note_copied_move`]) and
//! removed after a complete sync if the message is somewhere else too. A copy
//! that cannot be told for certain to be that one stays: a duplicate is better
//! than lost mail.

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{AccountId, Action, CopiedMoveId, ExtraCopy, MailboxId, PassFence, ServerPlace};

use crate::actions::{blocking, copy_command, flush_lock, refusal, store, under_fence, Sent};
use crate::commands::{self, uid_fetch};
use crate::connect::ImapStream;
use crate::error::Result;
use crate::refusals::is_temporary;
use crate::timeout::{self, within};

/// Ask for the place the next message of a mailbox gets.
///
/// Inputs: the session and the mailbox's name. Returns its UIDVALIDITY and
/// UIDNEXT, or `None` when the server refuses or does not say; other errors
/// mean the connection is unusable.
pub(crate) async fn next_place<S: ImapStream>(session: &mut Session<S>, name: &str) -> Result<Option<(u32, u32)>> {
    let asking = within("asking for a mailbox's next UID", timeout::COMMAND, session.status(name, "(UIDNEXT UIDVALIDITY)"));
    Ok(match commands::refusal(asking.await)? {
        Ok(status) => status.uid_validity.zip(status.uid_next),
        Err(reason) => {
            tracing::info!(mailbox = name, reason, "the server does not say a mailbox's next UID");
            None
        }
    })
}

/// What a move by COPY is sent with.
#[derive(Debug, Clone, Copy)]
pub(crate) struct CopyMove<'a> {
    /// The move, claimed already.
    pub(crate) action: &'a Action,
    /// The UID of the message in the selected mailbox.
    pub(crate) uid: u32,
    /// The mailbox it goes to.
    pub(crate) dest: MailboxId,
    /// That mailbox's name, quoted.
    pub(crate) dest_name: &'a str,
    /// Its UIDVALIDITY and UIDNEXT from right before ([`next_place`]).
    pub(crate) next: Option<(u32, u32)>,
    /// Whether the server has UIDPLUS.
    pub(crate) has_uidplus: bool,
}

/// Send a move as a copy and a deletion.
///
/// Inputs: the core, the flush's fence, the session with the message's
/// mailbox selected, and the move. The copy is noted before the COPY is sent.
/// The note goes when the COPY is refused and when the whole move is done; it
/// stays when the connection breaks or the server refuses to delete the
/// original. Returns the outcome as the action's; errors mean the connection
/// is unusable.
pub(crate) async fn copy_and_delete<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    session: &mut Session<S>,
    moved: CopyMove<'_>,
) -> Result<Sent> {
    let CopyMove { action, uid, dest, dest_name, next, has_uidplus } = moved;
    let note = match next {
        Some((uidvalidity, uid_next)) => under_fence(core, fence, || {
            core.store().note_copied_move(action.doc_id, dest, uidvalidity, uid_next).map(Some)
        })?,
        None => None,
    };
    let forget = || match note {
        Some(note) => under_fence(core, fence, || core.store().forget_copied_move(note).map(Some)).map(drop),
        None => Ok(()),
    };
    let copied = copy_command(session, format!("UID COPY {uid} {dest_name}")).await?;
    let Sent::Applied(place) = copied else {
        forget()?;
        return Ok(copied);
    };
    if let Some(note) = note {
        let place = place.map(|place| (place.uidvalidity, place.uid));
        under_fence(core, fence, || core.store().copied_move_made(note, place).map(Some))?;
    }
    // Mark the original deleted, and expunge just that message where UIDPLUS
    // allows it.
    if let Some(reason) = refusal(store(session, uid, "+FLAGS.SILENT (\\Deleted)").await)? {
        return Ok(Sent::Rejected { reason, tried: false });
    }
    if has_uidplus {
        let expunged = session.run_command_and_check_ok(format!("UID EXPUNGE {uid}")).await;
        if let Some(reason) = refusal(expunged)? {
            return Ok(Sent::Rejected { reason, tried: false });
        }
    }
    forget()?;
    Ok(copied)
}

/// Find out which unanswered copies the server never made.
///
/// Inputs: the core, the flush's fence and the session, before anything is
/// sent on it. Where the destination's next UID is still the one from before
/// the COPY, or the mailbox was renumbered, the note is forgotten, so that a
/// copy someone else puts there later is not taken for ours. Returns an error
/// when the connection is unusable or the account was removed.
pub(crate) async fn check_unanswered<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    session: &mut Session<S>,
) -> Result<()> {
    for (note, place) in blocking(|| core.store().unanswered_copied_moves(fence.account()))? {
        let Some((uidvalidity, uid_next)) = next_place(session, &place.name).await? else { continue };
        let may_be_there = uidvalidity == place.uidvalidity && uid_next > place.uid;
        under_fence(core, fence, || {
            let store = core.store();
            let recorded =
                if may_be_there { store.copied_move_made(note, None) } else { store.forget_copied_move(note) };
            recorded.map(Some)
        })?;
    }
    Ok(())
}

/// Remove the copies that moves left behind, after a complete sync.
///
/// Inputs: the core, the pass's fence, the session, the account, the newest
/// note from before the pass and whether the server has UIDPLUS (without it
/// the copy is only marked deleted, as the original of a move is). No action
/// is sent meanwhile. A copy is removed only when the server shows it and the
/// other one now, neither marked deleted, with the same size and date. When
/// that is not so, or the server refuses for good, the copy stays and the note
/// goes. Returns how many were removed; errors mean the connection is
/// unusable or the account was removed.
pub(crate) async fn remove_extra<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    session: &mut Session<S>,
    account: AccountId,
    up_to: CopiedMoveId,
) -> Result<usize> {
    let lock = flush_lock(account);
    let _flushing = lock.lock().await;
    let copies = under_fence(core, fence, || core.store().extra_copies(account, up_to).map(Some))?.unwrap_or_default();
    if copies.is_empty() {
        return Ok(0);
    }
    let asking = within("asking for capabilities", timeout::COMMAND, commands::capabilities(session)).await;
    let has_uidplus = commands::refusal(asking)?.is_ok_and(|capabilities| capabilities.contains("UIDPLUS"));
    let mut removed = 0;
    for copy in copies {
        let removing = within("removing an extra copy", timeout::COMMAND, remove(session, &copy, has_uidplus)).await?;
        match removing {
            Ok(true) => {
                under_fence(core, fence, || core.store().extra_copy_removed(&copy).map(Some))?;
                removed += 1;
                tracing::info!(mailbox = copy.extra.name, uid = copy.extra.uid, "removed the copy an undone move left");
            }
            Err(reason) if is_temporary(&reason) => {
                tracing::info!(mailbox = copy.extra.name, reason, "an extra copy waits for the next sync");
            }
            Ok(false) | Err(_) => {
                tracing::info!(mailbox = copy.extra.name, uid = copy.extra.uid, ?removing, "an extra copy stays");
                under_fence(core, fence, || core.store().forget_copied_move(copy.id).map(Some))?;
            }
        }
    }
    Ok(removed)
}

/// Remove one extra copy, if the server still shows both.
///
/// Inputs: the session, the copy and whether the server has UIDPLUS. Returns
/// whether it was removed (a refused EXPUNGE leaves it marked deleted, which
/// counts), or the server's reason for refusing; errors mean the connection
/// is unusable.
async fn remove<S: ImapStream>(
    session: &mut Session<S>,
    copy: &ExtraCopy,
    has_uidplus: bool,
) -> Result<std::result::Result<bool, String>> {
    let mut looks = Vec::new();
    // The extra copy last: its mailbox stays open for the removal.
    for place in [&copy.other, &copy.extra] {
        match look(session, place).await? {
            Ok(Some(look)) => looks.push(look),
            Ok(None) => return Ok(Ok(false)),
            Err(reason) => return Ok(Err(reason)),
        }
    }
    if looks[0] != looks[1] {
        return Ok(Ok(false));
    }
    let uid = copy.extra.uid;
    if let Some(reason) = refusal(store(session, uid, "+FLAGS.SILENT (\\Deleted)").await)? {
        return Ok(Err(reason));
    }
    if has_uidplus {
        if let Some(reason) = refusal(session.run_command_and_check_ok(format!("UID EXPUNGE {uid}")).await)? {
            tracing::info!(reason, "an extra copy is only marked deleted");
        }
    }
    Ok(Ok(true))
}

/// Look at a copy on the server.
///
/// Inputs: the session (the copy's mailbox is selected and stays so) and the
/// place. Returns the message's size and date; `None` when it is not there,
/// is marked deleted, or the server does not give both; or the reason of a
/// refusal. Errors mean the connection is unusable.
async fn look<S: ImapStream>(
    session: &mut Session<S>,
    place: &ServerPlace,
) -> Result<std::result::Result<Option<(u32, i64)>, String>> {
    let opened = match commands::refusal(session.select(&place.name).await.map_err(Into::into))? {
        Ok(opened) => opened,
        Err(reason) => return Ok(Err(reason)),
    };
    if opened.uid_validity != Some(place.uidvalidity) {
        return Ok(Ok(None));
    }
    let answer = uid_fetch(session, &place.uid.to_string(), "(UID FLAGS RFC822.SIZE INTERNALDATE)").await?;
    if let Some(reason) = answer.refused {
        return Ok(Err(reason));
    }
    let found = answer.fetches.iter().find(|fetched| fetched.uid == Some(place.uid));
    Ok(Ok(found
        .filter(|fetched| !fetched.flags().any(|flag| *flag == async_imap::types::Flag::Deleted))
        .and_then(|fetched| fetched.size.zip(fetched.received))))
}
