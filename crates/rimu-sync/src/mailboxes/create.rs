//! Creating a folder at the top level or inside another one.

use async_imap::Session;
use rimu_core::{Core, CoreError};
use rimu_store::{Account, AccountId, Mailbox, MailboxId};

use super::listing::LiveFolders;
use super::{as_folder_error, open_session};
use crate::commands;
use crate::connect::ImapStream;
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::error::Result;
use crate::timeout::{self, within};

/// Create a folder on an account's server and in the store, at the top
/// level or inside another folder.
///
/// Inputs: the core, the account (with its IMAP server configured), its
/// credential source, the folder to create it in (`None` for the top level)
/// and the new folder's own name as typed. The name is checked against the
/// store before anything is sent ([`Core::plan_create`]): refusals are
/// [`rimu_core::FolderRefusal`] errors. Returns the new mailbox, usable at
/// once as a move destination.
pub async fn create_mailbox_in(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    parent: Option<MailboxId>,
    name: &str,
) -> Result<Mailbox> {
    tokio::task::block_in_place(|| core.plan_create(account.id, parent, name))?;
    with_credential(
        credentials,
        |credential| async move { create_in_once(core, account, &credential, parent, name).await },
    )
    .await
}

/// One attempt of [`create_mailbox_in`] with a given credential.
///
/// Inputs: as [`create_mailbox_in`], with the credential. Returns the new
/// mailbox.
async fn create_in_once(
    core: &Core,
    account: &Account,
    credential: &Credential,
    parent: Option<MailboxId>,
    name: &str,
) -> Result<Mailbox> {
    let mut session = open_session(account, credential).await?;
    let created = create_mailbox_in_on(core, account.id, &mut session, parent, name).await;
    // A failed LOGOUT loses nothing: the folder is already created or refused.
    let _ = session.logout().await;
    created
}

/// [`create_mailbox_in`] over an open session.
///
/// Inputs: the core, the account, an authenticated session, the parent
/// folder (`None` for the top level) and the name as typed. It waits for its
/// turn among the account's folder changes
/// ([`rimu_store::Store::mailbox_admin_turn`]), so the parent's name is the
/// one the change before it left. When the store allows the folder, the
/// server's folders are recorded first (`LiveFolders`): a parent that is gone
/// there is `NotFound`, and its role and separator are the server's. That
/// part runs under the account's folder guard
/// ([`rimu_store::Store::begin_mailbox_admin`]); at the top level it is left
/// out. The full name is the parent's as the server lists it, the hierarchy
/// delimiter and the name in modified UTF-7. The server's `ALREADYEXISTS` is
/// [`rimu_core::FolderRefusal::Exists`], as a name the store knows is.
/// Returns the new mailbox as stored.
pub async fn create_mailbox_in_on<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    parent: Option<MailboxId>,
    name: &str,
) -> Result<Mailbox> {
    let _turn = core.store().mailbox_admin_turn(account).await;
    if let Some(parent) = parent {
        let _guard = core.store().begin_mailbox_admin(account);
        let parent = tokio::task::block_in_place(|| {
            core.plan_create(account, Some(parent), name)?;
            Ok::<_, CoreError>(core.store().mailbox(parent)?)
        })?;
        LiveFolders::refresh(core, account, session, &[&parent]).await?.require(&parent)?;
    }
    let plan = tokio::task::block_in_place(|| core.plan_create(account, parent, name))?;
    let names = [plan.wire_name.as_str()];
    let creating = commands::mailbox_command(session, "CREATE", &names);
    as_folder_error(within("creating a folder", timeout::COMMAND, creating).await)?;
    let id = tokio::task::block_in_place(|| {
        core.store().upsert_listed_mailbox(account, &plan.wire_name, None, plan.delimiter)
    })?;
    Ok(tokio::task::block_in_place(|| core.store().mailbox(id))?)
}
