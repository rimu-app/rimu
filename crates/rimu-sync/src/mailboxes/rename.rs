//! Renaming a folder and moving it to another parent, with everything below
//! it. Both are an IMAP `RENAME` and differ only in how the new full name is
//! planned ([`NameChange`]).

use async_imap::Session;
use rimu_core::{Core, MoveParent, RenamePlan};
use rimu_store::{Account, AccountId, Mailbox, MailboxId};

use super::listing::LiveFolders;
use super::{as_folder_error, open_session};
use crate::commands;
use crate::connect::ImapStream;
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::error::Result;
use crate::timeout::{self, within};

/// What [`rename_mailbox`] or [`move_mailbox`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MailboxRename {
    /// The folder as stored under its new full name.
    pub mailbox: Mailbox,
    /// Saved searches whose `in:`, `folder:` or `label:` term was pointed at
    /// the new name.
    pub saved_searches: usize,
}

/// A change of a folder's full name.
#[derive(Debug, Clone, Copy)]
enum NameChange<'a> {
    /// Another name, as typed, inside the same parent.
    Rename(&'a str),
    /// The same name in another place.
    Move(&'a MoveParent),
}

impl NameChange<'_> {
    /// Work out the new full name from the store.
    ///
    /// Inputs: the core, the account and the folder. Returns the plan, or
    /// the refusal ([`Core::plan_rename`], [`Core::plan_move`]).
    fn plan(self, core: &Core, account: AccountId, mailbox: MailboxId) -> Result<RenamePlan> {
        let plan = tokio::task::block_in_place(|| match self {
            NameChange::Rename(name) => core.plan_rename(account, mailbox, name),
            NameChange::Move(parent) => core.plan_move(account, mailbox, parent),
        });
        Ok(plan?)
    }

    /// The folder the change needs as the new parent.
    ///
    /// Input: the core. Returns the stored folder a move goes into; `None`
    /// for a rename, the top level and a parent given by its name, which
    /// need not be a folder.
    fn parent(self, core: &Core) -> Result<Option<Mailbox>> {
        match self {
            NameChange::Move(MoveParent::Mailbox(id)) => {
                Ok(Some(tokio::task::block_in_place(|| core.store().mailbox(*id))?))
            }
            NameChange::Rename(_) | NameChange::Move(MoveParent::TopLevel | MoveParent::Named(_)) => Ok(None),
        }
    }

    /// What is being done, for a timeout's message.
    ///
    /// Returns a phrase such as "renaming a folder".
    fn doing(self) -> &'static str {
        match self {
            NameChange::Rename(_) => "renaming a folder",
            NameChange::Move(_) => "moving a folder",
        }
    }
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
    change_name(core, account, credentials, mailbox, NameChange::Rename(name)).await
}

/// Move a folder into another one, or to the top level, on an account's
/// server and in the store; the folders below it follow.
///
/// Inputs: the core, the account (with its IMAP server configured), its
/// credential source, the folder and where to move it ([`MoveParent`]; the
/// parent need not be a mailbox of its own). The move is checked against the store before anything is
/// sent ([`Core::plan_move`]): a special folder, one with queued work, a
/// place inside the folder itself or one where its name is taken are
/// [`rimu_core::FolderRefusal`] errors. Nothing is sent for a folder that is
/// there already. Returns the moved folder and how many saved searches were
/// rewritten.
pub async fn move_mailbox(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    mailbox: MailboxId,
    parent: &MoveParent,
) -> Result<MailboxRename> {
    change_name(core, account, credentials, mailbox, NameChange::Move(parent)).await
}

/// [`rename_mailbox`] over an open session.
///
/// Inputs: the core, the account, an authenticated session, the folder and
/// its new name as typed. See `change_name_on` for what is done. Returns
/// as [`rename_mailbox`].
pub async fn rename_mailbox_on<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    mailbox: MailboxId,
    name: &str,
) -> Result<MailboxRename> {
    change_name_on(core, account, session, mailbox, NameChange::Rename(name)).await
}

/// [`move_mailbox`] over an open session.
///
/// Inputs: the core, the account, an authenticated session, the folder and
/// where to move it. See `change_name_on` for what is done. Returns as [`move_mailbox`].
pub async fn move_mailbox_on<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    mailbox: MailboxId,
    parent: &MoveParent,
) -> Result<MailboxRename> {
    change_name_on(core, account, session, mailbox, NameChange::Move(parent)).await
}

/// Rename or move a folder over a connection of its own.
///
/// Inputs: the core, the account, its credential source, the folder and the
/// change. The connection is opened only when the store allows the change
/// and there is something to do. Returns as [`rename_mailbox`].
async fn change_name(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    mailbox: MailboxId,
    change: NameChange<'_>,
) -> Result<MailboxRename> {
    let plan = change.plan(core, account.id, mailbox)?;
    if plan.unchanged() {
        return Ok(MailboxRename { mailbox: plan.mailbox, saved_searches: 0 });
    }
    with_credential(credentials, |credential| async move {
        change_name_once(core, account, &credential, mailbox, change).await
    })
    .await
}

/// One attempt of [`change_name`] with a given credential.
///
/// Inputs: as [`change_name`], with the credential. Returns as it.
async fn change_name_once(
    core: &Core,
    account: &Account,
    credential: &Credential,
    mailbox: MailboxId,
    change: NameChange<'_>,
) -> Result<MailboxRename> {
    let mut session = open_session(account, credential).await?;
    let changed = change_name_on(core, account.id, &mut session, mailbox, change).await;
    // A failed LOGOUT loses nothing: the folder already has its new name or was refused.
    let _ = session.logout().await;
    changed
}

/// Rename or move a folder over an open session.
///
/// Inputs: the core, the account, an authenticated session, the folder and
/// the change. It waits for its turn among the account's folder changes
/// ([`rimu_store::Store::mailbox_admin_turn`]) and is planned then, from the
/// names the change before it left. The whole change runs under the account's
/// folder guard ([`rimu_store::Store::begin_mailbox_admin`]), so a sync pass
/// whose listing it overlaps neither retires the renamed rows nor brings the
/// old names back. A change the store allows is planned again once the
/// server's folders are recorded (`LiveFolders`), so the server's separator
/// and names count. The folder, and the one it moves into, must still be
/// there (`NotFound`; a parent given by its name need not be). A folder that
/// is special by now, or has a folder or a container below it that is, is
/// refused. `RENAME` goes to the server with both full names in modified
/// UTF-7; servers rename the folders below with it. Once it is answered OK
/// the store renames the folder and the stored folders below it and
/// rewrites the saved searches that name them, in one transaction
/// ([`Core::record_rename`]). A NO with a code the user can act on is a
/// [`rimu_core::FolderRefusal`] (`NONEXISTENT` is `NotFound`), and nothing
/// changes locally. Returns as [`rename_mailbox`].
async fn change_name_on<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    mailbox: MailboxId,
    change: NameChange<'_>,
) -> Result<MailboxRename> {
    let _turn = core.store().mailbox_admin_turn(account).await;
    let guard = core.store().begin_mailbox_admin(account);
    // Planned under the guard, so the names it compares are the ones a sync
    // pass leaves alone from here on.
    let known = change.plan(core, account, mailbox)?;
    if known.unchanged() {
        return Ok(MailboxRename { mailbox: known.mailbox, saved_searches: 0 });
    }
    let parent = change.parent(core)?;
    let about: Vec<&Mailbox> = std::iter::once(&known.mailbox).chain(&parent).collect();
    let live = LiveFolders::refresh(core, account, session, &about).await?;
    about.into_iter().try_for_each(|folder| live.require(folder))?;
    let plan = change.plan(core, account, mailbox)?;
    live.check_roles(&live.tree(&plan.mailbox.name, plan.delimiter))?;
    if plan.unchanged() {
        return Ok(MailboxRename { mailbox: plan.mailbox, saved_searches: 0 });
    }
    let names = [plan.mailbox.name.as_str(), plan.new_wire_name.as_str()];
    let renaming = commands::mailbox_command(session, "RENAME", &names);
    as_folder_error(within(change.doing(), timeout::COMMAND, renaming).await)?;
    let recorded = tokio::task::block_in_place(|| core.record_rename(&plan))?;
    drop(guard);
    tracing::info!(mailboxes = recorded.mailboxes.len(), "folder renamed or moved");
    let mailbox = tokio::task::block_in_place(|| core.store().mailbox(mailbox))?;
    Ok(MailboxRename { mailbox, saved_searches: recorded.saved_searches })
}
