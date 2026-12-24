//! Sending the outbox over SMTP.

use mail_send::smtp::message::Parameters;
use mail_send::smtp::AssertReply;
use mail_send::{Credentials, SmtpClient, SmtpClientBuilder};
use rimu_core::{Core, SignedForSending};
use rimu_store::{AccountId, OutboxId, OutboxItem, StoreError, MAY_HAVE_BEEN_DELIVERED};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;

use crate::connect::tls_connector;
use crate::credential::Credential;
use crate::error::{ConnectProblem, Result, SyncError};
use crate::timeout;

/// Port on which SMTP submission speaks TLS from the first byte.
const IMPLICIT_TLS_PORT: u16 = 465;
/// The name given in EHLO: an address literal, the same on every computer.
/// Servers copy it into the message's Received header, where mail-send's
/// default, the computer's host name, would tell every recipient the name.
const EHLO_NAME: &str = "[127.0.0.1]";

/// Address of an SMTP submission server.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SmtpServer {
    /// Host name, also used to verify the certificate.
    pub host: String,
    /// TCP port: 465 for implicit TLS, otherwise STARTTLS is required.
    pub port: u16,
}

impl SmtpServer {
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

/// How one attempt to send ended.
enum Attempt {
    /// The server took the message.
    Sent,
    /// A 5xx reply: trying again will not help.
    Refused(String),
    /// A 4xx reply: try again later.
    Deferred(String),
    /// The connection broke before any of the message data went out: the
    /// server cannot have it, so it is tried again later.
    Broken(SyncError),
    /// The connection broke (or the reply made no sense) after the message
    /// data started to go out and before the server's final reply: the
    /// server may have taken it, so it is not sent again by itself.
    Uncertain(SyncError),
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
        .implicit_tls(server.port == IMPLICIT_TLS_PORT)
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
/// skipped, so it is sent at most once. A claimed message whose stored file
/// cannot be read fails on its own with the reason on it, and the pass goes
/// on; a database failure while reading it puts it back in the queue and
/// ends the pass with that error. A message the server refuses stays in the
/// outbox as failed, and so does one that was to be signed and cannot be
/// (nothing of it is sent); a temporary refusal leaves it queued; a connection that breaks
/// before the message data went out ends the pass with an error and leaves
/// the message queued; one that breaks after that ends the pass with an
/// error and parks the message as failed with an error text starting with
/// [`MAY_HAVE_BEEN_DELIVERED`]. An accepted message is filed in the Sent
/// mailbox locally before it leaves the outbox. Call it while holding the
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
    for item in blocking(|| core.store().due_outgoing(account, now))? {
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
        match attempt(client, &item, &raw).await {
            Attempt::Sent => {
                // The conversation shows it as delivered at once; a failure here only delays that until sync.
                if let Err(e) = blocking(|| core.file_sent_locally(account, item.id, &raw)) {
                    tracing::warn!(outbox = item.id.0, error = %e, "could not file a sent message locally");
                }
                settled(item.id, blocking(|| core.store().mark_outgoing_sent(item.id, needs_copy))?);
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
                let reason = format!("{MAY_HAVE_BEEN_DELIVERED} {e}");
                settled(item.id, blocking(|| core.store().fail_outgoing(item.id, &reason, true))?);
                return Err(e);
            }
        }
    }
    Ok(report)
}

/// Why a claimed message could not be read for sending.
enum ReadFailure {
    /// Its outbox entry is gone (removed with its account): nothing to send.
    Gone,
    /// Its stored file is missing or damaged: it can never be sent as it is.
    Unreadable,
    /// The database failed: the pass cannot go on.
    Store,
}

/// Classify an error from reading a claimed message.
///
/// Input: the store's error. Returns what it means for that message.
fn read_failure(error: &StoreError) -> ReadFailure {
    match error {
        StoreError::NotFound(_) => ReadFailure::Gone,
        StoreError::Io { .. } | StoreError::Corrupt(_) => ReadFailure::Unreadable,
        StoreError::Sqlite(_) | StoreError::SchemaTooNew { .. } | StoreError::MovePending => ReadFailure::Store,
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
/// Inputs: the client, the outbox entry and its raw bytes. The envelope
/// (MAIL FROM, RCPT TO, DATA) is sent first: a failure there happens before
/// any message data went out. Then the data and its final reply, under the
/// client's time limit: a failure there leaves it unknown whether the server
/// took the message. Returns how the attempt ended. After a refusal the mail
/// transaction is reset so the next message starts clean.
async fn attempt<T>(client: &mut SmtpClient<T>, item: &OutboxItem, raw: &[u8]) -> Attempt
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
    let outcome = match envelope.await {
        Ok(()) => {
            // From here on the server may end up with the message.
            let limit = client.timeout;
            let data = tokio::time::timeout(limit, async {
                client.write_message(raw).await?;
                client.read().await
            });
            match data.await {
                Ok(Ok(reply)) if (200..300).contains(&reply.code) => return Attempt::Sent,
                Ok(Ok(reply)) if (500..600).contains(&reply.code) => Attempt::Refused(reply.to_string()),
                Ok(Ok(reply)) if (400..500).contains(&reply.code) => Attempt::Deferred(reply.to_string()),
                // A reply outside 2xx-5xx, an I/O error or the time limit.
                Ok(Ok(reply)) => {
                    return Attempt::Uncertain(SyncError::Smtp(mail_send::Error::UnexpectedReply(reply).to_string()))
                }
                Ok(Err(e)) => return Attempt::Uncertain(SyncError::Smtp(e.to_string())),
                Err(_) => return Attempt::Uncertain(SyncError::Smtp(mail_send::Error::Timeout.to_string())),
            }
        }
        Err(mail_send::Error::UnexpectedReply(reply)) if (500..600).contains(&reply.code) => {
            Attempt::Refused(reply.to_string())
        }
        Err(mail_send::Error::UnexpectedReply(reply)) if (400..500).contains(&reply.code) => {
            Attempt::Deferred(reply.to_string())
        }
        // Everything else (I/O, timeout, unparseable or out-of-range replies)
        // means the conversation is broken, not that this message is bad.
        Err(other) => return Attempt::Broken(SyncError::Smtp(other.to_string())),
    };
    match client.rset().await {
        Ok(()) => outcome,
        Err(e) => Attempt::Broken(SyncError::Smtp(e.to_string())),
    }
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
