//! Sending the outbox over SMTP.

use mail_send::smtp::message::Parameters;
use mail_send::smtp::AssertReply;
use mail_send::{Credentials, SmtpClient, SmtpClientBuilder};
use rimu_core::{Core, EncryptedForSending, SignedForSending, HIDDEN_SUBJECT};
use std::collections::HashSet;
use std::future::Future;
use std::sync::Mutex;
use std::time::Duration;

use rimu_store::{AccountId, OutboxId, OutboxItem, StoreError};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;

use crate::connect::tls_connector;
use crate::credential::Credential;
use crate::error::{ConnectProblem, Result, SyncError};
use crate::sync::unix_now;
use crate::timeout;
use crate::upload::{write_body, write_end, Upload};

/// Port on which SMTP submission speaks TLS from the first byte.
const IMPLICIT_TLS_PORT: u16 = 465;
/// The name given in EHLO: an address literal, the same on every computer.
/// Servers copy it into the message's Received header, where mail-send's
/// default, the computer's host name, would tell every recipient the name.
const EHLO_NAME: &str = "[127.0.0.1]";

/// How many of the client's time limits the server has to answer the whole
/// message: 10 minutes, the time RFC 5321 (4.5.3.2.6) asks for, as servers
/// check a message before they take it, and giving up early leaves it unknown
/// whether they did.
const REPLY_PATIENCE: u32 = 10;
/// Longest wait for the reply of a server that hung up on an upload.
const LAST_WORDS: Duration = Duration::from_secs(5);
/// Longest wait for the reply of a server that takes no more of an upload and
/// has not hung up: what it said by then is here already.
const ALREADY_SAID: Duration = Duration::from_secs(1);

/// A server's reply to a message.
struct Reply {
    /// Its code, from 200 to 599.
    code: u16,
    /// The whole reply, as mail-send writes it.
    text: String,
}

/// Address of an SMTP submission server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SmtpServer {
    /// Host name, also used to verify the certificate.
    pub host: String,
    /// TCP port: 465 for implicit TLS, otherwise STARTTLS is required.
    pub port: u16,
}

impl SmtpServer {
    /// Whether the connection is encrypted from the first byte.
    ///
    /// The port says it: true on 465; on every other port the connection
    /// starts in clear and STARTTLS is required.
    pub fn starts_with_tls(&self) -> bool {
        self.port == IMPLICIT_TLS_PORT
    }

    /// Whether the server files sent mail in the Sent mailbox itself.
    ///
    /// Gmail (any host under `gmail.com` or `googlemail.com`,
    /// [`rimu_store::is_gmail_host`]) and Microsoft (Outlook.com and
    /// Microsoft 365, by their exact SMTP hosts) do; copying the message
    /// there again would duplicate it. Returns true when no copy must be
    /// uploaded over IMAP.
    pub fn saves_sent_mail(&self) -> bool {
        let host = self.host.trim().to_ascii_lowercase();
        let host = host.strip_suffix('.').unwrap_or(&host);
        rimu_store::is_gmail_host(host) || host == "smtp-mail.outlook.com" || host == "smtp.office365.com"
    }
}

/// What one pass over the outbox did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct SendReport {
    /// Messages the server accepted.
    pub sent: usize,
    /// Messages the server refused for good; they stay in the outbox as failed.
    pub failed: usize,
    /// Messages hit by a temporary error; they will be tried again.
    pub deferred: usize,
}

impl SendReport {
    /// Add the counts of another part of the same pass.
    fn add(&mut self, part: SendReport) {
        self.sent += part.sent;
        self.failed += part.failed;
        self.deferred += part.deferred;
    }
}

/// How one attempt to send ended.
enum Attempt {
    /// The server took the message.
    Sent,
    /// A 5xx reply: trying again will not help.
    Refused(String),
    /// A 4xx reply: try again later.
    Deferred(String),
    /// The connection broke before the end of the message data went out: the
    /// server cannot have it, so it is tried again later.
    Broken(SyncError),
    /// The connection broke (or the reply made no sense) after the whole
    /// message data went out and before the server's final reply: the server
    /// may have taken it, so it is not sent again by itself.
    Uncertain(SyncError),
    /// The entry was taken out of this pass's hands (its account was removed)
    /// before the end of the message went out: the server cannot have it, and
    /// there is nothing to record.
    Withdrawn,
}

/// Whether the connection can carry another message.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Line {
    /// The server is ready for the next one.
    Open,
    /// It hung up, or what it would answer next is unknown.
    Closed,
}

/// What the connection needs after one attempt to send.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Next {
    /// Nothing: the next message can follow.
    Ready,
    /// A RSET, which ends the mail transaction the server refused.
    Reset,
    /// It cannot be used any more.
    Closed,
}

/// Connect to an SMTP server and log in.
///
/// Inputs: the server, the user name and the password. The connection is
/// always encrypted: implicit TLS on port 465, mandatory STARTTLS elsewhere.
/// Returns the client, [`SyncError::Login`] when the credentials are refused,
/// [`SyncError::Connect`] when the connection cannot be opened, or another
/// error when the conversation fails.
pub async fn connect_smtp(
    server: &SmtpServer,
    username: &str,
    password: &str,
) -> Result<SmtpClient<TlsStream<TcpStream>>> {
    connect_smtp_with(server, username, &Credential::Password(password.to_string())).await
}

/// Connect to an SMTP server and log in with a password or an OAuth token.
///
/// Inputs: the server, the user name and the credential (a token uses SASL
/// XOAUTH2). Otherwise as [`connect_smtp`].
pub async fn connect_smtp_with(
    server: &SmtpServer,
    username: &str,
    credential: &Credential,
) -> Result<SmtpClient<TlsStream<TcpStream>>> {
    submission(server, username, credential)?.connect().await.map_err(|e| {
        let failed = |problem: ConnectProblem, detail: String| SyncError::Connect {
            host: server.host.clone(),
            port: server.port,
            problem,
            detail,
        };
        match e {
            // A 4xx reply is trouble of the server's own, not its verdict on the credential.
            mail_send::Error::AuthenticationFailed(reply) if (400..500).contains(&reply.code) => {
                SyncError::Smtp(reply.to_string())
            }
            mail_send::Error::AuthenticationFailed(reply) => SyncError::Login(reply.to_string()),
            mail_send::Error::Io(io) => SyncError::Io(io).while_connecting(&server.host, server.port),
            mail_send::Error::Tls(tls) => failed(ConnectProblem::from_tls(&tls), tls.to_string()),
            mail_send::Error::Timeout => failed(ConnectProblem::NoAnswer, "timed out".to_string()),
            mail_send::Error::InvalidTLSName => failed(ConnectProblem::NoSuchHost, "invalid server name".to_string()),
            mail_send::Error::MissingStartTls => {
                failed(ConnectProblem::NotSecure, "STARTTLS is not offered".to_string())
            }
            // Deliberate fallback: the rest are replies the server sent
            // or that could not be read, kept with their text.
            other => SyncError::Smtp(other.to_string()),
        }
    })
}

/// Set up the connection to a submission server.
///
/// Inputs: the server, the user name and the credential, as
/// [`connect_smtp_with`]. Returns the builder, ready to connect, or an error
/// when TLS cannot be set up.
fn submission<'a>(
    server: &'a SmtpServer,
    username: &'a str,
    credential: &'a Credential,
) -> Result<SmtpClientBuilder<&'a str>> {
    let credentials = match credential {
        Credential::Password(password) => Credentials::Plain { username, secret: password.as_str() },
        Credential::OAuthToken(token) => Credentials::XOauth2 { username, secret: token.as_str() },
    };
    Ok(SmtpClientBuilder::new_with_tls_connector(server.host.as_str(), server.port, tls_connector()?)
        .implicit_tls(server.starts_with_tls())
        .helo_host(EHLO_NAME)
        .credentials(credentials)
        .timeout(timeout::COMMAND))
}

/// Send every due message of an account's outbox.
///
/// Inputs: the core, the account, a connected and authenticated client,
/// whether sent mail still needs a copy in the Sent mailbox (see
/// [`SmtpServer::saves_sent_mail`]) and the current time in Unix seconds
/// (messages inside their undo-send delay are skipped). Each message is
/// claimed (queued to sending) before it is read and handed over, and one
/// that cannot be claimed (cancelled or taken back since the listing) is
/// skipped, so it is sent at most once. Messages tried less often go first,
/// so that one the connection always breaks on does not hold up the others.
/// A claimed message whose stored file
/// cannot be read fails on its own with the reason on it, and the pass goes
/// on; a database failure while reading it puts it back in the queue and
/// ends the pass with that error. A message the server refuses stays in the
/// outbox as failed, and so does one that was to be signed and cannot be
/// (nothing of it is sent); a temporary refusal leaves it queued. Either
/// stands whatever becomes of the connection: when the server hangs up after
/// it, the pass ends there and the messages not tried yet stay queued. What
/// the server answered is stored before anything more is said to it, so a
/// pass that is cut off while it waits for the next reply loses no answer. An
/// error comes without the counts so far. A connection that breaks
/// before the end of the message data went out ends the pass with an error
/// and leaves the message queued; one that breaks after that ends the pass with an
/// error and parks the message as failed with an error text starting with
/// [`rimu_store::MAY_HAVE_BEEN_DELIVERED`]. Nothing more is sent once the account's
/// sending is stopped ([`Core::stop_sending`]). An accepted message is filed in the Sent
/// mailbox locally before it leaves the outbox, and the message it answers
/// or forwards is marked so after that (`mark_original`). Call it while holding the
/// account's send lock. Returns the counts.
pub async fn send_due<T>(
    core: &Core,
    account: AccountId,
    client: &mut SmtpClient<T>,
    needs_copy: bool,
    now: i64,
) -> Result<SendReport>
where
    T: AsyncRead + AsyncWrite + Unpin,
{
    let mut report = SendReport::default();
    send_untried(core, account, client, needs_copy, now, &mut HashSet::new(), &mut report).await?;
    Ok(report)
}

/// [`send_due`] for one of several connections of the same pass.
///
/// Inputs: as [`send_due`], plus the messages the pass tried already, which
/// are left out, and its counts; those tried here are added to both, also
/// before an error. Returns whether the connection can still be used. When it cannot, at least one message
/// was tried, so a caller that connects again for the rest comes to an end.
pub(crate) async fn send_untried<T>(
    core: &Core,
    account: AccountId,
    client: &mut SmtpClient<T>,
    needs_copy: bool,
    now: i64,
    tried: &mut HashSet<OutboxId>,
    report: &mut SendReport,
) -> Result<Line>
where
    T: AsyncRead + AsyncWrite + Unpin,
{
    let mut due = blocking(|| core.store().due_outgoing(account, now))?;
    due.retain(|item| !tried.contains(&item.id));
    due.sort_by_key(|item| item.attempts);
    for item in due {
        if core.sending_stopped(account) {
            // The account is being removed: what was not begun stays unsent.
            break;
        }
        tried.insert(item.id);
        // Only the pass that moves it from queued to sending may send it,
        // and only a claimed message stays put while it is read.
        if !blocking(|| core.store().claim_outgoing(item.id))? {
            continue;
        }
        let mut raw = match blocking(|| core.store().outgoing_raw(item.id)) {
            Ok(raw) => raw,
            Err(e) => match read_failure(&e) {
                ReadFailure::Gone => continue,
                ReadFailure::Unreadable => {
                    tracing::warn!(outbox = item.id.0, error = %e, "could not read a queued message");
                    let reason = format!("Could not read the message: {e}");
                    settled(item.id, blocking(|| core.store().fail_outgoing(item.id, &reason, true))?);
                    report.failed += 1;
                    continue;
                }
                ReadFailure::Store => {
                    // Nothing went out: it waits for the next pass.
                    if let Err(requeue) = blocking(|| core.store().fail_outgoing(item.id, &e.to_string(), false)) {
                        tracing::warn!(outbox = item.id.0, error = %requeue, "could not queue a message again");
                    }
                    return Err(e.into());
                }
            },
        };
        // A message queued with "Send Later" was built when it was queued:
        // it is dated now, when it really goes, and stored so, so that the
        // copy in Sent is the message that went out. If that cannot be
        // stored it goes as it was built, the two still agreeing.
        match blocking(|| core.date_for_sending(item.id, &raw, now)) {
            Ok(Some(dated)) => raw = dated,
            Ok(None) => {}
            Err(e) => tracing::warn!(outbox = item.id.0, error = %e, "could not date a scheduled message"),
        }
        // A message queued to be signed is signed now, after its date is
        // final, and stored so. One that cannot be signed is not sent: it
        // stays in the outbox as failed with the reason, for the user to
        // retry once the certificate or key is back; or queued, when the
        // certificates or keys were not read in this run. If the signed message
        // cannot be stored nothing went out, and it waits for the next
        // pass.
        match blocking(|| core.sign_for_sending(item.id, &raw, &item.mail_from, now)) {
            Ok(SignedForSending::AsItIs) => {}
            Ok(SignedForSending::Signed(signed)) => raw = signed,
            Ok(SignedForSending::Failed(failure)) => {
                tracing::warn!(outbox = item.id.0, reason = failure.reason(), "could not sign a message");
                // Keys or certificates that were not read say nothing
                // about this message: it stays queued for a later pass.
                let stops = failure.is_final();
                settled(item.id, blocking(|| core.store().fail_outgoing(item.id, &failure.error_text(), stops))?);
                if stops {
                    report.failed += 1;
                } else {
                    report.deferred += 1;
                }
                continue;
            }
            Err(e) => {
                tracing::warn!(outbox = item.id.0, error = %e, "could not store a signed message");
                settled(item.id, blocking(|| core.store().fail_outgoing(item.id, &e.to_string(), false))?);
                report.deferred += 1;
                continue;
            }
        }
        // A message queued to be encrypted is encrypted now, to the keys known
        // now, and signed inside. Unlike a signed one it is not stored so:
        // the outbox keeps the readable message, which can become a draft
        // again, until the server has the encrypted one. One that cannot be
        // encrypted is not sent, and waits or fails as one that cannot be
        // signed.
        let mut encrypted_to: Option<Vec<(String, String)>> = None;
        match blocking(|| core.encrypt_for_sending(item.id, &raw, &item.mail_from, now)) {
            Ok(EncryptedForSending::AsItIs) => {}
            Ok(EncryptedForSending::Encrypted { raw: encrypted, keys }) => {
                raw = encrypted;
                encrypted_to = Some(keys);
            }
            Ok(EncryptedForSending::Failed(failure)) => {
                // Who has no key is not for the log.
                tracing::warn!(outbox = item.id.0, "could not encrypt a message");
                let stops = failure.is_final();
                settled(item.id, blocking(|| core.store().fail_outgoing(item.id, &failure.error_text(), stops))?);
                if stops {
                    report.failed += 1;
                } else {
                    report.deferred += 1;
                }
                continue;
            }
            Err(e) => {
                tracing::warn!(outbox = item.id.0, error = %e, "could not read the keys to encrypt a message to");
                settled(item.id, blocking(|| core.store().fail_outgoing(item.id, &e.to_string(), false))?);
                report.deferred += 1;
                continue;
            }
        }
        let hand_over_begins = || blocking(|| core.store().note_handed_over(item.id, item.attempts));
        let (outcome, next) = attempt(client, &item, &raw, hand_over_begins).await;
        match outcome {
            Attempt::Sent => {
                // The conversation shows it as delivered at once; a failure here only delays that until sync.
                if let Err(e) = blocking(|| core.file_sent_locally(account, item.id, &raw)) {
                    tracing::warn!(outbox = item.id.0, error = %e, "could not file a sent message locally");
                }
                let recorded = match &encrypted_to {
                    None => blocking(|| core.store().mark_outgoing_sent(item.id, needs_copy)),
                    Some(keys) => {
                        if let Err(e) = blocking(|| core.store().note_encrypted_to(keys, now)) {
                            tracing::warn!(outbox = item.id.0, error = %e, "could not note the keys a message went to");
                        }
                        blocking(|| {
                            core.store().mark_outgoing_sent_encrypted(item.id, &raw, HIDDEN_SUBJECT, needs_copy)
                        })
                    }
                };
                // Sent it is, whatever became of the entry.
                mark_original(core, &item, now);
                settled(item.id, recorded?);
                report.sent += 1;
            }
            Attempt::Refused(reason) => {
                tracing::warn!(outbox = item.id.0, reason, "server refused a message");
                settled(item.id, blocking(|| core.store().fail_outgoing(item.id, &reason, true))?);
                report.failed += 1;
            }
            Attempt::Deferred(reason) => {
                settled(item.id, blocking(|| core.store().fail_outgoing(item.id, &reason, false))?);
                report.deferred += 1;
            }
            Attempt::Broken(e) => {
                settled(item.id, blocking(|| core.store().fail_outgoing(item.id, &e.to_string(), false))?);
                return Err(e);
            }
            Attempt::Uncertain(e) => {
                tracing::warn!(outbox = item.id.0, error = %e, "connection lost after a message was sent");
                settled(item.id, blocking(|| core.store().doubt_outgoing(item.id, &e.to_string()))?);
                return Err(e);
            }
            Attempt::Withdrawn => tracing::info!(outbox = item.id.0, "a message was withdrawn while it was sent"),
        }
        // The outcome is stored: whatever happens to the connection from here
        // on, or to the program, says nothing about this message.
        let line = match next {
            Next::Ready => Line::Open,
            Next::Reset => reset(client).await,
            Next::Closed => Line::Closed,
        };
        match line {
            Line::Open => {}
            Line::Closed => {
                tracing::info!(outbox = item.id.0, "the server closed the connection after its answer");
                return Ok(Line::Closed);
            }
        }
    }
    Ok(Line::Open)
}

/// Send every due message of an account, connecting as often as it takes.
///
/// Inputs: the core, the account, whether sent mail still needs a copy in
/// the Sent mailbox, how to connect and the counts, to which every outcome is
/// added as it is known: they hold also when this ends with an error. A server that hangs up after it
/// refused a message is connected to again for the others, each of which is
/// tried once. Nothing due means no connection. When one cannot be opened,
/// the messages not tried yet stay queued with the reason on them. Call it
/// while holding the account's send lock. Returns that error or the one that
/// broke a connection.
pub(crate) async fn send_connecting<T, C, F>(
    core: &Core,
    account: AccountId,
    needs_copy: bool,
    connect: C,
    report: &Mutex<SendReport>,
) -> Result<()>
where
    T: AsyncRead + AsyncWrite + Unpin,
    C: Fn() -> F,
    F: Future<Output = Result<SmtpClient<T>>>,
{
    let mut tried = HashSet::new();
    loop {
        let mut due = blocking(|| core.store().due_outgoing(account, unix_now()))?;
        due.retain(|item| !tried.contains(&item.id));
        if due.is_empty() {
            return Ok(());
        }
        let mut client = match connect().await {
            Ok(client) => client,
            Err(e) => {
                let reason = e.to_string();
                for item in &due {
                    blocking(|| core.store().defer_outgoing(item.id, &reason))?;
                }
                return Err(e);
            }
        };
        let mut part = SendReport::default();
        let sending = send_untried(core, account, &mut client, needs_copy, unix_now(), &mut tried, &mut part).await;
        report.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).add(part);
        match sending? {
            Line::Open => {
                // A failed QUIT loses nothing: the messages are already accepted.
                let _ = client.quit().await;
                return Ok(());
            }
            Line::Closed => {}
        }
    }
}

/// Mark the message a sent one answers or forwards, as far as possible.
///
/// Inputs: the core, the outbox entry as it was read before sending and the
/// current time in Unix seconds. The message is out and recorded as sent by
/// now: a mark that cannot be stored is logged and given up, never an error
/// of the send.
fn mark_original(core: &Core, item: &OutboxItem, now: i64) {
    if let Err(e) = blocking(|| core.store().mark_original(item, now)) {
        tracing::warn!(outbox = item.id.0, error = %e, "could not mark the message a sent one answers");
    }
}

/// Why an outgoing message could not be read, for sending or for its copy in
/// the Sent mailbox.
pub(crate) enum ReadFailure {
    /// Its outbox entry is gone (removed with its account): nothing to send.
    Gone,
    /// Its stored file is missing or damaged; other messages are not affected.
    Unreadable,
    /// The database failed: the pass cannot go on.
    Store,
}

/// Classify an error from reading an outgoing message.
///
/// Input: the store's error. Returns what it means for that message.
pub(crate) fn read_failure(error: &StoreError) -> ReadFailure {
    match error {
        StoreError::NotFound(_) => ReadFailure::Gone,
        StoreError::Io { .. } | StoreError::Corrupt(_) => ReadFailure::Unreadable,
        StoreError::Sqlite(_)
        | StoreError::SchemaTooNew { .. }
        | StoreError::MovePending
        | StoreError::NotDeletable
        | StoreError::Damaged(_) => ReadFailure::Store,
    }
}

/// Log a send outcome that found its message no longer being sent.
///
/// Inputs: the outbox id and whether recording the outcome changed the
/// entry. False only when the claim was taken away meanwhile (another
/// process parked the message as interrupted), so the outbox may now
/// understate what happened; nothing else is done.
fn settled(id: OutboxId, changed: bool) {
    if !changed {
        tracing::warn!(outbox = id.0, "a sent message was no longer marked as being sent");
    }
}

/// Try to send one message.
///
/// Inputs: the client, the outbox entry, its raw bytes and what to do right
/// before the end of the message goes out (see [`hand_over`]). The envelope
/// (MAIL FROM, RCPT TO, DATA) is sent first: a failure there happens before
/// any message data went out. Then the data and its final reply
/// ([`hand_over`]). Returns how the attempt ended, and what the connection
/// needs before the next message. After a refusal that is a reset, which is
/// left to the caller: the refusal is to be recorded before the server is
/// waited for again.
async fn attempt<T>(
    client: &mut SmtpClient<T>,
    item: &OutboxItem,
    raw: &[u8],
    before_end: impl FnOnce() -> rimu_store::Result<bool>,
) -> (Attempt, Next)
where
    T: AsyncRead + AsyncWrite + Unpin,
{
    let none = Parameters::new();
    let envelope = async {
        client.mail_from(item.mail_from.as_str(), &none).await?;
        for rcpt in &item.rcpt_to {
            client.rcpt_to(rcpt, &none).await?;
        }
        client.cmd(b"DATA\r\n").await?.assert_code(354)
    };
    match envelope.await {
        Ok(()) => match hand_over(client, raw, before_end).await {
            Ok(reply) if (200..300).contains(&reply.code) => (Attempt::Sent, Next::Ready),
            Ok(reply) if (500..600).contains(&reply.code) => (Attempt::Refused(reply.text), Next::Reset),
            Ok(reply) if (400..500).contains(&reply.code) => (Attempt::Deferred(reply.text), Next::Reset),
            // A 3xx reply makes no sense here.
            Ok(reply) => {
                let unclear = SyncError::Smtp(format!("Unexpected reply: {}", reply.text));
                (Attempt::Uncertain(unclear), Next::Closed)
            }
            Err(ended) => (ended, Next::Closed),
        },
        Err(mail_send::Error::UnexpectedReply(reply)) if (500..600).contains(&reply.code) => {
            (Attempt::Refused(reply.to_string()), Next::Reset)
        }
        Err(mail_send::Error::UnexpectedReply(reply)) if (400..500).contains(&reply.code) => {
            (Attempt::Deferred(reply.to_string()), Next::Reset)
        }
        // Everything else (I/O, timeout, unparseable or out-of-range replies)
        // means the conversation is broken, not that this message is bad.
        Err(other) => (Attempt::Broken(SyncError::Smtp(other.to_string())), Next::Closed),
    }
}

/// End the mail transaction of a refused message, so that the next one
/// starts clean.
///
/// Input: the client. Returns whether the connection can be used on: not
/// when the server hung up or does not take the reset.
async fn reset<T>(client: &mut SmtpClient<T>) -> Line
where
    T: AsyncRead + AsyncWrite + Unpin,
{
    match client.rset().await {
        Ok(()) => Line::Open,
        Err(e) => {
            tracing::info!(error = %e, "the connection ended after a refusal");
            Line::Closed
        }
    }
}

/// Send the data of a message the server asked for and read its reply.
///
/// Inputs: the client, after the server answered DATA, the message's raw
/// bytes, and what to do once all of them but the end went out. It returns
/// whether the end may follow; until it does the server cannot have the
/// message, from then on it may. The upload may take as long as it needs, but fails when the
/// connection takes nothing for the client's time limit ([`Upload`]); then
/// the server has [`REPLY_PATIENCE`] times that limit to answer. Returns the
/// reply to the whole message, or how the attempt ended when the
/// conversation cannot go on: `Withdrawn` when the end may not follow,
/// `Broken` when `before_end` failed, `Uncertain` when no reply came to the
/// whole message, and what [`cut_off`] makes of an upload that failed.
async fn hand_over<T>(
    client: &mut SmtpClient<T>,
    raw: &[u8],
    before_end: impl FnOnce() -> rimu_store::Result<bool>,
) -> std::result::Result<Reply, Attempt>
where
    T: AsyncRead + AsyncWrite + Unpin,
{
    let limit = client.timeout;
    let mut upload = Upload::new(&mut client.stream, limit);
    let mut written = write_body(&mut upload, raw).await;
    if written.is_ok() {
        match before_end() {
            Ok(true) => written = write_end(&mut upload).await,
            Ok(false) => return Err(Attempt::Withdrawn),
            Err(e) => return Err(Attempt::Broken(e.into())),
        }
    }
    let whole = upload.took_final_dot();
    match written {
        Ok(()) => reply_within(client, limit * REPLY_PATIENCE).await.map_err(|e| Attempt::Uncertain(smtp_error(&e))),
        Err(e) => Err(cut_off(client, e, whole).await),
    }
}

/// How an attempt ended whose upload failed or stood still.
///
/// Inputs: the client, the error, and whether the end of the message was
/// taken. A server that will not have a message often says so in the middle of
/// it, such as 552 for one that is too large, and then hangs up or just stops
/// reading. So its reply is asked for first, for a short time that adds little
/// to the limit the upload ran into ([`LAST_WORDS`], [`ALREADY_SAID`]).
/// Returns `Refused` or `Deferred` when it said so; `Sent` when it took the
/// whole message; else `Uncertain` when it has the whole message, and
/// `Broken` when it cannot have it.
async fn cut_off<T>(client: &mut SmtpClient<T>, error: std::io::Error, whole: bool) -> Attempt
where
    T: AsyncRead + AsyncWrite + Unpin,
{
    let (error, patience) = match error.kind() {
        std::io::ErrorKind::TimedOut => (mail_send::Error::Timeout, ALREADY_SAID),
        // Any other error means that the connection is gone.
        _ => (error.into(), LAST_WORDS),
    };
    match reply_within(client, client.timeout.min(patience)).await {
        Ok(reply) if (500..600).contains(&reply.code) => Attempt::Refused(reply.text),
        Ok(reply) if (400..500).contains(&reply.code) => Attempt::Deferred(reply.text),
        Ok(reply) if whole && (200..300).contains(&reply.code) => Attempt::Sent,
        Ok(_) | Err(_) if whole => Attempt::Uncertain(smtp_error(&error)),
        Ok(_) | Err(_) => Attempt::Broken(smtp_error(&error)),
    }
}

/// Read one reply under a time limit.
///
/// Inputs: the client and the limit. Returns the reply, or an error when
/// none came in time, the connection ended, or the reply cannot be read or
/// has a code outside 200 to 599.
async fn reply_within<T>(client: &mut SmtpClient<T>, limit: Duration) -> mail_send::Result<Reply>
where
    T: AsyncRead + AsyncWrite + Unpin,
{
    let reply = tokio::time::timeout(limit, client.read()).await.unwrap_or(Err(mail_send::Error::Timeout))?;
    if !(200..600).contains(&reply.code) {
        return Err(mail_send::Error::UnexpectedReply(reply));
    }
    Ok(Reply { code: reply.code, text: reply.to_string() })
}

/// An SMTP failure as the sync reports it.
///
/// Input: mail-send's error. Returns it with its text.
fn smtp_error(error: &mail_send::Error) -> SyncError {
    SyncError::Smtp(error.to_string())
}

/// Run a blocking store call from async code (see `sync::blocking`).
fn blocking<T>(f: impl FnOnce() -> T) -> T {
    tokio::task::block_in_place(f)
}

/// The scripted SMTP server of the integration tests, for the tests below.
#[cfg(test)]
#[path = "../tests/fake_smtp/mod.rs"]
mod fake_smtp;

#[cfg(test)]
mod tests {
    use super::*;

    /// A connection that takes some bytes and then no more, without closing.
    struct Stuck {
        /// How many bytes it still takes.
        room: usize,
        /// What the server has said by then.
        said: std::io::Cursor<Vec<u8>>,
    }

    impl AsyncWrite for Stuck {
        fn poll_write(
            mut self: std::pin::Pin<&mut Self>,
            _: &mut std::task::Context<'_>,
            buf: &[u8],
        ) -> std::task::Poll<std::io::Result<usize>> {
            let taken = self.room.min(buf.len());
            self.room -= taken;
            if taken == 0 {
                std::task::Poll::Pending
            } else {
                std::task::Poll::Ready(Ok(taken))
            }
        }

        fn poll_flush(
            self: std::pin::Pin<&mut Self>,
            _: &mut std::task::Context<'_>,
        ) -> std::task::Poll<std::io::Result<()>> {
            // What was taken in full is still on its way when there is no room left.
            if self.room == 0 {
                std::task::Poll::Pending
            } else {
                std::task::Poll::Ready(Ok(()))
            }
        }

        fn poll_shutdown(
            self: std::pin::Pin<&mut Self>,
            _: &mut std::task::Context<'_>,
        ) -> std::task::Poll<std::io::Result<()>> {
            std::task::Poll::Ready(Ok(()))
        }
    }

    impl AsyncRead for Stuck {
        fn poll_read(
            mut self: std::pin::Pin<&mut Self>,
            cx: &mut std::task::Context<'_>,
            buf: &mut tokio::io::ReadBuf<'_>,
        ) -> std::task::Poll<std::io::Result<()>> {
            if self.said.position() == self.said.get_ref().len() as u64 {
                return std::task::Poll::Pending;
            }
            std::pin::Pin::new(&mut self.said).poll_read(cx, buf)
        }
    }

    /// Wherever an upload stands still, what the server has said by then is
    /// its word on the message, and it is not waited for long. Without a word
    /// the message goes again only when its end surely did not go out.
    #[tokio::test(start_paused = true)]
    async fn an_answer_given_while_the_upload_stands_still_counts() {
        const RAW: &[u8] = b"Subject: Hi\r\n\r\nHello.";
        const LIMIT: Duration = Duration::from_secs(60);
        let end = b"\r\n.\r\n".len();
        // Nothing of the data taken, some, all, a part of the end, all of it.
        for room in [0, 5, RAW.len(), RAW.len() + 1, RAW.len() + end - 1, RAW.len() + end] {
            let whole = room == RAW.len() + end;
            for (said, expected) in [
                ("552 5.3.4 too big\r\n", "refused"),
                ("452 4.2.2 full\r\n", "deferred"),
                ("250 2.0.0 queued\r\n", if whole { "sent" } else { "broken" }),
                ("", if whole { "uncertain" } else { "broken" }),
                ("552 half a li", if whole { "uncertain" } else { "broken" }),
            ] {
                let stream = Stuck { room, said: std::io::Cursor::new(said.as_bytes().to_vec()) };
                let mut client = SmtpClient { stream, timeout: LIMIT };
                let started = tokio::time::Instant::now();
                let ended = match hand_over(&mut client, RAW, || Ok(true)).await {
                    Ok(reply) => panic!("the connection cannot be used on: {}", reply.text),
                    Err(Attempt::Sent) => "sent",
                    Err(Attempt::Refused(reason)) => reason.contains("5.3.4").then_some("refused").unwrap(),
                    Err(Attempt::Deferred(reason)) => reason.contains("4.2.2").then_some("deferred").unwrap(),
                    Err(Attempt::Broken(_)) => "broken",
                    Err(Attempt::Uncertain(_)) => "uncertain",
                    Err(Attempt::Withdrawn) => "withdrawn",
                };
                assert_eq!(ended, expected, "{room} bytes taken, {said:?}");
                let waited = started.elapsed();
                assert!(waited <= LIMIT + Duration::from_secs(1), "{room} bytes taken, {said:?}: {waited:?}");
            }
        }
    }

    /// Every recipient can read the EHLO name in the Received headers, so
    /// neither it nor the message names this computer.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_sent_message_does_not_name_this_computer() {
        let bag = fake_smtp::Mailbag::default();
        let addr = fake_smtp::start(bag.clone()).await;
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let to = rimu_model::Address { name: None, email: Some("anna@example.com".to_string()) };
        let note = rimu_core::OutgoingAttachment {
            filename: "note.txt".to_string(),
            mime: "text/plain".to_string(),
            data: b"attached".to_vec(),
            inline_cid: None,
        };
        let draft = rimu_core::Draft {
            account,
            from: None,
            to: vec![to],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Hi".to_string(),
            markdown: "Hello.".to_string(),
            in_reply_to: None,
            forward_of: None,
            quoted: None,
            attachments: vec![note],
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        };
        core.send(&draft, std::time::Duration::ZERO).unwrap();

        let server = SmtpServer { host: "127.0.0.1".to_string(), port: addr.port() };
        let password = Credential::Password("test-password".to_string());
        let mut client = submission(&server, "me@example.com", &password).unwrap().connect_plain().await.unwrap();
        assert_eq!(send_due(&core, account, &mut client, false, i64::MAX).await.unwrap().sent, 1);

        let sent = bag.lock().unwrap()[0].clone();
        assert_eq!(sent.helo, "[127.0.0.1]");
        let name = std::process::Command::new("hostname").output().unwrap().stdout;
        let name = String::from_utf8(name).unwrap().trim().to_ascii_lowercase();
        assert!(!name.is_empty() && !sent.data.to_ascii_lowercase().contains(&name), "{}", sent.data);
    }

    /// A short message to one address, which is also its subject.
    fn note(account: AccountId, to: &str) -> rimu_core::Draft {
        rimu_core::Draft {
            account,
            from: None,
            to: vec![rimu_model::Address { name: None, email: Some(to.to_string()) }],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: to.to_string(),
            markdown: "Hello.".to_string(),
            in_reply_to: None,
            forward_of: None,
            quoted: None,
            attachments: Vec::new(),
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        }
    }

    /// A server that hangs up after refusing a message is connected to again
    /// for the others, and each message is tried once.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_hang_up_after_a_refusal_does_not_hold_up_the_other_mail() {
        let bag = fake_smtp::Mailbag::default();
        let addr = fake_smtp::start(bag.clone()).await;
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        for to in ["a@slammed.example", "b@example.com", "c@busyslam.example", "d@toobig.example", "e@example.com"] {
            core.send(&note(account, to), Duration::ZERO).unwrap();
        }
        let server = SmtpServer { host: "127.0.0.1".to_string(), port: addr.port() };
        let password = Credential::Password("test-password".to_string());
        let connections = std::sync::atomic::AtomicUsize::new(0);
        let connect = || async {
            connections.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            Ok(submission(&server, "me@example.com", &password).unwrap().connect_plain().await.unwrap())
        };

        let report = Mutex::default();
        send_connecting(&core, account, false, connect, &report).await.unwrap();
        assert_eq!(report.into_inner().unwrap(), SendReport { sent: 2, failed: 2, deferred: 1 });
        assert_eq!(connections.into_inner(), 4);
        let sent: Vec<String> = bag.lock().unwrap().iter().flat_map(|sent| sent.rcpt_to.clone()).collect();
        assert_eq!(sent, ["b@example.com", "e@example.com"]);
    }

    /// The first message is sent, the second refused with a hang-up, and the
    /// server cannot be reached again (or breaks off) for the third: the
    /// error comes with the counts so far, and the next pass sends only the
    /// third.
    #[tokio::test(flavor = "multi_thread")]
    async fn what_was_sent_and_refused_counts_although_the_rest_cannot_go() {
        for reached in [false, true] {
            let bag = fake_smtp::Mailbag::default();
            let addr = fake_smtp::start(bag.clone()).await;
            let dir = tempfile::tempdir().unwrap();
            let core = Core::open(dir.path()).unwrap();
            let account = core.store().add_account("me@example.com", "Me").unwrap();
            let last = if reached { "c@cut.example" } else { "c@example.com" };
            for to in ["a@example.com", "b@slammed.example", last] {
                core.send(&note(account, to), Duration::ZERO).unwrap();
            }
            let server = SmtpServer { host: "127.0.0.1".to_string(), port: addr.port() };
            let password = Credential::Password("test-password".to_string());
            let connections = std::sync::atomic::AtomicUsize::new(0);
            let connect = || async {
                if connections.fetch_add(1, std::sync::atomic::Ordering::Relaxed) == 1 && !reached {
                    return Err(SyncError::Smtp("no route".to_string()));
                }
                Ok(submission(&server, "me@example.com", &password).unwrap().connect_plain().await.unwrap())
            };

            let report = Mutex::default();
            let error = send_connecting(&core, account, false, connect, &report).await.unwrap_err().to_string();
            assert_eq!(report.into_inner().unwrap(), SendReport { sent: 1, failed: 1, deferred: 0 }, "{reached}");
            let outbox = core.store().outbox(account).unwrap();
            let states: Vec<_> = outbox.iter().map(|item| (item.subject.as_str(), item.state, item.attempts)).collect();
            let (failed, queued) = (rimu_store::OutboxState::Failed, rimu_store::OutboxState::Queued);
            assert_eq!(states, [("b@slammed.example", failed, 1), (last, queued, 1)], "{reached}");
            assert_eq!(outbox[1].last_error.as_deref(), Some(error.as_str()), "{reached}");

            if !reached {
                let report = Mutex::default();
                send_connecting(&core, account, false, connect, &report).await.unwrap();
                assert_eq!(report.into_inner().unwrap(), SendReport { sent: 1, ..Default::default() });
                let sent: Vec<String> = bag.lock().unwrap().iter().flat_map(|sent| sent.rcpt_to.clone()).collect();
                assert_eq!(sent, ["a@example.com", last]);
            }
        }
    }

    #[test]
    fn gmail_keeps_its_own_sent_copy() {
        let server = |host: &str| SmtpServer { host: host.into(), port: 465 };
        assert!(server("smtp.gmail.com").saves_sent_mail());
        assert!(server("SMTP.GoogleMail.com").saves_sent_mail());
        assert!(!server("smtp.fastmail.com").saves_sent_mail());
        assert!(!server("notgmail.com").saves_sent_mail());
        assert!(server("smtp.gmail.com.").saves_sent_mail(), "a trailing dot is the same host");
        assert!(!server("smtp.gmail.com.evil.example").saves_sent_mail());
    }

    #[test]
    fn microsoft_keeps_its_own_sent_copy() {
        let server = |host: &str| SmtpServer { host: host.into(), port: 587 };
        assert!(server("smtp-mail.outlook.com").saves_sent_mail());
        assert!(server("SMTP.Office365.com").saves_sent_mail());
        assert!(!server("smtp.outlook.example").saves_sent_mail());
    }
}
