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

/// Compare what a delete would take now with what the user approved.
///
/// Inputs: the core, the session, the folder with the stored ones below it,
/// the names to delete that hold mail (containers hold none and are not
/// counted), whether the server separates folders by another character than
/// the store did before it was asked, and the summary the user approved.
/// Called with the server's folders just recorded, before anything is
/// deleted. Mail the store lacks is counted on the server ([`missing_mail`])
/// in the folders that were not approved, and in all of them when no mail
/// was approved. Returns what the delete would take when one of the names is
/// not an approved folder, when there is more in them
/// ([`MailboxDeleteSummary::exceeds`]), or when with the new separator an
/// approved folder is no longer among them; else `None`.
pub(super) async fn not_as_approved<S: ImapStream>(
    core: &Core,
    session: &mut Session<S>,
    plan: &DeletePlan,
    holding_mail: &[&str],
    separator_changed: bool,
    approved: &MailboxDeleteSummary,
) -> Result<Option<MailboxDeleteSummary>> {
    let id_of = |name: &str| plan.subtree.iter().find(|mailbox| mailbox.name == name).map(|mailbox| mailbox.id);
    let is_approved = |id: Option<MailboxId>| id.is_some_and(|id| approved.folders.contains(&id));
    let mut summary = tokio::task::block_in_place(|| core.store().mailbox_delete_summary(plan.mailbox().id))?;
    for name in holding_mail {
        let id = id_of(name);
        if approved.conversations > 0 && is_approved(id) {
            continue;
        }
        let copies = match id {
            Some(id) => tokio::task::block_in_place(|| core.store().mailbox_counts(id))?.0,
            None => 0,
        };
        // Which conversations it belongs to is not known before it is
        // downloaded, so every message counts as one.
        summary.conversations += u64::from(missing_mail(session, name, copies).await?);
    }
    let differs = summary.exceeds(approved)
        || holding_mail.iter().any(|name| !is_approved(id_of(name)))
        || (separator_changed && approved.folders.iter().any(|folder| !summary.folders.contains(folder)));
    Ok(differs.then_some(summary))
}

/// Count the messages of a mailbox the store does not have.
///
/// Inputs: the session, the mailbox's server name and how many copies of it
/// are stored. `STATUS` is enough when the server has no more than those.
/// Otherwise the messages marked as deleted are left out, which the store
/// does not keep either; the mailbox is opened read-only for that and left
/// again for the Inbox, so it is not open when it is deleted. Returns the
/// number, or the error when the server does not tell: a delete does not go
/// on then.
async fn missing_mail<S: ImapStream>(session: &mut Session<S>, name: &str, copies: u32) -> Result<u32> {
    let status = within("counting messages", timeout::COMMAND, session.status(name, "(MESSAGES)")).await?;
    if status.exists <= copies {
        return Ok(0);
    }
    within("opening a mailbox", timeout::COMMAND, session.examine(name)).await?;
    let found = within("listing message ids", timeout::TRANSFER, commands::uid_search(session, "UNDELETED")).await?;
    within("opening a mailbox", timeout::COMMAND, session.examine("INBOX")).await?;
    Ok(u32::try_from(found.len()).unwrap_or(u32::MAX).saturating_sub(copies))
}
