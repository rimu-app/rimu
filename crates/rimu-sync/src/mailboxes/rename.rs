//! Renaming a folder with everything below it.

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{Account, AccountId, Mailbox, MailboxId};

use super::{as_folder_error, open_session};
use crate::commands;
use crate::connect::ImapStream;
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::error::Result;
use crate::timeout::{self, within};

/// What [`rename_mailbox`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MailboxRename {
    /// The folder as stored under its new name.
    pub mailbox: Mailbox,
    /// Saved searches whose `in:` or `folder:` term was pointed at the new
    /// name.
    pub saved_searches: usize,
}

/// Rename a folder on an account's server and in the store; the folders
/// below it follow.
///
/// Inputs: the core, the account (with its IMAP server configured), its
/// credential source, the folder and its new name as typed (it stays inside
/// the same parent). The rename is checked against the store before
/// anything is sent ([`Core::plan_rename`]): a special folder, one with
/// queued work, an unusable name or one a sibling has are
/// [`rimu_core::FolderRefusal`] errors. Returns the renamed folder and how
/// many saved searches were rewritten.
pub async fn rename_mailbox(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    mailbox: MailboxId,
    name: &str,
) -> Result<MailboxRename> {
    let plan = tokio::task::block_in_place(|| core.plan_rename(account.id, mailbox, name))?;
    if plan.unchanged() {
        return Ok(MailboxRename { mailbox: plan.mailbox, saved_searches: 0 });
    }
    with_credential(
        credentials,
        |credential| async move { rename_once(core, account, &credential, mailbox, name).await },
    )
    .await
}

/// One attempt of [`rename_mailbox`] with a given credential.
///
/// Inputs: as [`rename_mailbox`], with the credential. Returns as it.
async fn rename_once(
    core: &Core,
    account: &Account,
    credential: &Credential,
    mailbox: MailboxId,
    name: &str,
) -> Result<MailboxRename> {
    let mut session = open_session(account, credential).await?;
    let renamed = rename_mailbox_on(core, account.id, &mut session, mailbox, name).await;
    // A failed LOGOUT loses nothing: the folder is already renamed or refused.
    let _ = session.logout().await;
    renamed
}

/// [`rename_mailbox`] over an open session.
///
/// Inputs: the core, the account, an authenticated session, the folder and
/// its new name as typed. The whole change runs under the account's folder
/// guard ([`rimu_store::Store::begin_mailbox_admin`]), so a sync pass whose
/// listing it overlaps neither retires the renamed rows nor brings the old
/// names back. `RENAME` goes to the server with both names in modified
/// UTF-7; servers rename the folders below with it. Once it is answered OK
/// the store renames the folder and the stored folders below it and
/// rewrites the saved searches that name them, in one transaction
/// ([`Core::record_rename`]). A NO with a code the user can act on is a
/// [`rimu_core::FolderRefusal`] (`NONEXISTENT` is `NotFound`), and nothing
/// changes locally. Returns as [`rename_mailbox`].
pub async fn rename_mailbox_on<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    mailbox: MailboxId,
    name: &str,
) -> Result<MailboxRename> {
    let guard = core.store().begin_mailbox_admin(account);
    // Planned under the guard, so the names it compares are the ones a sync
    // pass leaves alone from here on.
    let plan = tokio::task::block_in_place(|| core.plan_rename(account, mailbox, name))?;
    if plan.unchanged() {
        return Ok(MailboxRename { mailbox: plan.mailbox, saved_searches: 0 });
    }
    let names = [plan.mailbox.name.as_str(), plan.new_wire_name.as_str()];
    let renaming = commands::mailbox_command(session, "RENAME", &names);
    as_folder_error(within("renaming a folder", timeout::COMMAND, renaming).await)?;
    let recorded = tokio::task::block_in_place(|| core.record_rename(&plan))?;
    drop(guard);
    tracing::info!(mailboxes = recorded.mailboxes.len(), "folder renamed");
    let mailbox = tokio::task::block_in_place(|| core.store().mailbox(mailbox))?;
    Ok(MailboxRename { mailbox, saved_searches: recorded.saved_searches })
}
