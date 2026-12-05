//! Creating a mailbox (a folder, or a label on Gmail) on the server.

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{encode_mailbox_name, Account, AccountId, MailboxId};

use crate::connect::{connect_tls, login_with, ImapServer, ImapStream};
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::error::{Result, SyncError};
use crate::timeout::{self, within};

/// Create a mailbox on an account's server and in the local store.
///
/// Inputs: the core, the account (with its IMAP server configured), its
/// credential source and the name as the user typed it; a name with the
/// server's hierarchy separator in it ("Clients/Acme") makes a nested
/// mailbox. Returns the new mailbox's id, so it can be used at once (a move
/// or a label queued right after waits for this call to finish anyway). An
/// empty name, or one the server refuses (it exists already, a character it
/// does not allow), is an error and nothing is stored.
pub async fn create_mailbox(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    name: &str,
) -> Result<MailboxId> {
    with_credential(credentials, |credential| async move { create_once(core, account, &credential, name).await }).await
}

/// One attempt of [`create_mailbox`] with a given credential.
///
/// Inputs: the core, the account, the credential and the name. Returns the
/// new mailbox's id.
async fn create_once(core: &Core, account: &Account, credential: &Credential, name: &str) -> Result<MailboxId> {
    let (host, port) = account.imap.clone().ok_or_else(|| SyncError::Protocol("no IMAP server configured".into()))?;
    let stream = connect_tls(&ImapServer { host, port }).await?;
    let mut session = login_with(stream, account.login_name(), credential).await?;
    let created = create_mailbox_on(core, account.id, &mut session, name).await;
    // A failed LOGOUT loses nothing: the mailbox is already created or refused.
    let _ = session.logout().await;
    created
}

/// Create a mailbox over an open session and record it in the store.
///
/// Inputs: the core, the account, an authenticated session and the name as
/// the user typed it (surrounding spaces are dropped). The store keeps the
/// name the way the server lists it, in modified UTF-7. Returns the new
/// mailbox's id; an empty name or a server refusal is an error.
pub async fn create_mailbox_on<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    name: &str,
) -> Result<MailboxId> {
    let name = name.trim();
    if name.is_empty() {
        return Err(SyncError::Protocol("a mailbox needs a name".into()));
    }
    let wire = encode_mailbox_name(name);
    within("creating a mailbox", timeout::COMMAND, session.create(&wire)).await?;
    Ok(tokio::task::block_in_place(|| core.store().upsert_mailbox(account, &wire, None))?)
}
