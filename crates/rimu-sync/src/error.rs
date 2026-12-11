//! The sync engine's error type.

use std::io;

use rimu_core::CoreError;
use rimu_store::StoreError;
use rustls::CertificateError;

/// Anything that can go wrong while syncing.
#[derive(Debug, thiserror::Error)]
pub enum SyncError {
    /// The network connection failed.
    #[error("network error: {0}")]
    Io(#[from] std::io::Error),
    /// TLS could not be set up.
    #[error("TLS error: {0}")]
    Tls(String),
    /// A connection to a server could not be opened: the server was not
    /// found or did not answer, or its certificate was rejected.
    #[error("network error: {detail} ({host}:{port})")]
    Connect {
        /// The server's host name as configured.
        host: String,
        /// The port.
        port: u16,
        /// What went wrong, grouped by what the user can do about it.
        problem: ConnectProblem,
        /// The underlying error's own text, for logs.
        detail: String,
    },
    /// The server refused the login.
    #[error("login failed: {0}")]
    Login(String),
    /// The server sent an IMAP error or something unparseable.
    #[error("IMAP error: {0}")]
    Imap(#[from] async_imap::error::Error),
    /// The server did not answer in time. The connection must be dropped.
    #[error("timed out after {seconds} s while {what}")]
    Timeout {
        /// What was being done.
        what: &'static str,
        /// The limit that passed.
        seconds: u64,
    },
    /// The SMTP connection failed or the server misbehaved.
    #[error("SMTP error: {0}")]
    Smtp(String),
    /// The server's behaviour broke an assumption of the sync engine.
    #[error("unexpected server behaviour: {0}")]
    Protocol(String),
    /// The local core failed.
    #[error(transparent)]
    Core(#[from] CoreError),
}

impl From<StoreError> for SyncError {
    /// Wrap a store error as a core error.
    fn from(e: StoreError) -> Self {
        SyncError::Core(CoreError::Store(e))
    }
}

/// Why a connection to a server could not be opened, grouped by what the
/// user can do about it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ConnectProblem {
    /// No address was found for the host name (or the Mac is offline).
    NoSuchHost,
    /// The server refused the connection on that port.
    Refused,
    /// Nothing answered in time.
    NoAnswer,
    /// The network could not carry the connection.
    Unreachable,
    /// Something answered, but not with TLS as expected on that port.
    NotSecure,
    /// The certificate is for other names than the configured host.
    CertificateName {
        /// The DNS names the certificate is for; empty when unknown.
        presented: Vec<String>,
    },
    /// The certificate's validity has ended.
    CertificateExpired,
    /// The certificate's validity has not begun.
    CertificateNotYetValid,
    /// The certificate was not issued by anyone the system trusts.
    CertificateUntrusted,
    /// The certificate was rejected for another reason.
    CertificateInvalid,
}

/// macOS's `errSecCertificateExpired`.
const MACOS_CERTIFICATE_EXPIRED: i64 = -67818;
/// macOS's `errSecCertificateNotValidYet`.
const MACOS_CERTIFICATE_NOT_VALID_YET: i64 = -67819;
/// macOS's `errSecNotTrusted`: no trusted issuer, as for a self-signed certificate.
const MACOS_NOT_TRUSTED: i64 = -67843;

/// The system's error code at the end of a certificate verdict.
///
/// Input: the text of a verdict the platform verifier has no kind for, which
/// it writes as the system's description (in the system's language), a colon
/// and the system's code. Returns the code, or `None` when the text does not
/// end in one.
fn platform_code(reason: &str) -> Option<i64> {
    reason.rsplit_once(": ")?.1.trim().parse().ok()
}

/// How many certificate names a message lists before summing up the rest.
const NAMES_SHOWN: usize = 3;

impl ConnectProblem {
    /// Group an I/O error from connecting or from the TLS handshake.
    ///
    /// Input: the error; one that wraps a rustls error is grouped by that.
    /// Returns the group.
    pub(crate) fn from_io(error: &io::Error) -> Self {
        if let Some(tls) = error.get_ref().and_then(|inner| inner.downcast_ref::<rustls::Error>()) {
            return Self::from_tls(tls);
        }
        // The standard library reports a failed name lookup with no kind of its own.
        if error.to_string().contains("failed to lookup address information") {
            return Self::NoSuchHost;
        }
        match error.kind() {
            io::ErrorKind::ConnectionRefused => Self::Refused,
            io::ErrorKind::TimedOut => Self::NoAnswer,
            io::ErrorKind::UnexpectedEof
            | io::ErrorKind::InvalidData
            | io::ErrorKind::ConnectionReset
            | io::ErrorKind::ConnectionAborted
            | io::ErrorKind::BrokenPipe => Self::NotSecure,
            // Deliberate fallback: the enum is non-exhaustive, and the rest
            // (no route, network down, address not available) are all a
            // network that cannot carry the connection.
            _ => Self::Unreachable,
        }
    }

    /// Group a TLS error from the handshake.
    ///
    /// Input: the error. Returns the certificate's problem when the
    /// certificate was rejected, [`ConnectProblem::NotSecure`] otherwise.
    pub(crate) fn from_tls(error: &rustls::Error) -> Self {
        match error {
            rustls::Error::InvalidCertificate(certificate) => match certificate {
                CertificateError::NotValidForName => Self::CertificateName { presented: Vec::new() },
                CertificateError::NotValidForNameContext { presented, .. } => {
                    Self::CertificateName { presented: presented.clone() }
                }
                CertificateError::Expired | CertificateError::ExpiredContext { .. } => Self::CertificateExpired,
                CertificateError::NotValidYet | CertificateError::NotValidYetContext { .. } => {
                    Self::CertificateNotYetValid
                }
                CertificateError::UnknownIssuer => Self::CertificateUntrusted,
                CertificateError::Other(reason) => match platform_code(&reason.0.to_string()) {
                    Some(MACOS_CERTIFICATE_EXPIRED) => Self::CertificateExpired,
                    Some(MACOS_CERTIFICATE_NOT_VALID_YET) => Self::CertificateNotYetValid,
                    Some(MACOS_NOT_TRUSTED) => Self::CertificateUntrusted,
                    // Deliberate fallback: the system has many more reasons,
                    // and some reasons carry no code at all.
                    Some(_) | None => Self::CertificateInvalid,
                },
                // Deliberate fallback: the enum is non-exhaustive; a bad
                // encoding, a revoked certificate, a wrong purpose and the
                // platform's own reasons read the same to the user.
                _ => Self::CertificateInvalid,
            },
            // Deliberate fallback: every other TLS error means the two sides
            // did not agree on an encrypted connection.
            _ => Self::NotSecure,
        }
    }

    /// The problem in plain words, with what to check.
    ///
    /// Inputs: the host and port that were tried. Returns one or two full
    /// sentences for the user, without protocol or library terms.
    pub fn plain_text(&self, host: &str, port: u16) -> String {
        match self {
            Self::NoSuchHost => {
                format!("No server was found at {host}. Check the server name and your internet connection.")
            }
            Self::Refused => format!("The server {host} refused the connection on port {port}. Check the port."),
            Self::NoAnswer => format!(
                "The server {host} did not answer on port {port}. Check the server name, the port and your internet connection."
            ),
            Self::Unreachable => format!("Could not connect to {host}. Check your internet connection."),
            Self::NotSecure => {
                format!("The server {host} did not set up a secure connection on port {port}. Check the port.")
            }
            Self::CertificateName { presented } if presented.is_empty() => {
                format!("The certificate of {host} is for a different name. Check the server name.")
            }
            Self::CertificateName { presented } => {
                let mut names = presented.iter().take(NAMES_SHOWN).cloned().collect::<Vec<_>>().join(", ");
                if presented.len() > NAMES_SHOWN {
                    names.push_str(&format!(" and {} more", presented.len() - NAMES_SHOWN));
                }
                format!("The certificate of {host} is for a different name: {names}. Check the server name.")
            }
            Self::CertificateExpired => {
                format!("The certificate of {host} has expired. Only the mail provider can renew it.")
            }
            Self::CertificateNotYetValid => {
                format!("The certificate of {host} is not valid yet. Check the date and time on this computer.")
            }
            Self::CertificateUntrusted => format!("The certificate of {host} is not trusted by this computer."),
            Self::CertificateInvalid => format!("The certificate of {host} could not be verified."),
        }
    }
}

impl SyncError {
    /// Say where a failure to open a connection happened.
    ///
    /// Inputs: the error from connecting or the TLS handshake, and the host
    /// and port that were tried. A network error, a TLS error and a passed
    /// time limit become [`SyncError::Connect`]; anything else is returned
    /// unchanged.
    pub(crate) fn while_connecting(self, host: &str, port: u16) -> SyncError {
        let problem = match &self {
            SyncError::Io(error) => ConnectProblem::from_io(error),
            SyncError::Timeout { .. } => ConnectProblem::NoAnswer,
            SyncError::Tls(_) => ConnectProblem::NotSecure,
            SyncError::Connect { .. }
            | SyncError::Login(_)
            | SyncError::Imap(_)
            | SyncError::Smtp(_)
            | SyncError::Protocol(_)
            | SyncError::Core(_) => return self,
        };
        let detail = match &self {
            SyncError::Io(error) => error.to_string(),
            // Deliberate fallback: the other errors grouped above have no
            // inner text apart from their own.
            _ => self.to_string(),
        };
        SyncError::Connect { host: host.to_string(), port, problem, detail }
    }

    /// The error in plain words for the user.
    ///
    /// Returns full sentences without protocol or library terms where the
    /// error is about the connection; a refused login, an SMTP failure and a
    /// local failure keep their own text, which carries the server's reply.
    pub fn plain_text(&self) -> String {
        match self {
            SyncError::Connect { host, port, problem, .. } => problem.plain_text(host, *port),
            SyncError::Io(_) => "The connection to the mail server was interrupted.".to_string(),
            SyncError::Tls(_) => "A secure connection could not be set up.".to_string(),
            SyncError::Timeout { .. } => "The mail server did not answer in time.".to_string(),
            SyncError::Imap(async_imap::error::Error::No(_) | async_imap::error::Error::Bad(_)) => {
                "The mail server refused the request.".to_string()
            }
            SyncError::Imap(async_imap::error::Error::Io(_) | async_imap::error::Error::ConnectionLost) => {
                "The connection to the mail server was interrupted.".to_string()
            }
            // Deliberate fallback: async-imap's enum is non-exhaustive; the
            // rest are replies that could not be read.
            SyncError::Imap(_) | SyncError::Protocol(_) => {
                "The mail server sent an answer that could not be read.".to_string()
            }
            SyncError::Login(_) | SyncError::Smtp(_) | SyncError::Core(_) => self.to_string(),
        }
    }
}

/// Result alias used across the sync engine.
pub type Result<T> = std::result::Result<T, SyncError>;

#[cfg(test)]
mod tests {
    use super::*;

    /// A handshake error as tokio-rustls returns it.
    fn handshake(error: rustls::Error) -> SyncError {
        SyncError::Io(io::Error::new(io::ErrorKind::InvalidData, error))
    }

    #[test]
    fn a_certificate_for_another_name_says_which_names_it_is_for() {
        let expected = rustls::pki_types::ServerName::try_from("imap.example.org").unwrap();
        let presented = vec!["mail.host.example".to_string(), "*.host.example".to_string()];
        let error = handshake(rustls::Error::InvalidCertificate(CertificateError::NotValidForNameContext {
            expected,
            presented,
        }))
        .while_connecting("imap.example.org", 993);
        assert_eq!(
            error.plain_text(),
            "The certificate of imap.example.org is for a different name: mail.host.example, *.host.example. \
             Check the server name."
        );
        assert!(error.to_string().starts_with("network error: "), "{error}");

        let unnamed = handshake(rustls::Error::InvalidCertificate(CertificateError::NotValidForName))
            .while_connecting("imap.example.org", 993);
        assert_eq!(
            unnamed.plain_text(),
            "The certificate of imap.example.org is for a different name. Check the server name."
        );

        let many = ConnectProblem::CertificateName { presented: (1..=5).map(|n| format!("m{n}.example")).collect() };
        assert_eq!(
            many.plain_text("a.example", 993),
            "The certificate of a.example is for a different name: m1.example, m2.example, m3.example and 2 more. \
             Check the server name."
        );
    }

    #[test]
    fn connection_failures_are_grouped_by_what_to_check() {
        let problem = |error: SyncError| match error.while_connecting("h.example", 993) {
            SyncError::Connect { problem, .. } => problem,
            other => panic!("not a connection failure: {other:?}"),
        };
        assert_eq!(problem(SyncError::Io(io::ErrorKind::ConnectionRefused.into())), ConnectProblem::Refused);
        assert_eq!(problem(SyncError::Io(io::ErrorKind::UnexpectedEof.into())), ConnectProblem::NotSecure);
        assert_eq!(problem(SyncError::Io(io::ErrorKind::NetworkUnreachable.into())), ConnectProblem::Unreachable);
        assert_eq!(
            problem(SyncError::Io(io::Error::other(
                "failed to lookup address information: nodename nor servname provided"
            ))),
            ConnectProblem::NoSuchHost
        );
        assert_eq!(problem(SyncError::Timeout { what: "connecting", seconds: 30 }), ConnectProblem::NoAnswer);
        assert_eq!(
            problem(handshake(rustls::Error::InvalidCertificate(CertificateError::Expired))),
            ConnectProblem::CertificateExpired
        );
        assert_eq!(
            problem(handshake(rustls::Error::InvalidCertificate(CertificateError::UnknownIssuer))),
            ConnectProblem::CertificateUntrusted
        );
        // macOS reports these only as its own description and code.
        let system = |text: &str| {
            let reason: Box<dyn std::error::Error + Send + Sync> = text.into();
            handshake(rustls::Error::InvalidCertificate(CertificateError::Other(rustls::OtherError(reason.into()))))
        };
        assert_eq!(
            problem(system("“*.host.example” certificate is expired: -67818")),
            ConnectProblem::CertificateExpired
        );
        assert_eq!(
            problem(system("“*.host.example” certificate is not valid yet: -67819")),
            ConnectProblem::CertificateNotYetValid
        );
        assert_eq!(
            problem(system("“*.host.example” certificate is not trusted: -67843")),
            ConnectProblem::CertificateUntrusted
        );
        assert_eq!(problem(system("something else: -67808")), ConnectProblem::CertificateInvalid);
        assert_eq!(problem(system("no code here")), ConnectProblem::CertificateInvalid);
        assert_eq!(problem(handshake(rustls::Error::DecryptError)), ConnectProblem::NotSecure);
        // A refused login is not about the connection and stays as it is.
        assert!(matches!(SyncError::Login("no".into()).while_connecting("h.example", 993), SyncError::Login(_)));
    }

    #[test]
    fn plain_texts_have_no_library_terms() {
        let texts = [
            ConnectProblem::NoSuchHost,
            ConnectProblem::Refused,
            ConnectProblem::NoAnswer,
            ConnectProblem::Unreachable,
            ConnectProblem::NotSecure,
            ConnectProblem::CertificateExpired,
            ConnectProblem::CertificateNotYetValid,
            ConnectProblem::CertificateUntrusted,
            ConnectProblem::CertificateInvalid,
        ]
        .map(|problem| problem.plain_text("h.example", 465));
        for text in texts {
            assert!(text.contains("h.example") && text.ends_with('.'), "{text}");
            for term in ["TLS", "IMAP", "SMTP", "error", "peer", "NotValid"] {
                assert!(!text.contains(term), "{text}");
            }
        }
    }
}
