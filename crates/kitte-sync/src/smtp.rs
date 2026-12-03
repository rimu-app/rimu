//! Sending the outbox over SMTP.

use mail_send::smtp::message::Message;
use mail_send::{Credentials, SmtpClient, SmtpClientBuilder};
use kitte_core::Core;
use kitte_store::{AccountId, OutboxItem};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;

use crate::connect::tls_connector;
use crate::credential::Credential;
use crate::error::{Result, SyncError};
use crate::timeout;

/// Port on which SMTP submission speaks TLS from the first byte.
const IMPLICIT_TLS_PORT: u16 = 465;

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
    /// Gmail does; copying the message there again would duplicate it.
    /// Returns true when no copy must be uploaded over IMAP.
    pub fn saves_sent_mail(&self) -> bool {
        let host = self.host.to_ascii_lowercase();
        host.ends_with(".gmail.com") || host.ends_with(".googlemail.com")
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
}

/// Connect to an SMTP server and log in.
///
/// Inputs: the server, the user name and the password. The connection is
/// always encrypted: implicit TLS on port 465, mandatory STARTTLS elsewhere.
/// Returns the client, [`SyncError::Login`] when the credentials are refused,
/// or another error when the connection fails.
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
    let credentials = match credential {
        Credential::Password(password) => Credentials::Plain { username, secret: password.as_str() },
        Credential::OAuthToken(token) => Credentials::XOauth2 { username, secret: token.as_str() },
    };
    SmtpClientBuilder::new_with_tls_connector(server.host.as_str(), server.port, tls_connector()?)
        .implicit_tls(server.port == IMPLICIT_TLS_PORT)
        .credentials(credentials)
        .timeout(timeout::COMMAND)
        .connect()
        .await
        .map_err(|e| match e {
            mail_send::Error::AuthenticationFailed(reply) => SyncError::Login(reply.to_string()),
            other => SyncError::Smtp(other.to_string()),
        })
}

/// Send every due message of an account's outbox.
///
/// Inputs: the core, the account, a connected and authenticated client,
/// whether sent mail still needs a copy in the Sent mailbox (see
/// [`SmtpServer::saves_sent_mail`]) and the current time in Unix seconds
/// (messages inside their undo-send delay are skipped). A message the server
/// refuses stays in the outbox as failed; a temporary refusal leaves it
/// queued; a broken connection ends the pass with an error and leaves the
/// current message queued. An accepted message is filed in the Sent
/// mailbox locally before it leaves the outbox. Returns the counts.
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
        let raw = blocking(|| core.store().outgoing_raw(item.id))?;
        match attempt(client, &item, &raw).await {
            Ok(Attempt::Sent) => {
                // The conversation shows it as delivered at once; a failure here only delays that until sync.
                if let Err(e) = blocking(|| core.file_sent_locally(account, item.id, &raw)) {
                    tracing::warn!(outbox = item.id.0, error = %e, "could not file a sent message locally");
                }
                blocking(|| core.store().mark_outgoing_sent(item.id, needs_copy))?;
                report.sent += 1;
            }
            Ok(Attempt::Refused(reason)) => {
                tracing::warn!(outbox = item.id.0, reason, "server refused a message");
                blocking(|| core.store().fail_outgoing(item.id, &reason, true))?;
                report.failed += 1;
            }
            Ok(Attempt::Deferred(reason)) => {
                blocking(|| core.store().fail_outgoing(item.id, &reason, false))?;
                report.deferred += 1;
            }
            Err(e) => {
                blocking(|| core.store().fail_outgoing(item.id, &e.to_string(), false))?;
                return Err(e);
            }
        }
    }
    Ok(report)
}

/// Try to send one message.
///
/// Inputs: the client, the outbox entry and its raw bytes. Returns how the
/// attempt ended; an error means the connection is unusable. After a refusal
/// the mail transaction is reset so the next message starts clean.
async fn attempt<T>(client: &mut SmtpClient<T>, item: &OutboxItem, raw: &[u8]) -> Result<Attempt>
where
    T: AsyncRead + AsyncWrite + Unpin,
{
    let message = Message::new(item.mail_from.as_str(), item.rcpt_to.iter().map(String::as_str), raw);
    let outcome = match client.send(message).await {
        Ok(_) => return Ok(Attempt::Sent),
        Err(mail_send::Error::UnexpectedReply(reply)) if (500..600).contains(&reply.code) => {
            Attempt::Refused(reply.to_string())
        }
        Err(mail_send::Error::UnexpectedReply(reply)) if (400..500).contains(&reply.code) => {
            Attempt::Deferred(reply.to_string())
        }
        // Everything else (I/O, timeout, unparseable or out-of-range replies)
        // means the conversation is broken, not that this message is bad.
        Err(other) => return Err(SyncError::Smtp(other.to_string())),
    };
    client.rset().await.map_err(|e| SyncError::Smtp(e.to_string()))?;
    Ok(outcome)
}

/// Run a blocking store call from async code (see `sync::blocking`).
fn blocking<T>(f: impl FnOnce() -> T) -> T {
    tokio::task::block_in_place(f)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn gmail_keeps_its_own_sent_copy() {
        let server = |host: &str| SmtpServer { host: host.into(), port: 465 };
        assert!(server("smtp.gmail.com").saves_sent_mail());
        assert!(server("SMTP.GoogleMail.com").saves_sent_mail());
        assert!(!server("smtp.fastmail.com").saves_sent_mail());
        assert!(!server("notgmail.com").saves_sent_mail());
    }
}
