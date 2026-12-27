//! What a delete would take, looked at right before it: in the store, which
//! another folder change may have changed since the user was asked, and on the
//! server, which may hold folders and mail the store has not seen.

use async_imap::error::Error as ImapError;
use async_imap::Session;
use rimu_core::{Core, DeletePlan};
use rimu_store::{MailboxDeleteSummary, MailboxId};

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
    /// The number of messages in it, when it was counted and the store has fewer.
    more: Option<u32>,
}

/// Ask the server which mailboxes a delete would take, and for mail in them
/// that the store may lack.
///
/// Inputs: the core, the session, the folder with the stored ones below it,
/// the names to delete that hold mail (containers hold none) and the summary
/// the user approved. One question for each name. The mail counts in a folder
/// that was not approved as the mailbox it is now, and in all of them when no
/// mail was approved. Returns every name with what the server says ([`look_into`]).
pub(super) async fn ask_server<'n, S: ImapStream>(
    core: &Core,
    session: &mut Session<S>,
    plan: &DeletePlan,
    holding_mail: &[&'n str],
    approved: &MailboxDeleteSummary,
) -> Result<Vec<OnServer<'n>>> {
    let mut on_server = Vec::with_capacity(holding_mail.len());
    for &name in holding_mail {
        let id = id_of(plan, name);
        let known = id.and_then(|id| approved.folder(id)).and_then(|folder| folder.uidvalidity);
        let copies = tokio::task::block_in_place(|| stored_copies(core, id))?;
        let counts = approved.conversations == 0 || known.is_none();
        let mut found = look_into(session, name, counts.then_some(copies)).await?;
        if !counts && known != Some(found.uidvalidity) {
            found = look_into(session, name, Some(copies)).await?;
        }
        on_server.push(found);
    }
    Ok(on_server)
}

/// Compare what a delete would take now with what the user approved.
///
/// Inputs: the core, the folder with the stored ones below it as planned
/// before and after the server was asked, what [`ask_server`] found, whether
/// the server separates folders by another character than the store did before
/// it was asked, and the summary the user approved. Reads the store only, so
/// it can follow the server's last answer right before the first `DELETE`.
/// Returns what the delete would take, with the mailboxes as they are now,
/// when one of the names is not an approved folder, when there is more in
/// them or another mailbox in the place of one
/// ([`MailboxDeleteSummary::exceeds`]), when a folder no sync had opened has
/// mail, or when with the new separator an approved folder is no longer among
/// them; else `None`.
pub(super) fn not_as_approved(
    core: &Core,
    (before, plan): (&DeletePlan, &DeletePlan),
    on_server: &[OnServer<'_>],
    separator_changed: bool,
    approved: &MailboxDeleteSummary,
) -> Result<Option<MailboxDeleteSummary>> {
    let mut summary = core.store().mailbox_delete_summary(plan.mailbox().id)?;
    let mut differs = false;
    for found in on_server {
        let id = id_of(plan, found.name);
        // Which conversations a message belongs to is not known before it is
        // downloaded, so every one the store lacks counts as one.
        let copies = stored_copies(core, id)?;
        let count = found.more.unwrap_or(0);
        summary.conversations += u64::from(count.saturating_sub(copies));

        let known = id.and_then(|id| approved.folder(id));
        let has_mail = copies > 0 || count > 0;
        differs |= known.is_none_or(|folder| folder.uidvalidity.is_none() && has_mail);
        // A sync that recorded another mailbox since has the later answer.
        let recorded = |plan: &DeletePlan| plan.subtree.iter().find(|m| Some(m.id) == id).map(|m| m.uidvalidity);
        if recorded(before) == recorded(plan) {
            if let Some(folder) = summary.folders.iter_mut().find(|folder| Some(folder.id) == id) {
                folder.uidvalidity = Some(found.uidvalidity);
            }
        }
    }
    differs |= summary.exceeds(approved)
        || (separator_changed && approved.folders.iter().any(|folder| summary.folder(folder.id).is_none()));
    Ok(differs.then_some(summary))
}

/// The stored folder with a server name among those to delete.
///
/// Inputs: the plan and the name. Returns its id, or `None`.
fn id_of(plan: &DeletePlan, name: &str) -> Option<MailboxId> {
    plan.subtree.iter().find(|mailbox| mailbox.name == name).map(|mailbox| mailbox.id)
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
/// Inputs: the session, the mailbox's server name and how many copies of it
/// are stored, `None` to leave its mail uncounted. `STATUS` is enough when the
/// server has no more than those. Otherwise, or when the server refuses
/// `STATUS` or leaves the UIDVALIDITY out, the mailbox is opened read-only,
/// and left again for the Inbox, so it is not open when it is deleted. The
/// messages marked as deleted are left out of the count, as the store does not
/// keep them either. Returns what the server says, or the error when it does
/// not tell: a delete does not go on then.
async fn look_into<'n, S: ImapStream>(
    session: &mut Session<S>,
    name: &'n str,
    copies: Option<u32>,
) -> Result<OnServer<'n>> {
    let has_more = |exists: u32| copies.is_some_and(|copies| exists > copies);
    let asking = session.status(name, "(MESSAGES UIDVALIDITY)");
    match within("counting messages", timeout::COMMAND, asking).await {
        Ok(status) => {
            if let Some(uidvalidity) = status.uid_validity.filter(|_| !has_more(status.exists)) {
                return Ok(OnServer { name, uidvalidity, more: None });
            }
        }
        Err(SyncError::Imap(ImapError::No(_))) => {}
        Err(e) => return Err(e),
    }
    let opened = within("opening a mailbox", timeout::COMMAND, session.examine(name)).await?;
    let more = if has_more(opened.exists) {
        let searching = commands::uid_search(session, "UNDELETED");
        let found = within("listing message ids", timeout::TRANSFER, searching).await?;
        Some(u32::try_from(found.len()).unwrap_or(u32::MAX))
    } else {
        None
    };
    within("opening a mailbox", timeout::COMMAND, session.examine("INBOX")).await?;
    let uidvalidity = opened
        .uid_validity
        .ok_or_else(|| SyncError::Protocol("the server does not give the folder's UIDVALIDITY".into()))?;
    Ok(OnServer { name, uidvalidity, more })
}
