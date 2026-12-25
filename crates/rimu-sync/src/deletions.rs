//! Deleting mail for good on the server, out of Trash and Spam.
//!
//! Nothing here can be taken back, so a command only ever names UIDs the
//! user confirmed, in a mailbox that `batches.rs` checked to be Trash or
//! Spam under the UIDVALIDITY those UIDs belong to:
//!
//! - The messages are marked `\Deleted` and removed with `UID EXPUNGE`
//!   (UIDPLUS), which leaves alone what someone else marked. A plain EXPUNGE
//!   would not, so without UIDPLUS it is never sent: the messages stay
//!   marked, as those of a move do there. Rimu and most other mail programs
//!   show marked mail as gone, and the server removes it when a client
//!   expunges the mailbox.
//! - A message the server no longer has counts as deleted. So a deletion
//!   whose answer was lost is simply sent again.
//! - When the server refuses the EXPUNGE the marks are taken off again, or
//!   the messages would be brought back here only to vanish at the next sync.
//! - On Gmail a message is one thing with several labels, and deleting it
//!   from Trash takes it from everywhere. The server is asked first about
//!   every other mailbox the message was last seen in; one that is still
//!   there is not deleted.

use std::collections::{BTreeMap, BTreeSet, HashSet};

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{ActionId, MailboxId, OtherCopy, Refused};

use crate::actions::{blocking, refusal, store, Opened, Sent};
use crate::batches::{uid_ranges, Outcome};
use crate::commands::uid_search;
use crate::connect::ImapStream;
use crate::error::{Result, SyncError};

/// Why a Gmail message is not deleted: it is not only in Trash or Spam.
const STILL_ELSEWHERE: &str = "the message is also in another mailbox, and deleting it would remove it there too";

/// Why a deletion waits: the server did not say whether the message is
/// still elsewhere.
const ELSEWHERE_UNKNOWN: &str = "could not check whether the message is also in another mailbox";

/// Set aside the deletions of Gmail messages that are also elsewhere.
///
/// Inputs: the core, the deletions, the session, the mailbox currently
/// selected read-write (forgotten here when another one is opened) and the
/// outcomes (those set aside are added: refused when the message is still in
/// another mailbox, postponed when the server could not say). Returns the
/// deletions that may go on. Usually no message has another copy and no
/// command is sent; one just moved to Trash still has its former copies here
/// until those mailboxes are synced.
pub(crate) async fn sort_out_elsewhere<S: ImapStream>(
    core: &Core,
    ids: Vec<ActionId>,
    session: &mut Session<S>,
    selected: &mut Option<Opened>,
    outcomes: &mut Vec<Outcome>,
) -> Result<Vec<ActionId>> {
    let mut by_mailbox: BTreeMap<MailboxId, Vec<OtherCopy>> = BTreeMap::new();
    for copy in blocking(|| core.store().other_copies(&ids))? {
        by_mailbox.entry(copy.mailbox).or_default().push(copy);
    }
    let (mut present, mut unknown) = (BTreeSet::new(), BTreeSet::new());
    for copies in by_mailbox.values() {
        *selected = None;
        match still_there(session, copies).await? {
            Some(uids) => present.extend(copies.iter().filter(|copy| uids.contains(&copy.uid)).map(|copy| copy.action)),
            None => unknown.extend(copies.iter().map(|copy| copy.action)),
        }
    }
    let (elsewhere, rest): (Vec<ActionId>, Vec<ActionId>) = ids.into_iter().partition(|id| present.contains(id));
    let (unsure, clear): (Vec<ActionId>, Vec<ActionId>) = rest.into_iter().partition(|id| unknown.contains(id));
    if !elsewhere.is_empty() {
        outcomes.push((elsewhere, Sent::refused_unsent(STILL_ELSEWHERE)));
    }
    if !unsure.is_empty() {
        outcomes.push((unsure, Sent::Postponed { reason: ELSEWHERE_UNKNOWN.into(), refused: Refused::Before }));
    }
    Ok(clear)
}

/// Ask the server which copies in one mailbox it still has.
///
/// Inputs: the session and the copies, all in one mailbox, which is opened
/// read-only. Returns the UIDs still there, or `None` when the server did
/// not say: it refused, or numbers the mailbox anew. A broken connection is
/// an error.
async fn still_there<S: ImapStream>(session: &mut Session<S>, copies: &[OtherCopy]) -> Result<Option<HashSet<u32>>> {
    let Some(first) = copies.first() else { return Ok(Some(HashSet::new())) };
    let opened = match session.examine(&first.mailbox_name).await {
        Ok(opened) => opened,
        Err(async_imap::error::Error::No(reason) | async_imap::error::Error::Bad(reason)) => {
            tracing::info!(mailbox = first.mailbox.0, reason, "could not open a mailbox to look for a message");
            return Ok(None);
        }
        // Everything else leaves the connection unusable, as in `refusal`.
        Err(e) => return Err(e.into()),
    };
    if opened.uid_validity.is_none() {
        // As for SELECT: a connection that closed reads as an answer without it.
        return Err(SyncError::Protocol(format!("no UIDVALIDITY for the mailbox {}", first.mailbox_name)));
    }
    if opened.uid_validity != first.uidvalidity {
        return Ok(None);
    }
    let uids: Vec<u32> = copies.iter().map(|copy| copy.uid).collect();
    Ok(found(session, &uids).await?.ok())
}

/// Which of some UIDs the selected mailbox has.
///
/// Inputs: the session and the UIDs. Returns those it has, or the server's
/// reason when it refused to search.
async fn found<S: ImapStream>(
    session: &mut Session<S>,
    uids: &[u32],
) -> Result<std::result::Result<HashSet<u32>, String>> {
    match uid_search(session, &format!("UID {}", uid_ranges(uids))).await {
        Ok(found) => Ok(Ok(found)),
        Err(SyncError::Imap(async_imap::error::Error::No(reason) | async_imap::error::Error::Bad(reason))) => {
            Ok(Err(reason))
        }
        Err(e) => Err(e),
    }
}

/// Delete messages of the selected mailbox for good.
///
/// Inputs: the session, the UIDs, whether the server can expunge by UID, and
/// the claim, which is called right before the first command that changes
/// anything and returns the UIDs that were not undone until then. Returns
/// the outcome for all of them.
pub(crate) async fn delete<S: ImapStream>(
    session: &mut Session<S>,
    uids: &[u32],
    has_uidplus: bool,
    claim: impl FnOnce() -> Result<Vec<u32>>,
) -> Result<Sent> {
    let there = match found(session, uids).await? {
        Ok(there) => there,
        Err(reason) => return Ok(Sent::refused_before(reason)),
    };
    let mut uids = claim()?;
    if uids.is_empty() {
        return Ok(Sent::Gone);
    }
    uids.retain(|uid| there.contains(uid));
    if uids.is_empty() {
        return Ok(Sent::Applied(None));
    }
    let set = uid_ranges(&uids);
    if let Some(reason) = refusal(store(session, &set, "+FLAGS.SILENT (\\Deleted)").await)? {
        // Some may have been marked all the same.
        unmark(session, &set).await?;
        return Ok(Sent::refused(reason));
    }
    if !has_uidplus {
        tracing::info!(messages = uids.len(), "the server has no UIDPLUS: messages marked deleted, not expunged");
        return Ok(Sent::Applied(None));
    }
    let expunged = session.run_command_and_check_ok(format!("UID EXPUNGE {set}")).await;
    if let Some(reason) = refusal(expunged)? {
        if unmark(session, &set).await? {
            return Ok(Sent::refused(reason));
        }
        // Still marked, so gone for every client, like without UIDPLUS.
        tracing::warn!(reason, "the server did not expunge messages and keeps them marked deleted");
    }
    Ok(Sent::Applied(None))
}

/// Take the `\Deleted` marks off messages of the selected mailbox again.
///
/// Inputs: the session and the UID set. Returns whether the server did.
async fn unmark<S: ImapStream>(session: &mut Session<S>, set: &str) -> Result<bool> {
    Ok(refusal(store(session, set, "-FLAGS.SILENT (\\Deleted)").await)?.is_none())
}
