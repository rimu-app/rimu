//! One complete round for an account: send, connect, sync.

use shide_core::Core;
use shide_store::Account;

use crate::connect::{connect_tls, login_with, ImapServer};
use crate::credential::{Credential, CredentialSource};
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
/// of downloaded messages; see [`crate::sync_account_with`].
pub async fn run_account_with(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    on_progress: &(dyn Fn(&SyncProgress) + Send + Sync),
) -> Result<RunReport> {
    let mut report = RunReport::default();
    // Refreshing an OAuth token may block on the network.
    let credential = tokio::task::block_in_place(|| credentials.credential())?;
    let due = tokio::task::block_in_place(|| core.store().due_outgoing(account.id, unix_now()))?;
    if !due.is_empty() {
        let (host, port) = account
            .smtp
            .clone()
            .ok_or_else(|| SyncError::Smtp("mail is waiting but no SMTP server is configured".into()))?;
        let server = SmtpServer { host, port };
        let mut client = connect_smtp_with(&server, account.login_name(), &credential).await?;
        report.sent = send_due(core, account.id, &mut client, !server.saves_sent_mail(), unix_now()).await?;
        // A failed QUIT loses nothing: the messages are already accepted.
        let _ = client.quit().await;
    }
    let (host, port) = account.imap.clone().ok_or_else(|| SyncError::Protocol("no IMAP server configured".into()))?;
    let stream = connect_tls(&ImapServer { host, port }).await?;
    let mut session = login_with(stream, account.login_name(), &credential).await?;
    report.sync = sync_account_with(core, account.id, &mut session, on_progress).await?;
    // A failed LOGOUT loses nothing: the sync is already stored.
    let _ = session.logout().await;
    Ok(report)
}
