//! Deleting a folder with everything below it.

use async_imap::error::Error as ImapError;
use async_imap::Session;
use rimu_core::{Core, CoreError, FolderRefusal};
use rimu_store::{is_below, Account, AccountId, MailboxDeleteSummary, MailboxId};

use super::delete_scope::{count_mail, not_as_approved};
use super::listing::refresh_folders;
use super::{as_folder_error, open_session, says_nonexistent};
use crate::commands;
use crate::connect::ImapStream;
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::error::{Result, SyncError};
use crate::roles::Listing;
use crate::sync::listed_roles;
use crate::timeout::{self, within};

/// What came of [`delete_mailbox`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MailboxDeletion {
    /// The folder and those below it are gone; the ids of the mailboxes
    /// removed from the store.
    Deleted(Vec<MailboxId>),
    /// Nothing was deleted: the delete would take more than was approved, or
    /// other folders because the server separates them differently now.
    /// What it would take now, to ask again with.
    MoreThanApproved(MailboxDeleteSummary),
}

/// Delete a folder and every folder below it, on an account's server and
/// in the store.
///
/// Inputs: the core, the account (with its IMAP server configured), its
/// credential source, the folder and what the user approved to lose with it
/// ([`rimu_store::Store::mailbox_delete_summary`]). Checked against the store
/// before anything is sent ([`Core::plan_delete`]): a special folder, or one
/// with queued work in it or below it, is a [`rimu_core::FolderRefusal`] error.
/// Returns the ids of the mailboxes removed from the store, or what the
/// delete would take when that is more than was approved; nothing is deleted
/// then.
pub async fn delete_mailbox(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    mailbox: MailboxId,
    approved: &MailboxDeleteSummary,
) -> Result<MailboxDeletion> {
    tokio::task::block_in_place(|| core.plan_delete(account.id, mailbox))?;
    with_credential(credentials, |credential| async move {
        delete_once(core, account, &credential, mailbox, approved).await
    })
    .await
}

/// One attempt of [`delete_mailbox`] with a given credential.
///
/// Inputs: as [`delete_mailbox`], with the credential. Returns as it.
async fn delete_once(
    core: &Core,
    account: &Account,
    credential: &Credential,
    mailbox: MailboxId,
    approved: &MailboxDeleteSummary,
) -> Result<MailboxDeletion> {
    let mut session = open_session(account, credential).await?;
    let deleted = delete_mailbox_on(core, account.id, &mut session, mailbox, approved).await;
    // A failed LOGOUT loses nothing: the folders are already deleted or not.
    let _ = session.logout().await;
    deleted
}

/// The order in which folders are deleted on the server: the deepest first.
///
/// Inputs: the names (as the server lists them) and the delimiter. Returns
/// them with every folder after all folders below it.
fn deepest_first(mut names: Vec<String>, delimiter: char) -> Vec<String> {
    names.sort_by(|a, b| {
        let depth = |name: &str| name.matches(delimiter).count();
        depth(b).cmp(&depth(a)).then_with(|| b.cmp(a))
    });
    names
}

/// Refuse to delete a folder that is special by now.
///
/// Inputs: the server's folders as just listed and the names to delete. The
/// roles a sync would give now count ([`listed_roles`]), whatever a sync
/// pass with an older list wrote to the store meanwhile, and any role a
/// container is marked with. Returns [`FolderRefusal::Protected`] when one of
/// the names has a role.
fn check_roles(listed: &[(String, Listing)], names: &[String]) -> Result<()> {
    let by_a_sync = listed_roles(listed);
    let declared = listed.iter().map(|(name, listing)| (name.as_str(), listing.role));
    let special = |(name, role): (&str, Option<_>)| role.is_some() && names.iter().any(|deleted| deleted == name);
    if by_a_sync.into_iter().chain(declared).any(special) {
        return Err(CoreError::Folder(FolderRefusal::Protected).into());
    }
    Ok(())
}

/// [`delete_mailbox`] over an open session.
///
/// Inputs: the core, the account, an authenticated session, the folder and
/// what the user approved to lose with it. It waits for its turn among the
/// account's folder changes ([`rimu_store::Store::mailbox_admin_turn`]) and
/// is planned then. The whole change runs under the account's folder guard
/// ([`rimu_store::Store::begin_mailbox_admin`]), so a sync pass whose
/// listing it overlaps does not bring the folders back. The server's folders
/// are recorded first (`refresh_folders`) and the delete is planned from
/// them, with the server's separator: a folder that is special by now is
/// refused ([`Core::plan_delete`]). After the server's last answer the store
/// is read once more: a folder with queued work by now is refused, and when
/// the delete would not take what was approved (`not_as_approved`), nothing
/// is deleted and what it would take is returned. Containers the store does
/// not keep (listed as not selectable) are deleted too, and every folder below
/// the one asked for is deleted before its parent, the deepest first (`DELETE`
/// leaves the folders below in place, and some servers refuse to delete a
/// folder that has any).
/// A folder the server says does not exist counts as deleted. The stored
/// folders that are gone from the server are then retired as a sync retires
/// them ([`rimu_store::Store::retire_mailboxes`]: copies removed, counters
/// following, rules' targets cleared, messages left for the purge at the end
/// of the next sync pass). When the server refuses one, the ones deleted
/// before stay deleted (and are retired), and the refusal is returned
/// ([`rimu_core::FolderRefusal`] for a code the user can act on). Returns the
/// ids retired, or what the delete would take.
pub async fn delete_mailbox_on<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    mailbox: MailboxId,
    approved: &MailboxDeleteSummary,
) -> Result<MailboxDeletion> {
    let _turn = core.store().mailbox_admin_turn(account).await;
    let guard = core.store().begin_mailbox_admin(account);
    let known = tokio::task::block_in_place(|| core.plan_delete(account, mailbox))?;
    let target = known.mailbox().name.clone();
    let listed = refresh_folders(core, account, session, &target).await?;
    let plan = tokio::task::block_in_place(|| core.plan_delete(account, mailbox))?;
    let below: Vec<String> = listed
        .iter()
        .filter(|(name, _)| is_below(name, &target, plan.delimiter))
        .map(|(name, _)| name.clone())
        .collect();
    let mut order = deepest_first(below, plan.delimiter);
    order.push(target);
    check_roles(&listed, &order)?;
    let holding_mail: Vec<&str> = listed
        .iter()
        .filter(|(name, listing)| listing.selectable && order.contains(name))
        .map(|(name, _)| name.as_str())
        .collect();
    let separator_changed = plan.delimiter != known.delimiter;
    let on_server = as_folder_error(count_mail(core, session, &plan, &holding_mail, approved).await)?;
    // Changes made here while the server answered count too: a rule, or mail
    // that is being moved in. Nothing is awaited from here to the first DELETE.
    let (plan, differs) = tokio::task::block_in_place(|| -> Result<_> {
        let plan = core.plan_delete(account, mailbox)?;
        let differs = not_as_approved(core, &plan, &holding_mail, &on_server, separator_changed, approved)?;
        Ok((plan, differs))
    })?;
    if let Some(now) = differs {
        tracing::info!(folders = now.folders.len(), "not what was approved in the folder; nothing deleted");
        return Ok(MailboxDeletion::MoreThanApproved(now));
    }

    let mut gone: Vec<String> = Vec::with_capacity(order.len());
    let mut failure: Option<SyncError> = None;
    for name in order {
        let names = [name.as_str()];
        let deleting = commands::mailbox_command(session, "DELETE", &names);
        match within("deleting a folder", timeout::COMMAND, deleting).await {
            Ok(()) => gone.push(name),
            Err(SyncError::Imap(ImapError::No(reason))) if says_nonexistent(&reason) => gone.push(name),
            Err(e) => {
                failure = Some(e);
                break;
            }
        }
    }
    // A stored folder the server no longer lists is gone as well.
    let retire: Vec<MailboxId> = plan
        .subtree
        .iter()
        .filter(|m| gone.contains(&m.name) || !listed.iter().any(|(name, _)| *name == m.name))
        .map(|m| m.id)
        .collect();
    let retired = tokio::task::block_in_place(|| core.store().retire_mailboxes(&retire))?;
    drop(guard);
    tracing::info!(deleted = gone.len(), retired = retired.len(), "folder deleted");
    match failure {
        None => Ok(MailboxDeletion::Deleted(retired)),
        Some(e) => as_folder_error(Err(e)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folders_are_deleted_deepest_first() {
        let names = ["A/b", "A/b/c", "A/a", "A/b/c/d", "A/z"].map(String::from).to_vec();
        assert_eq!(deepest_first(names, '/'), ["A/b/c/d", "A/b/c", "A/z", "A/b", "A/a"]);
        let dotted = ["P.x", "P.x.y"].map(String::from).to_vec();
        assert_eq!(deepest_first(dotted, '.'), ["P.x.y", "P.x"]);
    }
}
