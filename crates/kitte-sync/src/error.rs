//! The sync engine's error type.

use kitte_core::CoreError;
use kitte_store::StoreError;

/// Anything that can go wrong while syncing.
#[derive(Debug, thiserror::Error)]
pub enum SyncError {
    /// The network connection failed.
    #[error("network error: {0}")]
    Io(#[from] std::io::Error),
    /// TLS could not be set up or the server's certificate was rejected.
    #[error("TLS error: {0}")]
    Tls(String),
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

/// Result alias used across the sync engine.
pub type Result<T> = std::result::Result<T, SyncError>;
