//! Folder management on the server: creating a mailbox (a folder, or a
//! label on Gmail), and creating one inside another, renaming, moving and
//! deleting one ([`create`], [`rename`], [`delete`]). Each opens a short connection
//! of its own; nothing is queued for later. See "Folder management" in
//! `docs/architecture.md`.

mod create;
mod delete;
mod delete_scope;
mod listing;
mod rename;

use async_imap::error::Error as ImapError;
use async_imap::Session;
use rimu_core::{Core, CoreError, FolderRefusal};
use rimu_store::{encode_mailbox_name, Account, AccountId, MailboxId, StoreError};
use tokio_rustls::client::TlsStream;

use crate::connect::{connect_tls, login_with, ImapServer, ImapStream};
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::error::{Result, SyncError};
use crate::timeout::{self, within};

pub use create::{create_mailbox_in, create_mailbox_in_on};
pub use delete::{delete_mailbox, delete_mailbox_on, MailboxDeletion};
pub use rename::{move_mailbox, move_mailbox_on, rename_mailbox, rename_mailbox_on, MailboxRename};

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
    let mut session = open_session(account, credential).await?;
    let created = create_mailbox_on(core, account.id, &mut session, name).await;
    // A failed LOGOUT loses nothing: the mailbox is already created or refused.
    let _ = session.logout().await;
    created
}

/// Open a connection of its own to an account's IMAP server and log in.
///
/// Inputs: the account (with its IMAP server configured) and the
/// credential. Returns the session, or the error of connecting or logging in.
pub(crate) async fn open_session(
    account: &Account,
    credential: &Credential,
) -> Result<Session<TlsStream<tokio::net::TcpStream>>> {
    let connection = connect_tls(&ImapServer::of(account)?).await?;
    login_with(connection, account.login_name(), credential).await
}

/// What a server's NO to a folder command means for the user.
///
/// Input: the text of the NO answer (its response code is part of it when
/// async-imap does not know the code, as for RFC 5530's). Returns the
/// refusal it stands for: `ALREADYEXISTS` is [`FolderRefusal::Exists`],
/// `CANNOT` and `NOPERM` (a folder the server keeps) are
/// [`FolderRefusal::Protected`], `INUSE` is [`FolderRefusal::Busy`];
/// `None` for anything else.
pub(crate) fn folder_refusal(reason: &str) -> Option<FolderRefusal> {
    let upper = reason.to_ascii_uppercase();
    let has = |code: &str| upper.contains(&format!("[{code}]")) || upper.contains(&format!("[{code} "));
    if has("ALREADYEXISTS") {
        Some(FolderRefusal::Exists)
    } else if has("CANNOT") || has("NOPERM") {
        Some(FolderRefusal::Protected)
    } else if has("INUSE") {
        Some(FolderRefusal::Busy)
    } else {
        None
    }
}

/// Whether a server's NO says the mailbox does not exist (RFC 5530's
/// `NONEXISTENT`).
///
/// Input: the text of the NO answer. Returns true when it carries the code.
pub(crate) fn says_nonexistent(reason: &str) -> bool {
    reason.to_ascii_uppercase().contains("[NONEXISTENT]")
}

/// Turn a folder command's refusal into the error the user sees.
///
/// Input: the command's result. A NO that [`folder_refusal`] reads is that
/// refusal, one saying the mailbox does not exist is `NotFound`; anything
/// else is returned unchanged. Returns the result.
pub(crate) fn as_folder_error<T>(result: Result<T>) -> Result<T> {
    match result {
        Err(SyncError::Imap(ImapError::No(reason))) => {
            if let Some(refusal) = folder_refusal(&reason) {
                Err(SyncError::Core(CoreError::Folder(refusal)))
            } else if says_nonexistent(&reason) {
                Err(StoreError::NotFound("mailbox").into())
            } else {
                Err(SyncError::Imap(ImapError::No(reason)))
            }
        }
        other => other,
    }
}

/// Create a mailbox over an open session and record it in the store.
///
/// Inputs: the core, the account, an authenticated session and the name as
/// the user typed it (surrounding spaces are dropped). The store keeps the
/// name the way the server lists it, in modified UTF-7. Waits for its turn
/// among the account's folder changes
/// ([`rimu_store::Store::mailbox_admin_turn`]). Returns the new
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
    let _turn = core.store().mailbox_admin_turn(account).await;
    within("creating a mailbox", timeout::COMMAND, session.create(&wire)).await?;
    Ok(tokio::task::block_in_place(|| core.store().upsert_mailbox(account, &wire, None))?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_servers_refusal_is_read_by_its_response_code() {
        assert_eq!(folder_refusal("[ALREADYEXISTS] Mailbox already exists"), Some(FolderRefusal::Exists));
        assert_eq!(folder_refusal("code: None, info: Some(\"[alreadyexists] exists\")"), Some(FolderRefusal::Exists));
        assert_eq!(folder_refusal("[CANNOT] Special folder"), Some(FolderRefusal::Protected));
        assert_eq!(folder_refusal("[NOPERM] Not allowed"), Some(FolderRefusal::Protected));
        assert_eq!(folder_refusal("[INUSE] Try later"), Some(FolderRefusal::Busy));
        assert_eq!(folder_refusal("[NONEXISTENT] No such mailbox"), None);
        assert_eq!(folder_refusal("Mailbox already exists"), None, "only the code counts");
        assert!(says_nonexistent("[NONEXISTENT] No such mailbox"));
        assert!(!says_nonexistent("[ALREADYEXISTS] x"));
    }
}
