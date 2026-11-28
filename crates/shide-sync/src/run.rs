//! One complete round for an account: send, connect, sync.

use shide_core::Core;
use shide_store::Account;

use crate::connect::{connect_tls, login, ImapServer};
use crate::error::{Result, SyncError};
use crate::smtp::{connect_smtp, send_due, SendReport, SmtpServer};
use crate::sync::{sync_account, unix_now, SyncReport};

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
    let mut report = RunReport::default();
    let due = tokio::task::block_in_place(|| core.store().due_outgoing(account.id, unix_now()))?;
    if !due.is_empty() {
        let (host, port) = account
            .smtp
            .clone()
            .ok_or_else(|| SyncError::Smtp("mail is waiting but no SMTP server is configured".into()))?;
        let server = SmtpServer { host, port };
        let mut client = connect_smtp(&server, &account.email, password).await?;
        report.sent = send_due(core, account.id, &mut client, !server.saves_sent_mail(), unix_now()).await?;
        // A failed QUIT loses nothing: the messages are already accepted.
        let _ = client.quit().await;
    }
    let (host, port) = account.imap.clone().ok_or_else(|| SyncError::Protocol("no IMAP server configured".into()))?;
    let stream = connect_tls(&ImapServer { host, port }).await?;
    let mut session = login(stream, &account.email, password).await?;
    report.sync = sync_account(core, account.id, &mut session).await?;
    // A failed LOGOUT loses nothing: the sync is already stored.
    let _ = session.logout().await;
    Ok(report)
}
