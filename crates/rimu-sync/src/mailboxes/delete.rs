//! Deleting a folder with everything below it.

use async_imap::error::Error as ImapError;
use async_imap::Session;
use rimu_core::Core;
use rimu_store::{Account, AccountId, MailboxDeleteSummary, MailboxId};

use super::delete_scope::{ask_server, compare, Comparison};
use super::listing::LiveFolders;
use super::{as_folder_error, open_session, says_nonexistent};
use crate::commands;
use crate::connect::ImapStream;
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::error::{Result, SyncError};
use crate::timeout::{self, within};

/// How often a delete asks the server what it would take, while syncs keep
/// recording other mailboxes meanwhile. After that the user is asked.
const MAX_LOOKS: u32 = 3;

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

/// [`delete_mailbox`] over an open session.
///
/// Inputs: the core, the account, an authenticated session, the folder and
/// what the user approved to lose with it. It waits for its turn among the
/// account's folder changes ([`rimu_store::Store::mailbox_admin_turn`]) and
/// is planned then. The whole change runs under the account's folder guard
/// ([`rimu_store::Store::begin_mailbox_admin`]), so a sync pass whose
/// listing it overlaps does not bring the folders back. The server's folders
/// are recorded first (`LiveFolders`) and the delete is planned from them,
/// with the server's separator: only what is listed there, and listed below
/// the folder, is deleted there, and a folder that is special by now is
/// refused ([`Core::plan_delete`]). The server is then asked which mailbox
/// each of them is and what is in it (`ask_server`), and after its last answer
/// the store is read once more: a folder with queued work by now is refused,
/// and when the delete would not take what was approved, or another mailbox
/// in the place of an approved one (`compare`), nothing is deleted and what it
/// would take is returned. When a sync recorded another mailbox while the
/// server was asked, it is asked again, at most `MAX_LOOKS` times in all. Containers the store does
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
    let live = LiveFolders::refresh(core, account, session, &[known.mailbox()]).await?;
    let mut before = tokio::task::block_in_place(|| core.plan_delete(account, mailbox))?;
    let tree = live.tree(&target, before.delimiter);
    live.check_roles(&tree)?;
    let holding_mail: Vec<&str> =
        tree.iter().filter(|(_, listing)| listing.selectable).map(|(name, _)| name.as_str()).collect();
    let order = deepest_first(tree.iter().map(|(name, _)| name.clone()).collect(), before.delimiter);
    let separator_changed = before.delimiter != known.delimiter;
    let mut looks = 0;
    let plan = loop {
        looks += 1;
        let asking = ask_server(core, session, &before, &holding_mail, approved, looks > 1);
        let on_server = as_folder_error(asking.await)?;
        // Changes made here while the server answered count too: a rule, or
        // mail that is being moved in. Nothing is awaited from here to the
        // first DELETE.
        let (plan, comparison) = tokio::task::block_in_place(|| -> Result<_> {
            let plan = core.plan_delete(account, mailbox)?;
            let may_look_again = looks < MAX_LOOKS;
            let plans = (&before, &plan);
            let comparison = compare(core, plans, &on_server, separator_changed, may_look_again, approved)?;
            Ok((plan, comparison))
        })?;
        match comparison {
            Comparison::AsApproved => break plan,
            Comparison::Differs(now) => {
                tracing::info!(folders = now.folders.len(), "not what was approved to delete; nothing deleted");
                return Ok(MailboxDeletion::MoreThanApproved(now));
            }
            Comparison::LookAgain => before = plan,
        }
    };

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
    let retire: Vec<MailboxId> =
        plan.subtree.iter().filter(|m| gone.contains(&m.name) || !live.has(&m.name)).map(|m| m.id).collect();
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
