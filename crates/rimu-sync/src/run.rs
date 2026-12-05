//! One complete round for an account: send, connect, sync; and the short
//! "deliver" pass that sends mail and applies queued actions without syncing.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

use rimu_core::Core;
use rimu_store::{Account, AccountId};

use crate::actions::{flush_actions, FlushReport};
use crate::connect::{connect_tls, login_with, ImapServer};
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::error::{Result, SyncError};
use crate::smtp::{connect_smtp_with, send_due, SendReport, SmtpServer};
use crate::sync::{sync_account_with, unix_now, SyncProgress, SyncReport};

/// What one round did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct RunReport {
    /// Outbox results.
    pub sent: SendReport,
    /// IMAP results.
    pub sync: SyncReport,
}

/// What a delivery pass did: see [`deliver_account`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct DeliveryReport {
    /// Outbox results.
    pub sent: SendReport,
    /// Queued actions applied on the server or refused by it.
    pub actions: FlushReport,
}

/// One lock per account for sending, so a round and a delivery pass that
/// overlap never send the same queued message twice.
fn send_lock(account: AccountId) -> Arc<tokio::sync::Mutex<()>> {
    static LOCKS: OnceLock<Mutex<HashMap<i64, Arc<tokio::sync::Mutex<()>>>>> = OnceLock::new();
    let mut locks = LOCKS.get_or_init(Default::default).lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    locks.entry(account.0).or_default().clone()
}

/// Send an account's due outgoing mail over a fresh SMTP connection.
///
/// Inputs: the core, the account and its credential. Holds the account's
/// send lock and reads the outbox only after taking it, so concurrent
/// callers send each message once. Connects only when something is due.
/// Returns the counts, or an error when mail is waiting and no SMTP server
/// is configured or the connection fails.
async fn send_outgoing(core: &Core, account: &Account, credential: &Credential) -> Result<SendReport> {
    let lock = send_lock(account.id);
    let _sending = lock.lock().await;
    let due = tokio::task::block_in_place(|| core.store().due_outgoing(account.id, unix_now()))?;
    if due.is_empty() {
        return Ok(SendReport::default());
    }
    let (host, port) = account
        .smtp
        .clone()
        .ok_or_else(|| SyncError::Smtp("mail is waiting but no SMTP server is configured".into()))?;
    let server = SmtpServer { host, port };
    let mut client = connect_smtp_with(&server, account.login_name(), credential).await?;
    let report = send_due(core, account.id, &mut client, !server.saves_sent_mail(), unix_now()).await?;
    // A failed QUIT loses nothing: the messages are already accepted.
    let _ = client.quit().await;
    Ok(report)
}

/// Send an account's due mail and apply its due actions on the server,
/// without syncing any mailbox.
///
/// This is what keeps sending and archiving prompt while a long sync round
/// is running: a round sends and applies actions only when it starts. Mail
/// goes first. IMAP is contacted only when actions are due. Inputs: the
/// core, the account and its credential source. Returns what was done; an
/// error from sending still lets nothing else be lost (everything stays
/// queued). An OAuth access token a server refuses is replaced and the round
/// run once more ([`with_credential`]).
pub async fn deliver_account(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
) -> Result<DeliveryReport> {
    with_credential(credentials, |credential| async move { deliver_once(core, account, &credential).await }).await
}

/// One attempt of [`deliver_account`] with a given credential.
///
/// Inputs: the core, the account and the credential. Returns what was done.
async fn deliver_once(core: &Core, account: &Account, credential: &Credential) -> Result<DeliveryReport> {
    let mut report = DeliveryReport::default();
    report.sent = send_outgoing(core, account, credential).await?;
    let due = tokio::task::block_in_place(|| core.store().due_actions(account.id, unix_now()))?;
    if !due.is_empty() {
        let (host, port) =
            account.imap.clone().ok_or_else(|| SyncError::Protocol("no IMAP server configured".into()))?;
        let stream = connect_tls(&ImapServer { host, port }).await?;
        let mut session = login_with(stream, account.login_name(), credential).await?;
        report.actions = flush_actions(core, account.id, &mut session, unix_now()).await?;
        // A failed LOGOUT loses nothing: the actions are already applied.
        let _ = session.logout().await;
    }
    Ok(report)
}

/// Send an account's due mail, then sync it over a fresh IMAP connection.
///
/// Inputs: the core, the account (with its servers configured) and its
/// password. Outgoing mail goes first, because it is what the user is waiting
/// for. Indexing is left to the caller. Returns the combined report, or an
/// error when a server is missing or a connection fails.
pub async fn run_account(core: &Core, account: &Account, password: &str) -> Result<RunReport> {
    run_account_with(core, account, &Credential::Password(password.to_string()), &|_| {}).await
}

/// Like [`run_account`], reporting download progress as it goes.
///
/// Inputs: as for [`run_account`], with a credential source in place of the
/// password (so an OAuth token can be refreshed first), plus a callback called after every batch
/// of downloaded messages; see [`crate::sync_account_with`]. An OAuth access
/// token a server refuses is replaced and the round run once more
/// ([`with_credential`]).
pub async fn run_account_with(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    on_progress: &(dyn Fn(&SyncProgress) + Send + Sync),
) -> Result<RunReport> {
    with_credential(credentials, |credential| async move { run_once(core, account, &credential, on_progress).await })
        .await
}

/// One attempt of [`run_account_with`] with a given credential.
///
/// Inputs: the core, the account, the credential and the progress callback.
/// Returns the combined report.
async fn run_once(
    core: &Core,
    account: &Account,
    credential: &Credential,
    on_progress: &(dyn Fn(&SyncProgress) + Send + Sync),
) -> Result<RunReport> {
    let mut report = RunReport::default();
    report.sent = send_outgoing(core, account, credential).await?;
    let (host, port) = account.imap.clone().ok_or_else(|| SyncError::Protocol("no IMAP server configured".into()))?;
    let stream = connect_tls(&ImapServer { host, port }).await?;
    let mut session = login_with(stream, account.login_name(), credential).await?;
    report.sync = sync_account_with(core, account.id, &mut session, on_progress).await?;
    // A failed LOGOUT loses nothing: the sync is already stored.
    let _ = session.logout().await;
    Ok(report)
}
