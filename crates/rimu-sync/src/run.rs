//! One complete round for an account: send, connect, sync; and the short
//! "deliver" pass that sends mail and applies queued actions without syncing.

use std::collections::HashMap;
use std::future::Future;
use std::sync::{Arc, Mutex, OnceLock};

use rimu_core::Core;
use rimu_store::{Account, AccountId, PassFence, StoreError};

use crate::actions::{flush_fenced, FlushReport};
use crate::connect::{connect_tls, login_with, ImapConnection, ImapServer, ImapStream};
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::drafts::remove_deleted_drafts;
use crate::error::{Result, SyncError};
use crate::smtp::{connect_smtp_with, send_connecting, SendReport, SmtpServer};
use crate::sync::{sync_fenced, unix_now, SyncProgress, SyncReport};

/// What one round did.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct RunReport {
    /// Outbox results.
    pub sent: SendReport,
    /// IMAP results.
    pub sync: SyncReport,
    /// Why due mail could not be sent, when sending stopped (no SMTP server
    /// configured, no connection, login refused, the connection broke). What
    /// was not tried stays queued, `sent` counts what went before, and the
    /// IMAP part ran anyway.
    pub send_error: Option<String>,
}

/// What a delivery pass did: see [`deliver_account`].
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DeliveryReport {
    /// Outbox results.
    pub sent: SendReport,
    /// Queued actions applied on the server or refused by it.
    pub actions: FlushReport,
    /// Why the due mail could not be sent, as in [`RunReport::send_error`];
    /// the queued actions were applied anyway.
    pub send_error: Option<String>,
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
/// callers send each message once. With the lock held no send of this
/// process is under way for the account, so messages still marked as being
/// sent were cut off by a crash: first they are queued again, or parked as
/// possibly delivered when the server may have them
/// ([`rimu_store::Store::recover_interrupted_outgoing`]). Connects only
/// when something is due, and again when the server hangs up after refusing a
/// message while others wait ([`send_connecting`]).
/// When no SMTP server is configured or the connection or login fails,
/// every due message stays queued with the failure recorded on it (its
/// attempt count, time and error, as the outbox shows them); it is tried
/// again on the next round or delivery pass, not at once. What was sent and
/// refused is added to `report`, also before an error. Returns that error.
async fn send_outgoing(
    core: &Core,
    account: &Account,
    credential: &Credential,
    report: &Mutex<SendReport>,
) -> Result<()> {
    let lock = send_lock(account.id);
    let _sending = lock.lock().await;
    let recovered = tokio::task::block_in_place(|| core.store().recover_interrupted_outgoing(account.id))?;
    if recovered > 0 {
        tracing::warn!(account = account.id.0, recovered, "parked messages whose sending was interrupted");
    }
    let server = account.smtp.clone().map(|(host, port)| SmtpServer { host, port });
    let needs_copy = server.as_ref().is_some_and(|server| !server.saves_sent_mail());
    let connect = || async {
        let server = server
            .as_ref()
            .ok_or_else(|| SyncError::Smtp("mail is waiting but no SMTP server is configured".into()))?;
        connect_smtp_with(server, account.login_name(), credential).await
    };
    send_connecting(core, account.id, needs_copy, connect, report).await
}

/// Send an account's due mail, keeping a failure to send as data.
///
/// Inputs: the core, the account and its credential source. An OAuth
/// access token the SMTP server refuses is replaced and sending tried once
/// more ([`with_credential`]). A failure of the server or the connection
/// (no SMTP server configured, no connection, login refused, a broken
/// conversation) is logged and returned as its text next to the counts of
/// what went before it, so the IMAP part of the caller still runs. Returns
/// the counts and that text, or an error only when the local store fails.
async fn send_reporting(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
) -> Result<(SendReport, Option<String>)> {
    let report = Mutex::new(SendReport::default());
    let report_to = &report;
    let sending =
        with_credential(
            credentials,
            |credential| async move { send_outgoing(core, account, &credential, report_to).await },
        );
    let result = sending.await;
    let report = *report.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    match result {
        Ok(()) => Ok((report, None)),
        Err(e @ SyncError::Core(_)) => Err(e),
        Err(
            e @ (SyncError::Io(_)
            | SyncError::Tls(_)
            | SyncError::Connect { .. }
            | SyncError::Login(_)
            | SyncError::Imap(_)
            | SyncError::Timeout { .. }
            | SyncError::Smtp(_)
            | SyncError::Protocol(_)),
        ) => {
            tracing::warn!(account = account.id.0, error = %e, ?report, "could not send the rest; it stays in the outbox");
            Ok((report, Some(e.to_string())))
        }
    }
}

/// Open a TLS connection to an IMAP server: how rounds and delivery passes
/// reach the server outside tests.
///
/// Input: the server. Returns the connection, as [`connect_tls`].
async fn connect_imap(
    server: ImapServer,
) -> Result<ImapConnection<tokio_rustls::client::TlsStream<tokio::net::TcpStream>>> {
    connect_tls(&server).await
}

/// Send an account's due mail and apply its due actions on the server,
/// without syncing any mailbox.
///
/// This is what keeps sending and archiving prompt while a long sync round
/// is running: a round sends and applies actions only when it starts. Mail
/// goes first. IMAP is contacted only when actions are due. Inputs: the
/// core, the account and its credential source. Returns what was done. A
/// failure to send does not stop the actions: it is in
/// [`DeliveryReport::send_error`] and the mail stays queued. An OAuth access
/// token a server refuses is replaced and that part run once more
/// ([`with_credential`]).
pub async fn deliver_account(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
) -> Result<DeliveryReport> {
    deliver_over(core, account, credentials, &connect_imap).await
}

/// [`deliver_account`] with the way to reach the IMAP server passed in.
///
/// Inputs: as [`deliver_account`], plus the function that opens a connection
/// to the IMAP server (tests use plain TCP). Returns what was done.
async fn deliver_over<S, C, F>(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    connect: &C,
) -> Result<DeliveryReport>
where
    S: ImapStream,
    C: Fn(ImapServer) -> F,
    F: Future<Output = Result<ImapConnection<S>>>,
{
    let (sent, send_error) = send_reporting(core, account, credentials).await?;
    // A mark that waited for its message to arrive somewhere may go now.
    let (undone, due) = tokio::task::block_in_place(|| {
        core.store().queue_waiting_marks(account.id, unix_now())?;
        let undone = core.store().settle_undone_actions(account.id)?;
        Ok::<_, StoreError>((undone, core.store().due_actions(account.id, unix_now())?))
    })?;
    // A sent or discarded draft's copy on the server goes now, not at the next round.
    let drafts_gone = tokio::task::block_in_place(|| core.store().draft_tombstones(account.id))?;
    let mut actions = if due.is_empty() && drafts_gone.is_empty() {
        FlushReport::default()
    } else {
        with_credential(credentials, |credential| async move { flush_once(core, account, &credential, connect).await })
            .await?
    };
    actions.rejected += undone.given_up;
    Ok(DeliveryReport { sent, actions, send_error })
}

/// One attempt at applying an account's due actions with a given credential.
///
/// Inputs: the core, the account, the credential and the function that
/// opens a connection to the IMAP server. The account is checked to be the one
/// the caller read (same id and address) before anything is sent for it
/// ([`account_fence`]). Returns what the flush did, or an error when no
/// IMAP server is configured, the connection fails or the account was removed.
async fn flush_once<S, C, F>(
    core: &Core,
    account: &Account,
    credential: &Credential,
    connect: &C,
) -> Result<FlushReport>
where
    S: ImapStream,
    C: Fn(ImapServer) -> F,
    F: Future<Output = Result<ImapConnection<S>>>,
{
    let fence = account_fence(core, account)?;
    let connection = connect(ImapServer::of(account)?).await?;
    let mut session = login_with(connection, account.login_name(), credential).await?;
    let flushed = flush_fenced(core, &fence, &mut session, unix_now()).await?;
    // Drafts are read by account id: not once the id may be another account's.
    // A failure here loses nothing either: the next round removes them.
    if core.store().fence_broken(&fence).is_none() {
        if let Err(e) = remove_deleted_drafts(core, account.id, &mut session).await {
            tracing::warn!(account = account.id.0, error = %e, "could not remove sent drafts; they wait for a sync");
        }
    }
    // A failed LOGOUT loses nothing: the actions are already applied.
    let _ = session.logout().await;
    Ok(flushed)
}

/// Take a fence on the account a caller holds, for a pass that starts now.
///
/// Inputs: the core and the account as the caller read it. A caller (the
/// app's sync loop) may hold an account that was removed since, whose id a
/// newly added account has now: the address tells them apart. Returns the
/// fence ([`rimu_store::Store::fence_account`]), or
/// [`rimu_store::StoreError::NotFound`] when the account is gone.
pub(crate) fn account_fence(core: &Core, account: &Account) -> Result<PassFence> {
    Ok(tokio::task::block_in_place(|| core.store().fence_account(account.id, Some(&account.email)))?)
}

/// Send an account's due mail, then sync it over a fresh IMAP connection.
///
/// Inputs: the core, the account (with its servers configured) and its
/// password. Outgoing mail goes first, because it is what the user is waiting
/// for; a failure to send does not stop the sync (it is in
/// [`RunReport::send_error`] and the mail stays queued). Indexing is left to
/// the caller. Returns the combined report, or an error when the IMAP
/// server is missing or its connection fails.
pub async fn run_account(core: &Core, account: &Account, password: &str) -> Result<RunReport> {
    run_account_with(core, account, &Credential::Password(password.to_string()), &|_| {}).await
}

/// Like [`run_account`], reporting download progress as it goes.
///
/// Inputs: as for [`run_account`], with a credential source in place of the
/// password (so an OAuth token can be refreshed first), plus a callback called after every batch
/// of downloaded messages; see [`crate::sync_account_with`]. An OAuth access
/// token a server refuses is replaced and the round run once more
/// ([`with_credential`]), for sending and for syncing each.
pub async fn run_account_with(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    on_progress: &(dyn Fn(&SyncProgress) + Send + Sync),
) -> Result<RunReport> {
    run_over(core, account, credentials, on_progress, &connect_imap).await
}

/// [`run_account_with`] with the way to reach the IMAP server passed in.
///
/// Inputs: as [`run_account_with`], plus the function that opens a connection
/// to the IMAP server (tests use plain TCP). Returns the combined report.
async fn run_over<S, C, F>(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    on_progress: &(dyn Fn(&SyncProgress) + Send + Sync),
    connect: &C,
) -> Result<RunReport>
where
    S: ImapStream,
    C: Fn(ImapServer) -> F,
    F: Future<Output = Result<ImapConnection<S>>>,
{
    let (sent, send_error) = send_reporting(core, account, credentials).await?;
    let sync = with_credential(credentials, |credential| async move {
        sync_once(core, account, &credential, on_progress, connect).await
    })
    .await?;
    Ok(RunReport { sent, sync, send_error })
}

/// One attempt at syncing an account with a given credential.
///
/// Inputs: the core, the account, the credential, the progress callback and
/// the function that opens a connection to the IMAP server. The pass is fenced
/// on the account the caller read ([`account_fence`]). Returns what the
/// sync did, or an error when no IMAP server is configured, the connection
/// fails or the account was removed.
async fn sync_once<S, C, F>(
    core: &Core,
    account: &Account,
    credential: &Credential,
    on_progress: &(dyn Fn(&SyncProgress) + Send + Sync),
    connect: &C,
) -> Result<SyncReport>
where
    S: ImapStream,
    C: Fn(ImapServer) -> F,
    F: Future<Output = Result<ImapConnection<S>>>,
{
    let fence = account_fence(core, account)?;
    let connection = connect(ImapServer::of(account)?).await?;
    let mut session = login_with(connection, account.login_name(), credential).await?;
    let report = sync_fenced(core, &fence, &mut session, on_progress).await?;
    // A failed LOGOUT loses nothing: the sync is already stored.
    let _ = session.logout().await;
    Ok(report)
}

/// The scripted IMAP server of the integration tests, for the tests below.
#[cfg(test)]
#[path = "../tests/fake_imap/mod.rs"]
mod fake_imap;

/// Its TLS side: a front that asks for STARTTLS first.
#[cfg(test)]
#[path = "../tests/fake_tls/mod.rs"]
mod fake_tls;

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;
    use std::time::Duration;

    use rimu_core::Draft;
    use rimu_model::Address;
    use rimu_store::{Flags, ImapSecurity, OutboxState};

    use super::fake_imap::{self, FakeMailbox, FakeMessage, Mailboxes};
    use super::*;
    use crate::connect::connect_trusting;
    use crate::error::ConnectProblem;

    /// Password the fake IMAP server accepts.
    const PASSWORD: &str = "test-password";

    /// A message as the fake server holds it.
    fn message(id: &str, subject: &str) -> FakeMessage {
        let raw = format!(
            "Message-ID: <{id}>\r\nFrom: Anna <anna@example.com>\r\nSubject: {subject}\r\n\
             Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nHello.\r\n"
        );
        FakeMessage { flags: String::new(), raw: raw.into_bytes(), gmail_id: None }
    }

    /// Open a plain TCP connection: the fake server speaks no TLS.
    ///
    /// Input: the server address. Returns the connection.
    async fn connect_plain(server: ImapServer) -> Result<ImapConnection<tokio::net::TcpStream>> {
        Ok(ImapConnection::new(tokio::net::TcpStream::connect((server.host.as_str(), server.port)).await?))
    }

    /// A local port nothing listens on, so SMTP connections to it are refused.
    async fn refusing_port() -> u16 {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        listener.local_addr().unwrap().port()
    }

    /// A core whose account has the fake IMAP server (inbox: "First") and an
    /// SMTP server that refuses connections, after one round has downloaded
    /// the inbox. Then a second message arrives, "First" is marked read
    /// locally and a message is queued to be sent.
    async fn queued_with_broken_smtp() -> (tempfile::TempDir, Core, Account, Mailboxes) {
        let mut inbox = FakeMailbox { uidvalidity: 1, ..Default::default() };
        inbox.messages.insert(1, message("1@x", "First"));
        let state: Mailboxes = Arc::new(Mutex::new(BTreeMap::from([("INBOX".to_string(), inbox)])));
        let imap = fake_imap::start(state.clone(), PASSWORD).await;
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let id = core.store().add_account("me@example.com", "Me").unwrap();
        core.store().set_imap_server(id, "127.0.0.1", imap.port()).unwrap();
        core.store().set_smtp_server(id, "127.0.0.1", refusing_port().await).unwrap();
        let account = core.store().account(id).unwrap();
        let password = Credential::Password(PASSWORD.into());
        run_over(&core, &account, &password, &|_| {}, &connect_plain).await.unwrap();

        state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(2, message("2@x", "Second"));
        let inbox = core.store().mailboxes(id).unwrap()[0].id;
        let first = core.store().list_mailbox(inbox, 0, 10).unwrap()[0].doc_id;
        core.store().enqueue_set_flags(inbox, first, Flags::SEEN, Flags::default(), 0, 0).unwrap();
        let draft = Draft {
            account: id,
            from: None,
            to: vec![Address { name: None, email: Some("anna@example.com".into()) }],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Waiting".into(),
            markdown: "Hello.".into(),
            in_reply_to: None,
            forward_of: None,
            quoted: None,
            attachments: Vec::new(),
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        };
        core.send(&draft, Duration::ZERO).unwrap();
        (dir, core, account, state)
    }

    /// Check that the queued message is still waiting with the SMTP failure on it.
    fn assert_still_queued_with_the_error(core: &Core, account: &Account) {
        let outbox = core.store().outbox(account.id).unwrap();
        assert_eq!(outbox.len(), 1);
        assert_eq!((outbox[0].state, outbox[0].attempts), (OutboxState::Queued, 1));
        assert!(
            outbox[0].last_error.as_deref().is_some_and(|e| e.starts_with("network error: ")),
            "{:?}",
            outbox[0].last_error
        );
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_round_syncs_and_applies_actions_although_sending_fails() {
        let (_dir, core, account, state) = queued_with_broken_smtp().await;
        let password = Credential::Password(PASSWORD.into());
        let report = run_over(&core, &account, &password, &|_| {}, &connect_plain).await.unwrap();

        assert!(report.send_error.as_deref().is_some_and(|e| e.starts_with("network error: ")), "{report:?}");
        assert_eq!(report.sent, SendReport::default());
        assert_eq!((report.sync.downloaded, report.sync.actions_applied), (1, 1), "{report:?}");
        assert_eq!(state.lock().unwrap()["INBOX"].messages[&1].flags, "\\Seen");
        assert_still_queued_with_the_error(&core, &account);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_delivery_pass_applies_actions_although_sending_fails() {
        let (_dir, core, account, state) = queued_with_broken_smtp().await;
        let password = Credential::Password(PASSWORD.into());
        let report = deliver_over(&core, &account, &password, &connect_plain).await.unwrap();

        assert!(report.send_error.as_deref().is_some_and(|e| e.starts_with("network error: ")), "{report:?}");
        assert_eq!(report.actions, FlushReport { applied: 1, rejected: 0 });
        assert_eq!(state.lock().unwrap()["INBOX"].messages[&1].flags, "\\Seen");
        assert_still_queued_with_the_error(&core, &account);
    }

    /// An undo that no name of a copy came for before the app quit is given up
    /// by the delivery pass, and told in its report.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_delivery_pass_tells_of_an_undo_that_is_given_up() {
        let (_dir, core, account, _state) = queued_with_broken_smtp().await;
        let store = core.store();
        let inbox = store.mailboxes(account.id).unwrap()[0].id;
        let archive = store.upsert_mailbox(account.id, "Archive", None).unwrap();
        let note = store.list_mailbox(inbox, 0, 1).unwrap()[0].doc_id;
        let moved = store.enqueue_move(inbox, note, archive, 0, 0).unwrap();
        assert!(store.claim_action(moved).unwrap() && store.undo_action(moved).unwrap());
        store.complete_action(moved, None).unwrap();
        let password = Credential::Password(PASSWORD.into());
        let report = deliver_over(&core, &account, &password, &connect_plain).await.unwrap();
        assert_eq!(report.actions.rejected, 1);
    }

    /// A draft that was sent or discarded leaves the server's Drafts mailbox
    /// in the delivery pass, and its copy stored here goes with it: nothing
    /// waits for the next round.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_delivery_pass_removes_a_sent_drafts_server_copy() {
        let mut inbox = FakeMailbox { uidvalidity: 1, ..Default::default() };
        inbox.messages.insert(1, message("1@x", "First"));
        let drafts = FakeMailbox { attributes: "\\Drafts".into(), uidvalidity: 1, ..Default::default() };
        let state: Mailboxes =
            Arc::new(Mutex::new(BTreeMap::from([("INBOX".to_string(), inbox), ("Drafts".to_string(), drafts)])));
        let imap = fake_imap::start(state.clone(), PASSWORD).await;
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let id = core.store().add_account("me@example.com", "Me").unwrap();
        core.store().set_imap_server(id, "127.0.0.1", imap.port()).unwrap();
        core.store().set_smtp_server(id, "127.0.0.1", refusing_port().await).unwrap();
        let account = core.store().account(id).unwrap();
        let password = Credential::Password(PASSWORD.into());
        let content = rimu_store::DraftContent {
            account: id,
            from: None,
            to: vec!["anna@example.com".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Plan".into(),
            markdown: "Hello.".into(),
            in_reply_to: None,
            quoted: None,
            attachments: Vec::new(),
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        };
        let draft = core.store().save_draft(None, &content, 100).unwrap();
        // One round uploads the draft and downloads its copy.
        let round = run_over(&core, &account, &password, &|_| {}, &connect_plain).await.unwrap();
        assert_eq!(round.sync.drafts_uploaded, 1, "{round:?}");
        let drafts_box = core.store().mailboxes(id).unwrap().into_iter().find(|m| m.name == "Drafts").unwrap().id;
        assert_eq!(core.store().mailbox_counts(drafts_box).unwrap().0, 1);
        // A pass with nothing to do does not remove it.
        deliver_over(&core, &account, &password, &connect_plain).await.unwrap();
        assert_eq!(state.lock().unwrap()["Drafts"].messages.len(), 1);

        // Sending deletes the draft and leaves a tombstone, as discarding does.
        assert!(core.store().delete_draft(draft).unwrap());
        let report = deliver_over(&core, &account, &password, &connect_plain).await.unwrap();

        assert_eq!(report, DeliveryReport::default(), "nothing was sent and no action applied");
        assert!(state.lock().unwrap()["Drafts"].messages.is_empty(), "gone from the server");
        assert!(core.store().draft_tombstones(id).unwrap().is_empty());
        assert_eq!(core.store().mailbox_counts(drafts_box).unwrap().0, 0, "and its copy here is forgotten");
    }

    /// A whole round over STARTTLS: only the request for TLS goes in clear,
    /// and queued changes, mail and login go through the encrypted session.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_round_over_starttls_says_nothing_else_in_clear() {
        let mut inbox = FakeMailbox { uidvalidity: 1, ..Default::default() };
        inbox.messages.insert(1, message("1@x", "First"));
        let state: Mailboxes = Arc::new(Mutex::new(BTreeMap::from([("INBOX".to_string(), inbox)])));
        let imap = fake_imap::start(state.clone(), PASSWORD).await;
        let front = fake_tls::start(imap, fake_tls::Manner::Offers).await;
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let id = core.store().add_account("me@example.com", "Me").unwrap();
        core.store().set_secured_imap_server(id, "localhost", front.port, ImapSecurity::StartTls).unwrap();
        let account = core.store().account(id).unwrap();
        let password = Credential::Password(PASSWORD.into());
        let connect = |server: ImapServer| async move { connect_trusting(&server, fake_tls::connector()).await };

        let report = run_over(&core, &account, &password, &|_| {}, &connect).await.unwrap();
        assert_eq!(report.sync.new_messages, 1);
        let inbox = core.store().mailboxes(id).unwrap()[0].id;
        let first = core.store().list_mailbox(inbox, 0, 10).unwrap()[0].doc_id;
        core.store().enqueue_set_flags(inbox, first, Flags::SEEN, Flags::default(), 0, 0).unwrap();
        let delivered = deliver_over(&core, &account, &password, &connect).await.unwrap();
        assert_eq!(delivered.actions.applied, 1);
        assert!(state.lock().unwrap()["INBOX"].messages[&1].flags.contains("\\Seen"));

        let clear = front.clear_lines.lock().unwrap().clone();
        assert_eq!(clear, ["T1 CAPABILITY", "T2 STARTTLS", "T1 CAPABILITY", "T2 STARTTLS"]);

        // Without STARTTLS nothing is synced, whatever certificate would be trusted.
        let front = fake_tls::start(imap, fake_tls::Manner::DoesNotOffer).await;
        core.store().set_secured_imap_server(id, "localhost", front.port, ImapSecurity::StartTls).unwrap();
        let account = core.store().account(id).unwrap();
        let refused = run_over(&core, &account, &password, &|_| {}, &connect).await.unwrap_err();
        assert!(matches!(refused, SyncError::Connect { problem: ConnectProblem::NotSecure, .. }), "{refused:?}");
    }
}
