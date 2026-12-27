//! What a delete would take, looked at right before it: in the store, which
//! another folder change may have changed since the user was asked, and on the
//! server, which may hold folders and mail the store has not seen.

use async_imap::error::Error as ImapError;
use async_imap::Session;
use rimu_core::{Core, DeletePlan};
use rimu_store::{Mailbox, MailboxDeleteSummary, MailboxId};

use crate::commands;
use crate::connect::ImapStream;
use crate::error::{Result, SyncError};
use crate::timeout::{self, within};

/// A mailbox to delete as the server has it right before that.
pub(super) struct OnServer<'n> {
    /// Its name as the server lists it.
    name: &'n str,
    /// Which mailbox it is (UIDVALIDITY).
    uidvalidity: u32,
    /// The number of messages in it, when it was counted and is above the
    /// stored copies of this mailbox. The store may have the copies of
    /// another one, which do not count.
    more: Option<u32>,
}

/// Ask the server which mailboxes a delete would take, and for mail in them
/// that the store may lack.
///
/// Inputs: the core, the session, the folder with the stored ones below it,
/// the names to delete that hold mail (containers hold none) and the summary
/// the user approved, and whether this is a further look, during which the
/// store may change again. One question for each name. The mail counts in a
/// folder that was not approved as the mailbox it is now, in all of them when
/// no mail was approved, and in one that the store does not have as the mailbox
/// it is now, or may not by the end of a further look; there no stored copy is
/// taken off. Returns every name with what the server says ([`look_into`]).
pub(super) async fn ask_server<'n, S: ImapStream>(
    core: &Core,
    session: &mut Session<S>,
    plan: &DeletePlan,
    holding_mail: &[&'n str],
    approved: &MailboxDeleteSummary,
    again: bool,
) -> Result<Vec<OnServer<'n>>> {
    let mut on_server = Vec::with_capacity(holding_mail.len());
    for &name in holding_mail {
        let folder = folder_named(plan, name);
        let id = folder.map(|folder| folder.id);
        let stored = folder.and_then(|folder| folder.uidvalidity);
        let known = id.and_then(|id| approved.folder(id)).and_then(|folder| folder.uidvalidity);
        let copies = tokio::task::block_in_place(|| stored_copies(core, id))?;
        let copies_of = |server: u32| {
            if again || stored != Some(server) {
                Some(0)
            } else {
                (approved.conversations == 0 || known != Some(server)).then_some(copies)
            }
        };
        on_server.push(look_into(session, name, copies_of).await?);
    }
    Ok(on_server)
}

/// Whether a mailbox on the server is the one the user approved.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Identity {
    /// It is.
    Approved,
    /// No sync had opened the folder when the user was asked, so nothing in
    /// it was shown: it may go only while it is empty.
    Unseen,
    /// It is another one.
    Other,
    /// The store got another number while the server was asked. That sync's
    /// answer may be older or newer than the one here, so neither counts.
    Unsettled,
}

/// Tell which mailbox a folder is, from the four numbers known of it.
///
/// Inputs: the UIDVALIDITY the user approved, the store's before the server
/// was asked, the server's answer and the store's after it; `None` where a
/// sync has not opened the folder. The store keeps what it had until a sync
/// reads the folder, and a sync writes only over the number it started from.
/// So a store that did not change was there before the server's answer, and
/// the answer counts, whether or not they agree. A store that did change
/// counts only when it agrees with the answer.
fn identify(approved: Option<u32>, before: Option<u32>, server: u32, after: Option<u32>) -> Identity {
    if after != before && after != Some(server) {
        return Identity::Unsettled;
    }
    match approved {
        Some(number) if number == server => Identity::Approved,
        Some(_) => Identity::Other,
        None => Identity::Unseen,
    }
}

/// What came of comparing a delete with its approval.
pub(super) enum Comparison {
    /// It takes what was approved.
    AsApproved,
    /// It does not; this is what it would take.
    Differs(MailboxDeleteSummary),
    /// The store changed while the server was asked ([`Identity::Unsettled`]):
    /// ask it again.
    LookAgain,
}

/// Compare what a delete would take now with what the user approved.
///
/// Inputs: the core, the folder with the stored ones below it as planned
/// before and after the server was asked, what [`ask_server`] found, whether
/// the server separates folders by another character than the store did before
/// it was asked, whether the server may be asked again, and the summary the
/// user approved. Reads the store only, so it can follow the server's last
/// answer right before the first `DELETE`. The delete differs when one of the
/// names is not an approved folder, when there is more in them or another
/// mailbox in the place of one ([`identify`], [`MailboxDeleteSummary::exceeds`]),
/// when a folder no sync had opened has mail, or when with the new separator an
/// approved folder is no longer among them. The conversations are those stored
/// of the mailboxes that are there now, and one for each message counted
/// ([`ask_server`]) beyond the stored ones: several of those can turn out to
/// be one conversation. The summary returned
/// then has the mailboxes the server named, so the next delete passes with it while they
/// stay, also when the store is behind.
pub(super) fn compare(
    core: &Core,
    (before, plan): (&DeletePlan, &DeletePlan),
    on_server: &[OnServer<'_>],
    separator_changed: bool,
    may_look_again: bool,
    approved: &MailboxDeleteSummary,
) -> Result<Comparison> {
    let mut summary = core.store().mailbox_delete_summary(plan.mailbox().id)?;
    let mut differs = false;
    let mut counted_here: Vec<MailboxId> = summary.folders.iter().map(|folder| folder.id).collect();
    let mut only_on_server = 0;
    for found in on_server {
        let id = folder_named(plan, found.name).map(|folder| folder.id);
        // The stored copies of another mailbox say nothing about this one.
        let is_stored = summary.folders.iter().any(|f| Some(f.id) == id && f.uidvalidity == Some(found.uidvalidity));
        let copies = if is_stored { stored_copies(core, id)? } else { 0 };
        if !is_stored {
            counted_here.retain(|folder| Some(*folder) != id);
        }
        // Which conversations a message belongs to is not known before it is
        // downloaded, so every one the store lacks counts as one.
        let count = found.more.unwrap_or(0);
        only_on_server += u64::from(count.saturating_sub(copies));

        let Some(folder) = summary.folders.iter_mut().find(|folder| Some(folder.id) == id) else {
            differs = true;
            continue;
        };
        let stored_before = before.subtree.iter().find(|m| m.id == folder.id).and_then(|m| m.uidvalidity);
        let known = approved.folder(folder.id);
        differs |= known.is_none();
        match identify(
            known.and_then(|folder| folder.uidvalidity),
            stored_before,
            found.uidvalidity,
            folder.uidvalidity,
        ) {
            Identity::Approved => {}
            Identity::Unseen => differs |= copies > 0 || count > 0,
            Identity::Other => differs = true,
            Identity::Unsettled if may_look_again => return Ok(Comparison::LookAgain),
            Identity::Unsettled => differs = true,
        }
        folder.uidvalidity = Some(found.uidvalidity);
    }
    summary.conversations = core.store().conversations_in(&counted_here)? + only_on_server;
    differs |= summary.exceeds(approved)
        || (separator_changed && approved.folders.iter().any(|folder| summary.folder(folder.id).is_none()));
    Ok(if differs { Comparison::Differs(summary) } else { Comparison::AsApproved })
}

/// The stored folder with a server name among those to delete.
///
/// Inputs: the plan and the name. Returns it, or `None`.
fn folder_named<'p>(plan: &'p DeletePlan, name: &str) -> Option<&'p Mailbox> {
    plan.subtree.iter().find(|mailbox| mailbox.name == name)
}

/// How many messages the store has in a folder.
///
/// Inputs: the core and the folder, `None` for one that is not stored.
/// Returns the number of copies, 0 for that one.
fn stored_copies(core: &Core, folder: Option<MailboxId>) -> Result<u32> {
    Ok(folder.map(|id| core.store().mailbox_counts(id)).transpose()?.map_or(0, |(total, _)| total))
}

/// Ask the server which mailbox a name is now, and count what is in it.
///
/// Inputs: the session, the mailbox's server name and what gives the number
/// of stored copies of the mailbox with a UIDVALIDITY, `None` to leave its
/// mail uncounted. `STATUS` is enough when the server has no more than those.
/// Otherwise, or when the server refuses `STATUS` or leaves the UIDVALIDITY
/// out, the mailbox is opened read-only, and left again for the Inbox, so it
/// is not open when it is deleted. The messages marked as deleted are left out
/// of the count, as the store does not keep them either. Returns what the
/// server says, or the error when it does not tell: a delete does not go on
/// then.
async fn look_into<'n, S: ImapStream>(
    session: &mut Session<S>,
    name: &'n str,
    copies_of: impl Fn(u32) -> Option<u32>,
) -> Result<OnServer<'n>> {
    let has_more = |uidvalidity: u32, exists: u32| copies_of(uidvalidity).is_some_and(|copies| exists > copies);
    let asking = session.status(name, "(MESSAGES UIDVALIDITY)");
    match within("counting messages", timeout::COMMAND, asking).await {
        Ok(status) => {
            if let Some(uidvalidity) = status.uid_validity.filter(|number| !has_more(*number, status.exists)) {
                return Ok(OnServer { name, uidvalidity, more: None });
            }
        }
        Err(SyncError::Imap(ImapError::No(_))) => {}
        Err(e) => return Err(e),
    }
    let opened = within("opening a mailbox", timeout::COMMAND, session.examine(name)).await?;
    let uidvalidity = opened
        .uid_validity
        .ok_or_else(|| SyncError::Protocol("the server does not give the folder's UIDVALIDITY".into()))?;
    let more = if has_more(uidvalidity, opened.exists) {
        let searching = commands::uid_search(session, "UNDELETED");
        let found = within("listing message ids", timeout::TRANSFER, searching).await?;
        Some(u32::try_from(found.len()).unwrap_or(u32::MAX))
    } else {
        None
    };
    within("opening a mailbox", timeout::COMMAND, session.examine("INBOX")).await?;
    Ok(OnServer { name, uidvalidity, more })
}

#[cfg(test)]
mod tests {
    use super::{identify, Identity};

    /// Every way the approval, the store before and after, and the server can
    /// agree or not. The server says 2; 1 and 3 are others.
    #[test]
    fn a_mailbox_is_the_approved_one_only_when_no_later_number_can_differ() {
        use Identity::{Approved, Other, Unseen, Unsettled};
        let numbers = [None, Some(1), Some(2), Some(3)];
        for before in numbers {
            for after in numbers {
                // By what was approved: nothing, 1, 2, 3.
                let expected = match (before, after) {
                    // The store is as it was: up to date, behind, or without a number.
                    (None, None) | (Some(1), Some(1)) | (Some(2), Some(2)) | (Some(3), Some(3)) => {
                        [Unseen, Other, Approved, Other]
                    }
                    // A sync brought the number the server gave here too.
                    (None | Some(1) | Some(3), Some(2)) => [Unseen, Other, Approved, Other],
                    // A sync brought another number, or is between two.
                    _ => [Unsettled; 4],
                };
                let found = numbers.map(|approved| identify(approved, before, 2, after));
                assert_eq!(found, expected, "store {before:?}, then {after:?}");
            }
        }
    }
}
