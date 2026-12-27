//! What a delete would take, looked at right before it: in the store, which
//! another folder change may have changed since the user was asked, and on the
//! server, which may hold folders and mail the store has not seen.

use async_imap::Session;
use rimu_core::{Core, DeletePlan};
use rimu_store::{MailboxDeleteSummary, MailboxId};

use crate::commands;
use crate::connect::ImapStream;
use crate::error::Result;
use crate::timeout::{self, within};

/// Ask the server for mail in the folders to delete that the store may lack.
///
/// Inputs: the core, the session, the folder with the stored ones below it,
/// the names to delete that hold mail (containers hold none) and the summary
/// the user approved. Looks into the folders that were not approved, and
/// into all of them when no mail was approved. Returns the folders with more
/// mail than the store has, each with its number of messages
/// ([`count_if_more`]).
pub(super) async fn count_mail<'n, S: ImapStream>(
    core: &Core,
    session: &mut Session<S>,
    plan: &DeletePlan,
    holding_mail: &[&'n str],
    approved: &MailboxDeleteSummary,
) -> Result<Vec<(&'n str, u32)>> {
    let mut on_server = Vec::new();
    for name in holding_mail {
        let id = id_of(plan, name);
        if approved.conversations > 0 && is_approved(approved, id) {
            continue;
        }
        let copies = tokio::task::block_in_place(|| stored_copies(core, id))?;
        if let Some(count) = count_if_more(session, name, copies).await? {
            on_server.push((*name, count));
        }
    }
    Ok(on_server)
}

/// Compare what a delete would take now with what the user approved.
///
/// Inputs: the core, the folder with the stored ones below it, the names to
/// delete that hold mail, what [`count_mail`] found in them, whether the
/// server separates folders by another character than the store did before it
/// was asked, and the summary the user approved. Reads the store only, so it
/// can follow the server's last answer right before the first `DELETE`.
/// Returns what the delete would take when one of the names is not an
/// approved folder, when there is more in them
/// ([`MailboxDeleteSummary::exceeds`]), or when with the new separator an
/// approved folder is no longer among them; else `None`.
pub(super) fn not_as_approved(
    core: &Core,
    plan: &DeletePlan,
    holding_mail: &[&str],
    on_server: &[(&str, u32)],
    separator_changed: bool,
    approved: &MailboxDeleteSummary,
) -> Result<Option<MailboxDeleteSummary>> {
    let mut summary = core.store().mailbox_delete_summary(plan.mailbox().id)?;
    for (name, count) in on_server {
        // Which conversations a message belongs to is not known before it is
        // downloaded, so every one the store lacks counts as one.
        let copies = stored_copies(core, id_of(plan, name))?;
        summary.conversations += u64::from(count.saturating_sub(copies));
    }
    let differs = summary.exceeds(approved)
        || holding_mail.iter().any(|name| !is_approved(approved, id_of(plan, name)))
        || (separator_changed && approved.folders.iter().any(|folder| !summary.folders.contains(folder)));
    Ok(differs.then_some(summary))
}

/// The stored folder with a server name among those to delete.
///
/// Inputs: the plan and the name. Returns its id, or `None`.
fn id_of(plan: &DeletePlan, name: &str) -> Option<MailboxId> {
    plan.subtree.iter().find(|mailbox| mailbox.name == name).map(|mailbox| mailbox.id)
}

/// Whether a folder is one the user approved to delete.
///
/// Inputs: the approved summary and the folder, `None` for one that is not
/// stored. Returns false for that one.
fn is_approved(approved: &MailboxDeleteSummary, folder: Option<MailboxId>) -> bool {
    folder.is_some_and(|id| approved.folders.contains(&id))
}

/// How many messages the store has in a folder.
///
/// Inputs: the core and the folder, `None` for one that is not stored.
/// Returns the number of copies, 0 for that one.
fn stored_copies(core: &Core, folder: Option<MailboxId>) -> Result<u32> {
    Ok(folder.map(|id| core.store().mailbox_counts(id)).transpose()?.map_or(0, |(total, _)| total))
}

/// Count a mailbox's messages when the server has more than the store.
///
/// Inputs: the session, the mailbox's server name and how many copies of it
/// are stored. `STATUS` is enough when the server has no more than those.
/// Otherwise the messages marked as deleted are left out, which the store
/// does not keep either; the mailbox is opened read-only for that and left
/// again for the Inbox, so it is not open when it is deleted. Returns the
/// number, `None` when the server has no more, or the error when it does not
/// tell: a delete does not go on then.
async fn count_if_more<S: ImapStream>(session: &mut Session<S>, name: &str, copies: u32) -> Result<Option<u32>> {
    let status = within("counting messages", timeout::COMMAND, session.status(name, "(MESSAGES)")).await?;
    if status.exists <= copies {
        return Ok(None);
    }
    within("opening a mailbox", timeout::COMMAND, session.examine(name)).await?;
    let found = within("listing message ids", timeout::TRANSFER, commands::uid_search(session, "UNDELETED")).await?;
    within("opening a mailbox", timeout::COMMAND, session.examine("INBOX")).await?;
    Ok(Some(u32::try_from(found.len()).unwrap_or(u32::MAX)))
}
