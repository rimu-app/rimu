//! Opening and authenticating IMAP connections.

use std::fmt::Debug;
use std::sync::Arc;

use async_imap::{Client, Session};
use rustls::pki_types::ServerName;
use rustls::ClientConfig;
use rustls_platform_verifier::BuilderVerifierExt;
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;
use tokio_rustls::TlsConnector;

use crate::credential::{xoauth2_response, Credential};
use crate::error::{Result, SyncError};
use crate::timeout::{self, within};

/// Address of an IMAP server that speaks implicit TLS.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImapServer {
    /// Host name, also used to verify the certificate.
    pub host: String,
    /// TCP port, normally 993.
    pub port: u16,
}

/// Any byte stream an IMAP session can run over.
pub trait ImapStream: AsyncRead + AsyncWrite + Unpin + Debug + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Debug + Send> ImapStream for T {}

/// Build the TLS client configuration shared by IMAP and SMTP.
///
/// Certificates are checked against the operating system's trust store.
/// Returns the connector, or [`SyncError::Tls`] if the configuration cannot
/// be built.
pub(crate) fn tls_connector() -> Result<TlsConnector> {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let config = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|e| SyncError::Tls(e.to_string()))?
        .with_platform_verifier()
        .map_err(|e| SyncError::Tls(e.to_string()))?
        .with_no_client_auth();
    Ok(TlsConnector::from(Arc::new(config)))
}

/// Open a TLS connection to an IMAP server.
///
/// Input: the server address. The certificate is checked against the
/// operating system's trust store; plain-text and STARTTLS connections are
/// not offered. Returns the encrypted stream, positioned before the server
/// greeting.
pub async fn connect_tls(server: &ImapServer) -> Result<TlsStream<TcpStream>> {
    let connector = tls_connector()?;
    let name = ServerName::try_from(server.host.clone()).map_err(|e| SyncError::Tls(e.to_string()))?;
    let tcp = within(
        "connecting to the IMAP server",
        timeout::CONNECT,
        TcpStream::connect((server.host.as_str(), server.port)),
    )
    .await?;
    tcp.set_nodelay(true)?;
    within("setting up TLS", timeout::CONNECT, connector.connect(name, tcp)).await
}

/// Read the greeting and log in with a user name and password.
///
/// Inputs: a fresh stream, the user name and the password (for Gmail and
/// similar, an app password). Returns the authenticated session, or
/// [`SyncError::Login`] with the server's reason.
pub async fn login<S: ImapStream>(stream: S, username: &str, password: &str) -> Result<Session<S>> {
    login_with(stream, username, &Credential::Password(password.to_string())).await
}

/// Answers the server's XOAUTH2 exchange.
struct XOAuth2 {
    /// The initial response; sent once.
    response: Option<String>,
}

impl async_imap::Authenticator for XOAuth2 {
    type Response = String;

    /// Send the token first; if the server answers with an error challenge,
    /// reply with an empty line so it can finish the exchange with `NO`.
    fn process(&mut self, _challenge: &[u8]) -> String {
        self.response.take().unwrap_or_default()
    }
}

/// Read the greeting and log in with a password or an OAuth token.
///
/// Inputs: a fresh stream, the user name and the credential. A password uses
/// IMAP LOGIN; an OAuth token uses `AUTHENTICATE XOAUTH2`. Returns the
/// authenticated session, or [`SyncError::Login`] with the server's reason
/// when the server answers the login with `NO` or `BAD`. A connection that
/// breaks while logging in is not a refused login: it is returned as the
/// network or IMAP error it is, so the caller retries instead of asking the
/// user to sign in again.
pub async fn login_with<S: ImapStream>(stream: S, username: &str, credential: &Credential) -> Result<Session<S>> {
    let mut client = Client::new(stream);
    within("waiting for the server greeting", timeout::CONNECT, client.read_response())
        .await?
        .ok_or_else(|| SyncError::Protocol("connection closed before the greeting".into()))?;
    let login = async {
        match credential {
            Credential::Password(password) => client.login(username, password).await,
            Credential::OAuthToken(token) => {
                let authenticator = XOAuth2 { response: Some(xoauth2_response(username, token)) };
                client.authenticate("XOAUTH2", authenticator).await
            }
        }
        .map_err(|(e, _client)| match e {
            async_imap::error::Error::No(_) | async_imap::error::Error::Bad(_) => SyncError::Login(e.to_string()),
            async_imap::error::Error::Io(io) => SyncError::Io(io),
            // Deliberate fallback: the enum is non-exhaustive, and everything
            // else (connection lost, an unreadable reply) is not the server's
            // verdict on the credential.
            other => SyncError::Imap(other),
        })
    };
    within("logging in", timeout::CONNECT, login).await
}
