//! TLS for the fake servers of tests, with a certificate made for them, and
//! a server that starts in clear and offers STARTTLS.
//!
//! `localhost.crt.der` is a self-signed certificate for `localhost` (valid
//! until 2126) and `localhost.key.der` its key. Nothing but these tests
//! trusts it, so the key is no secret.

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use rustls::pki_types::{CertificateDer, PrivatePkcs8KeyDer};
use rustls::{ClientConfig, RootCertStore, ServerConfig};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio_rustls::{TlsAcceptor, TlsConnector};

/// The certificate.
const CERTIFICATE: &[u8] = include_bytes!("localhost.crt.der");
/// Its private key.
const KEY: &[u8] = include_bytes!("localhost.key.der");

/// What a fake server answers the TLS handshake with.
///
/// Returns an acceptor that shows the certificate for `localhost`.
fn acceptor() -> TlsAcceptor {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let config = ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![CertificateDer::from(CERTIFICATE)], PrivatePkcs8KeyDer::from(KEY).into())
        .unwrap();
    TlsAcceptor::from(Arc::new(config))
}

/// A client that trusts the fake servers' certificate and no other.
///
/// Returns the connector. Only the tests inside the crate can pass one in.
#[allow(dead_code)]
pub fn connector() -> TlsConnector {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let mut roots = RootCertStore::empty();
    roots.add(CertificateDer::from(CERTIFICATE)).unwrap();
    let config = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_root_certificates(roots)
        .with_no_client_auth();
    TlsConnector::from(Arc::new(config))
}

/// How a [`Front`] behaves before TLS is up.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Manner {
    /// It offers STARTTLS and starts TLS when asked.
    Offers,
    /// It never mentions STARTTLS.
    DoesNotOffer,
    /// It offers STARTTLS, agrees, and a moment later sends a line in clear
    /// before its side of the handshake.
    InjectsLater,
}

/// A server that starts in clear, in front of a fake IMAP server.
#[derive(Debug, Clone)]
pub struct Front {
    /// The port it listens on, on this computer.
    pub port: u16,
    /// Every line clients sent in clear, over all connections.
    pub clear_lines: Arc<Mutex<Vec<String>>>,
}

/// Start a server that starts in clear on a free local port.
///
/// Inputs: the fake IMAP server that takes over once TLS is up (its greeting
/// is swallowed, as no server sends one after STARTTLS) and how to behave
/// before. Returns the server; it runs until the test ends.
pub async fn start(imap: SocketAddr, manner: Manner) -> Front {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let front = Front { port: listener.local_addr().unwrap().port(), clear_lines: Arc::default() };
    let clear_lines = front.clear_lines.clone();
    tokio::spawn(async move {
        while let Ok((socket, _)) = listener.accept().await {
            tokio::spawn(serve(socket, imap, manner, clear_lines.clone()));
        }
    });
    front
}

/// Serve one connection: in clear, then as the IMAP server behind.
///
/// Inputs: the connection, the IMAP server, how to behave and where to note
/// the lines sent in clear. Ends when either side hangs up.
async fn serve(socket: TcpStream, imap: SocketAddr, manner: Manner, clear_lines: Arc<Mutex<Vec<String>>>) {
    let mut client = BufReader::new(socket);
    client.write_all(b"* OK [CAPABILITY IMAP4rev1 STARTTLS] ready\r\n").await.unwrap();
    loop {
        let mut line = String::new();
        if !matches!(client.read_line(&mut line).await, Ok(read) if read > 0) {
            return;
        }
        let line = line.trim_end().to_string();
        let (tag, command) = line.split_once(' ').unwrap_or((&line, ""));
        let (answer, starts) = match (command, manner) {
            ("CAPABILITY", Manner::DoesNotOffer) => (format!("* CAPABILITY IMAP4rev1\r\n{tag} OK done\r\n"), false),
            ("CAPABILITY", Manner::Offers | Manner::InjectsLater) => {
                (format!("* CAPABILITY IMAP4rev1 STARTTLS\r\n{tag} OK done\r\n"), false)
            }
            ("STARTTLS", Manner::Offers | Manner::InjectsLater) => (format!("{tag} OK begin TLS\r\n"), true),
            _ => (format!("{tag} BAD not in clear\r\n"), false),
        };
        clear_lines.lock().unwrap().push(line);
        if client.write_all(answer.as_bytes()).await.is_err() {
            return;
        }
        if starts {
            break;
        }
    }
    if manner == Manner::InjectsLater {
        tokio::time::sleep(Duration::from_millis(50)).await;
        let _ = client.write_all(b"* CAPABILITY IMAP4rev1 AUTH=PLAIN\r\n").await;
    }
    // A client that does not trust the certificate hangs up here.
    let Ok(mut client) = acceptor().accept(client).await else { return };
    let mut behind = BufReader::new(TcpStream::connect(imap).await.unwrap());
    behind.read_line(&mut String::new()).await.unwrap();
    let _ = tokio::io::copy_bidirectional(&mut client, &mut behind).await;
}
