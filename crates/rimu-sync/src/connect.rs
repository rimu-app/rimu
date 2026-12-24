//! Opening and authenticating IMAP connections.

use std::fmt::Debug;
use std::sync::Arc;

use async_imap::{Client, Session};
use rimu_store::{Account, ImapSecurity};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{CertificateError, ClientConfig, DigitallySignedStruct, SignatureScheme};
use rustls_platform_verifier::Verifier;
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;
use tokio_rustls::TlsConnector;

use crate::credential::{xoauth2_response, Credential};
use crate::error::{ConnectProblem, Result, SyncError};
use crate::refusals::is_temporary;
use crate::starttls::ask_for_tls;
use crate::timeout::{self, within};

/// Address of an IMAP server and how the connection to it is encrypted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ImapServer {
    /// Host name, also used to verify the certificate.
    pub host: String,
    /// TCP port, normally 993, or 143 with STARTTLS.
    pub port: u16,
    /// Whether TLS starts with the first byte or after STARTTLS.
    pub security: ImapSecurity,
}

impl ImapServer {
    /// The IMAP server an account is configured with.
    ///
    /// Input: the account. Returns its server, or [`SyncError::Protocol`]
    /// when it has none.
    pub fn of(account: &Account) -> Result<Self> {
        let (host, port) =
            account.imap.clone().ok_or_else(|| SyncError::Protocol("no IMAP server configured".into()))?;
        Ok(Self { host, port, security: account.imap_security })
    }
}

/// Any byte stream an IMAP session can run over.
pub trait ImapStream: AsyncRead + AsyncWrite + Unpin + Debug + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Debug + Send> ImapStream for T {}

/// Whether the server's greeting is still to be read from a connection.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Greeting {
    /// The server sends it first.
    Awaited,
    /// It came in clear, before STARTTLS; the server sends no other.
    Gone,
}

/// An open connection to an IMAP server on which nobody has logged in yet.
#[derive(Debug)]
pub struct ImapConnection<S> {
    /// The stream the session will run over.
    stream: S,
    /// Whether the greeting is still to come on it.
    greeting: Greeting,
}

impl<S: ImapStream> ImapConnection<S> {
    /// Wrap a fresh stream on which the server's greeting is still to come.
    ///
    /// Input: the stream. Returns the connection.
    pub fn new(stream: S) -> Self {
        Self { stream, greeting: Greeting::Awaited }
    }
}

/// The operating system's certificate check, with a fuller error when the
/// certificate is for another name.
///
/// The platform says only that the name does not match; this adds the names
/// the certificate is for, so the user can be told them. Nothing about what
/// is accepted changes.
#[derive(Debug)]
struct NamingVerifier {
    /// The platform's verifier, which makes every decision.
    platform: Verifier,
}

impl ServerCertVerifier for NamingVerifier {
    /// Check the certificate as the platform does; on a name mismatch,
    /// return the error with the certificate's names.
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        server_name: &ServerName<'_>,
        ocsp_response: &[u8],
        now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, rustls::Error> {
        self.platform.verify_server_cert(end_entity, intermediates, server_name, ocsp_response, now).map_err(
            |e| match e {
                rustls::Error::InvalidCertificate(CertificateError::NotValidForName) => {
                    rustls::Error::InvalidCertificate(CertificateError::NotValidForNameContext {
                        expected: server_name.to_owned(),
                        presented: certificate_names(end_entity),
                    })
                }
                // Deliberate fallback: every other verdict is passed on as it is.
                other => other,
            },
        )
    }

    /// As the platform's verifier.
    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        self.platform.verify_tls12_signature(message, cert, dss)
    }

    /// As the platform's verifier.
    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        self.platform.verify_tls13_signature(message, cert, dss)
    }

    /// As the platform's verifier.
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.platform.supported_verify_schemes()
    }
}

/// The DNS names a certificate is for.
///
/// Input: the certificate. Returns the DNS names of its subject alternative
/// names, wildcards included; empty when it has none or cannot be read. Only
/// for telling the user: it decides nothing.
fn certificate_names(certificate: &CertificateDer<'_>) -> Vec<String> {
    match webpki::EndEntityCert::try_from(certificate) {
        Ok(parsed) => parsed.valid_dns_names().map(str::to_string).collect(),
        Err(_) => Vec::new(),
    }
}

/// Build the TLS client configuration shared by IMAP and SMTP.
///
/// Certificates are checked against the operating system's trust store.
/// Returns the connector, or [`SyncError::Tls`] if the configuration cannot
/// be built.
pub(crate) fn tls_connector() -> Result<TlsConnector> {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let platform = Verifier::new(Arc::clone(&provider)).map_err(|e| SyncError::Tls(e.to_string()))?;
    let config = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .map_err(|e| SyncError::Tls(e.to_string()))?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(NamingVerifier { platform }))
        .with_no_client_auth();
    Ok(TlsConnector::from(Arc::new(config)))
}

/// Open a TLS connection to an IMAP server.
///
/// Input: the server. TLS starts with the first byte, or after STARTTLS when
/// the server is set so ([`ImapSecurity`]); a connection that stays in clear
/// is never returned. The certificate is checked against the operating
/// system's trust store. Returns the encrypted connection, ready for the
/// login, or [`SyncError::Connect`] with the host and what went wrong (a
/// server without STARTTLS is [`ConnectProblem::NotSecure`]).
pub async fn connect_tls(server: &ImapServer) -> Result<ImapConnection<TlsStream<TcpStream>>> {
    connect_trusting(server, tls_connector()?).await
}

/// [`connect_tls`] with the TLS configuration passed in.
///
/// Inputs: the server and the connector, whose configuration decides which
/// certificates are trusted (tests trust their own). Returns as
/// [`connect_tls`].
pub(crate) async fn connect_trusting(
    server: &ImapServer,
    connector: TlsConnector,
) -> Result<ImapConnection<TlsStream<TcpStream>>> {
    let located = |e: SyncError| e.while_connecting(&server.host, server.port);
    let name = ServerName::try_from(server.host.clone()).map_err(|e| SyncError::Connect {
        host: server.host.clone(),
        port: server.port,
        problem: ConnectProblem::NoSuchHost,
        detail: e.to_string(),
    })?;
    let mut tcp = within(
        "connecting to the IMAP server",
        timeout::CONNECT,
        TcpStream::connect((server.host.as_str(), server.port)),
    )
    .await
    .map_err(located)?;
    tcp.set_nodelay(true)?;
    let greeting = match server.security {
        ImapSecurity::Tls => Greeting::Awaited,
        ImapSecurity::StartTls => {
            within("asking for STARTTLS", timeout::CONNECT, ask_for_tls(&mut tcp)).await.map_err(located)?;
            Greeting::Gone
        }
    };
    let stream = within("setting up TLS", timeout::CONNECT, connector.connect(name, tcp)).await.map_err(located)?;
    Ok(ImapConnection { stream, greeting })
}

/// Read the greeting and log in with a user name and password.
///
/// Inputs: a fresh stream, the user name and the password (for Gmail and
/// similar, an app password). Returns the authenticated session, or
/// [`SyncError::Login`] with the server's reason.
pub async fn login<S: ImapStream>(stream: S, username: &str, password: &str) -> Result<Session<S>> {
    login_with(ImapConnection::new(stream), username, &Credential::Password(password.to_string())).await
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

/// Classify a login the server answered with NO or BAD.
///
/// Input: the IMAP error. A refusal for trouble of the server's own
/// ([`is_temporary`]: busy, too many connections, or Outlook's "User is
/// authenticated but not connected.") is returned as an IMAP error, to be
/// tried again later. Every other refusal is [`SyncError::Login`], the server's verdict
/// on the credential.
fn refused_login(e: async_imap::error::Error) -> SyncError {
    let text = e.to_string();
    if is_temporary(&text) {
        SyncError::Imap(e)
    } else {
        SyncError::Login(text)
    }
}

/// Log in on an open connection with a password or an OAuth token.
///
/// Inputs: the connection, the user name and the credential. Reads the
/// greeting first when it is still to come. A password uses
/// IMAP LOGIN; an OAuth token uses `AUTHENTICATE XOAUTH2`. Returns the
/// authenticated session, or [`SyncError::Login`] with the server's reason
/// when the server answers the login with `NO` or `BAD`. A connection that
/// breaks while logging in is not a refused login: it is returned as the
/// network or IMAP error it is, so the caller retries instead of asking the
/// user to sign in again.
pub async fn login_with<S: ImapStream>(
    connection: ImapConnection<S>,
    username: &str,
    credential: &Credential,
) -> Result<Session<S>> {
    let mut client = Client::new(connection.stream);
    match connection.greeting {
        Greeting::Awaited => {
            within("waiting for the server greeting", timeout::CONNECT, client.read_response())
                .await?
                .ok_or_else(|| SyncError::Protocol("connection closed before the greeting".into()))?;
        }
        Greeting::Gone => {}
    }
    let login = async {
        match credential {
            Credential::Password(password) => client.login(username, password).await,
            Credential::OAuthToken(token) => {
                let authenticator = XOAuth2 { response: Some(xoauth2_response(username, token)) };
                client.authenticate("XOAUTH2", authenticator).await
            }
        }
        .map_err(|(e, _client)| match e {
            async_imap::error::Error::No(_) | async_imap::error::Error::Bad(_) => refused_login(e),
            async_imap::error::Error::Io(io) => SyncError::Io(io),
            // Deliberate fallback: the enum is non-exhaustive, and everything
            // else (connection lost, an unreadable reply) is not the server's
            // verdict on the credential.
            other => SyncError::Imap(other),
        })
    };
    within("logging in", timeout::CONNECT, login).await
}

#[cfg(test)]
mod login_tests {
    use super::*;
    use async_imap::error::Error as ImapError;

    #[test]
    fn trouble_of_the_server_is_not_a_refused_credential() {
        let down = ImapError::No("code: None, info: Some(\"[UNAVAILABLE] Temporary authentication failure.\")".into());
        assert!(matches!(refused_login(down), SyncError::Imap(_)));
        let busy = ImapError::No("User is authenticated but not connected.".into());
        assert!(matches!(refused_login(busy), SyncError::Imap(_)));
        let wrong = ImapError::No("AUTHENTICATE failed.".into());
        assert!(matches!(refused_login(wrong), SyncError::Login(_)));
        assert!(matches!(refused_login(ImapError::Bad("no".into())), SyncError::Login(_)));
    }
}
