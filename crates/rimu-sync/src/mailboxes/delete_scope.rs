//! What a delete would take, looked at right before it: in the store, which
//! another folder change may have changed since the user was asked, and on the
//! server, which may hold folders and mail the store has not seen.

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{is_below, AccountId, Mailbox, MailboxDeleteSummary};

use crate::commands;
use crate::connect::ImapStream;
use crate::error::Result;
use crate::roles::Listing;
use crate::timeout::{self, within};

/// Compare what a delete would take now with what the user approved.
///
/// Inputs: the core, the account, the session, the folder with the stored
/// ones below it, the server's folders with the hierarchy's delimiter, and
/// the summary the user approved. Called under the account's folder guard,
/// before anything is deleted. Folders at or below the one to delete that
/// only the server knows are stored, so the next question names them and can
/// be approved; one that turns out to be special is the refusal of
/// [`Core::plan_delete`]. Containers (not selectable) hold no mail and are
/// not counted. Mail the store lacks is counted on the server
/// ([`missing_mail`]) in the folders new to the store, and in all of them
/// when no mail was approved. Returns what the delete would take when that
/// is more than was approved, else `None`.
pub(super) async fn more_than_approved<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    subtree: &[Mailbox],
    (listed, delimiter): (&[(String, Listing)], char),
    approved: &MailboxDeleteSummary,
) -> Result<Option<MailboxDeleteSummary>> {
    let target = &subtree[0];
    let holding_mail: Vec<&(String, Listing)> = listed
        .iter()
        .filter(|(name, listing)| {
            listing.selectable && (*name == target.name || is_below(name, &target.name, delimiter))
        })
        .collect();
    let is_new = |name: &str| !subtree.iter().any(|mailbox| mailbox.name == name);
    if holding_mail.iter().any(|(name, _)| is_new(name)) {
        tokio::task::block_in_place(|| -> Result<()> {
            for (name, listing) in holding_mail.iter().filter(|(name, _)| is_new(name)) {
                core.store().upsert_listed_mailbox(account, name, listing.role, listing.delimiter)?;
            }
            core.plan_delete(account, target.id)?;
            Ok(())
        })?;
    }
    let mut summary = tokio::task::block_in_place(|| core.store().mailbox_delete_summary(target.id))?;
    for (name, _) in holding_mail {
        if approved.conversations > 0 && !is_new(name) {
            continue;
        }
        let stored = subtree.iter().find(|mailbox| mailbox.name == *name);
        let copies = match stored {
            Some(mailbox) => tokio::task::block_in_place(|| core.store().mailbox_counts(mailbox.id))?.0,
            None => 0,
        };
        // Which conversations it belongs to is not known before it is
        // downloaded, so every message counts as one.
        summary.conversations += u64::from(missing_mail(session, name, copies).await?);
    }
    Ok(summary.exceeds(approved).then_some(summary))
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
