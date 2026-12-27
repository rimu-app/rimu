//! Moves on a server without `MOVE`, and the copies they may leave behind; and
//! whether the copy an added label made is still there.
//!
//! Such a move is a `UID COPY`, a deletion mark on the original and, where the
//! server can, its `UID EXPUNGE`. Each of them may be refused, or done without
//! an answer. The copy is noted before it is made
//! ([`rimu_store::Store::note_copied_move`]). When the server names it
//! (`COPYUID`), a move sent again goes on after the COPY, and one refused for
//! good has its copy removed, as long as the original is still there. A copy
//! the server did not name is never removed, since nothing tells it from one
//! another client made.

use async_imap::types::Flag;
use async_imap::Session;
use rimu_core::Core;
use rimu_store::{
    AccountId, Action, ActionId, CopiedMove, CopiedMoveId, KnownUids, LabelCopy, MailboxId, PassFence, Refused,
    ServerPlace,
};

use crate::actions::{blocking, copy_command, flush_lock, refusal, store, under_fence, CopiedUid, Opened, Sent};
use crate::commands::{self, uid_fetch, uid_search};
use crate::connect::ImapStream;
use crate::error::{Result, SyncError};
use crate::timeout::{self, within};

/// What a move by COPY is sent with.
#[derive(Debug, Clone, Copy)]
pub(crate) struct CopyMove<'a> {
    /// The move, claimed already.
    pub(crate) action: &'a Action,
    /// The message's mailbox, which is selected.
    pub(crate) opened: Opened,
    /// The message's UID there.
    pub(crate) uid: u32,
    /// The mailbox it goes to.
    pub(crate) dest: MailboxId,
    /// That mailbox's name, quoted.
    pub(crate) dest_name: &'a str,
    /// The UIDs known there before.
    pub(crate) known: KnownUids,
    /// The copy an earlier attempt made ([`copy_still_there`]).
    pub(crate) made: Option<&'a CopiedMove>,
    /// Whether the server has UIDPLUS.
    pub(crate) has_uidplus: bool,
}

/// Find the copy an earlier attempt at a move made.
///
/// Inputs: the core, the flush's fence, the session, the mailbox selected
/// read-write (none any more once the destination was looked into) and the
/// move. A copy that is gone from the server, or
/// marked deleted, is forgotten: the move starts anew then. Returns the copy,
/// `None` without one, or the outcome for the move when the server refused to
/// show it. Errors mean the connection is unusable or the account was removed.
pub(crate) async fn copy_still_there<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    session: &mut Session<S>,
    selected: &mut Option<Opened>,
    action: &Action,
) -> Result<std::result::Result<Option<CopiedMove>, Sent>> {
    let Some(made) = blocking(|| core.store().copy_made_for(action.id))? else { return Ok(Ok(None)) };
    *selected = None;
    match look(session, &made.copy).await? {
        Ok(Found::There) => Ok(Ok(Some(made))),
        Ok(Found::Marked | Found::Gone) => {
            forget(core, fence, Some(made.id))?;
            Ok(Ok(None))
        }
        Err(reason) => Ok(Err(Sent::refused_before(reason))),
    }
}

/// What the mailbox of a label has of a message whose label is to be undone.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum LabelFound {
    /// The copy the label made.
    Own,
    /// Another copy: that one is gone and the label was given again.
    Another,
    /// No copy: the label is off already.
    None,
    /// The server refused to say, for this reason.
    Refused(String),
}

/// Look whether the copy an added label made is still there.
///
/// Inputs: the session (the label's mailbox is selected and stays so) and the
/// copy. Without Gmail's id of the message nobody can tell that the label is
/// off, and it counts as given again. Errors mean the connection is unusable.
pub(crate) async fn label_still_there<S: ImapStream>(session: &mut Session<S>, copy: &LabelCopy) -> Result<LabelFound> {
    match look(session, &copy.place).await? {
        Ok(Found::There | Found::Marked) => return Ok(LabelFound::Own),
        Ok(Found::Gone) => {}
        Err(reason) => return Ok(LabelFound::Refused(reason)),
    }
    let Some(gmail_id) = copy.gmail_id else { return Ok(LabelFound::Another) };
    Ok(match commands::refusal(uid_search(session, &format!("X-GM-MSGID {gmail_id}")).await)? {
        Ok(found) if found.is_empty() => LabelFound::None,
        Ok(_) => LabelFound::Another,
        Err(reason) => LabelFound::Refused(reason),
    })
}

/// Whether an earlier attempt at a move was done, although its copy has no name.
///
/// Inputs: the core, the session with the message's mailbox selected, the move
/// and the message's UID. True when that attempt sent a COPY and the original
/// is gone or marked deleted: copied or moved again, a marked message
/// would give a marked copy. Errors mean the connection is unusable.
pub(crate) async fn was_done<S: ImapStream>(
    core: &Core,
    session: &mut Session<S>,
    action: ActionId,
    uid: u32,
) -> Result<bool> {
    Ok(blocking(|| core.store().was_copied_unnamed(action))?
        && matches!(find(session, uid).await?, Ok(Found::Gone | Found::Marked)))
}

/// Send a move as a copy and a deletion, or what is left of it.
///
/// Inputs: the core, the flush's fence, the session with the message's
/// mailbox selected, and the move. With a copy from an earlier attempt no
/// other one is made; when the original is gone as well, that attempt was
/// done ([`was_done`] tells the same without one). The note of a named copy stays until the move is recorded as done,
/// the other one's when the connection breaks or the server refuses to mark
/// the original. An original that is marked and cannot be expunged is
/// moved all the same, as on a server without UIDPLUS. Returns the outcome as
/// the action's; errors mean the connection is unusable.
pub(crate) async fn copy_and_delete<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    session: &mut Session<S>,
    moved: CopyMove<'_>,
) -> Result<Sent> {
    let CopyMove { action, opened, uid, dest, dest_name, known, made, has_uidplus } = moved;
    let (unnamed, place) = match made {
        Some(made) => {
            let place = CopiedUid { uidvalidity: made.copy.uidvalidity, uid: made.copy.uid };
            match find(session, uid).await? {
                Ok(Found::Gone) => return Ok(Sent::Applied(Some(place))),
                Ok(Found::Marked | Found::There) => {}
                Err(reason) => return Ok(Sent::refused_after_change(reason)),
            }
            (None, Some(place))
        }
        None => {
            let note = under_fence(core, fence, || {
                core.store().note_copied_move(action, uid, opened.uidvalidity, dest).map(Some)
            })?;
            let copied = copy_command(session, "COPY", uid, dest_name, known).await?;
            let Sent::Applied(place) = copied else {
                forget(core, fence, note)?;
                return Ok(copied);
            };
            match (note, place) {
                (Some(note), Some(place)) => {
                    under_fence(core, fence, || {
                        core.store().name_copied_move(note, place.uidvalidity, place.uid).map(Some)
                    })?;
                    (None, Some(place))
                }
                (note, place) => (note, place),
            }
        }
    };
    if let Some(reason) = refusal(store(session, uid, "+FLAGS.SILENT (\\Deleted)").await)? {
        // Sent again, a move whose copy has no name would make another one.
        return Ok(match place {
            Some(_) => Sent::refused_after_change(reason),
            None => Sent::Rejected { reason, refused: Refused::Later },
        });
    }
    if has_uidplus {
        expunge(session, uid).await?;
    }
    forget(core, fence, unnamed)?;
    Ok(Sent::Applied(place))
}

/// Forget a note, if there is one.
///
/// Inputs: the core, the fence and the note. An error means the account was
/// removed or the store failed.
fn forget(core: &Core, fence: &PassFence, note: Option<CopiedMoveId>) -> Result<()> {
    if let Some(note) = note {
        under_fence(core, fence, || core.store().forget_copied_move(note).map(Some))?;
    }
    Ok(())
}

/// Settle what moves left behind, after a sync.
///
/// Inputs: the core, the pass's fence, the session, the account and whether
/// copies that stay are to be told now. No action is sent
/// meanwhile. The copy of a move that was refused for good is removed when
/// the server named it to that move and still has the original, unmarked;
/// without the original the move was done after all, and the copy is the
/// message. What the server refuses is tried again after the next sync.
/// Returns the mailboxes in which a copy stays that nobody can tell to be the
/// move's ([`rimu_store::Store::settle_unnamed_copies`]); errors mean the
/// connection is unusable or the account was removed.
pub(crate) async fn settle<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    session: &mut Session<S>,
    account: AccountId,
    tells: bool,
) -> Result<Vec<MailboxId>> {
    let lock = flush_lock(account);
    let _flushing = lock.lock().await;
    let refused = blocking(|| core.store().copies_of_refused_moves(account))?;
    if !refused.is_empty() {
        let asking = within("asking for capabilities", timeout::COMMAND, commands::capabilities(session)).await;
        let has_uidplus = commands::refusal(asking)?.is_ok_and(|capabilities| capabilities.contains("UIDPLUS"));
        for copied in &refused {
            remove_unwanted(core, fence, session, copied, has_uidplus).await?;
        }
    }
    if !tells {
        return Ok(Vec::new());
    }
    let twice = under_fence(core, fence, || core.store().settle_unnamed_copies(account).map(Some))?;
    Ok(twice.unwrap_or_default())
}

/// Remove the copy of a refused move, if its original is there.
///
/// Inputs: the core, the pass's fence, the session, the copy and whether the
/// server has UIDPLUS (without it the copy is only marked deleted, as the
/// original of a move is). Errors mean the connection is unusable or the
/// account was removed.
async fn remove_unwanted<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    session: &mut Session<S>,
    copied: &CopiedMove,
    has_uidplus: bool,
) -> Result<()> {
    let CopiedMove { id, original, copy } = copied;
    let mut there = look(session, original).await?;
    if there == Ok(Found::There) {
        // Last, so that its mailbox stays open for the removal.
        there = look(session, copy).await?;
    }
    let marked = match there {
        Ok(Found::There) => refusal(store(session, copy.uid, "+FLAGS.SILENT (\\Deleted)").await)?,
        Ok(Found::Marked | Found::Gone) => return forget(core, fence, Some(*id)),
        Err(reason) => Some(reason),
    };
    if let Some(reason) = marked {
        tracing::info!(mailbox = copy.name, reason, "the copy of a refused move waits for the next sync");
        return Ok(());
    }
    if has_uidplus {
        expunge(session, copy.uid).await?;
    }
    tracing::info!(mailbox = copy.name, uid = copy.uid, "removed the copy of a refused move");
    under_fence(core, fence, || core.store().copied_move_removed(copied).map(Some))?;
    Ok(())
}

/// Expunge one message that is marked deleted.
///
/// Inputs: the session with its mailbox selected, on a server with UIDPLUS,
/// and the UID. A refusal is logged: the mark alone hides the message.
/// Errors mean the connection is unusable.
async fn expunge<S: ImapStream>(session: &mut Session<S>, uid: u32) -> Result<()> {
    if let Some(reason) = refusal(session.run_command_and_check_ok(format!("UID EXPUNGE {uid}")).await)? {
        tracing::info!(reason, "a moved message is only marked deleted");
    }
    Ok(())
}

/// What the server has under a UID.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Found {
    /// The message.
    There,
    /// The message, marked deleted.
    Marked,
    /// Nothing, or nothing it can be told by: the mailbox was renumbered.
    Gone,
}

/// Look for the message at a place on the server.
///
/// Inputs: the session (the mailbox is selected and stays so) and the place.
/// Returns what is there, or the reason when the server refused to say.
/// Errors mean the connection is unusable.
async fn look<S: ImapStream>(
    session: &mut Session<S>,
    place: &ServerPlace,
) -> Result<std::result::Result<Found, String>> {
    match commands::refusal(session.select(&place.name).await.map_err(Into::into))? {
        Ok(opened) if opened.uid_validity == Some(place.uidvalidity) => find(session, place.uid).await,
        Ok(opened) if opened.uid_validity.is_none() => Err(SyncError::Protocol(format!(
            // Reads like this when the connection closed during SELECT.
            "no UIDVALIDITY for the mailbox {}",
            place.name
        ))),
        Ok(_) => Ok(Ok(Found::Gone)),
        Err(reason) => Ok(Err(reason)),
    }
}

/// Look for a message in the selected mailbox.
///
/// Inputs: the session and the UID. Returns what is there, or the reason when
/// the server refused to say. Errors mean the connection is unusable.
async fn find<S: ImapStream>(session: &mut Session<S>, uid: u32) -> Result<std::result::Result<Found, String>> {
    let answer = uid_fetch(session, &uid.to_string(), "(UID FLAGS)").await?;
    if let Some(reason) = answer.refused {
        return Ok(Err(reason));
    }
    Ok(Ok(match answer.fetches.iter().find(|fetched| fetched.uid == Some(uid)) {
        Some(fetched) if fetched.flags().any(|flag| *flag == Flag::Deleted) => Found::Marked,
        Some(_) => Found::There,
        None => Found::Gone,
    }))
}
