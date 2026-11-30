//! The error type Swift sees.

use shide_core::CoreError;
use shide_logo::LogoError;
use shide_store::StoreError;
use shide_sync::SyncError;

/// An error from the core, grouped by what the UI should do about it.
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum ShideError {
    /// The thing asked for does not exist (any more).
    #[error("{message}")]
    NotFound {
        /// Human-readable detail.
        message: String,
    },
    /// The server refused the user name or password.
    #[error("{message}")]
    Login {
        /// Human-readable detail.
        message: String,
    },
    /// The network or the server failed; trying again later may work.
    #[error("{message}")]
    Network {
        /// Human-readable detail.
        message: String,
    },
    /// The request cannot be carried out as given.
    #[error("{message}")]
    Invalid {
        /// Human-readable detail.
        message: String,
    },
    /// Local storage or the search index failed.
    #[error("{message}")]
    Storage {
        /// Human-readable detail.
        message: String,
    },
}

impl From<StoreError> for ShideError {
    /// Group a store error.
    fn from(e: StoreError) -> Self {
        let message = e.to_string();
        match e {
            StoreError::NotFound(_) => ShideError::NotFound { message },
            StoreError::MovePending => ShideError::Invalid { message },
            StoreError::Sqlite(_)
            | StoreError::Io { .. }
            | StoreError::SchemaTooNew { .. }
            | StoreError::Corrupt(_) => ShideError::Storage { message },
        }
    }
}

impl From<CoreError> for ShideError {
    /// Group a core error.
    fn from(e: CoreError) -> Self {
        let message = e.to_string();
        match e {
            CoreError::Store(store) => store.into(),
            CoreError::Search(_) => ShideError::Storage { message },
            CoreError::NoSuchRole(_)
            | CoreError::DifferentAccounts
            | CoreError::NoRecipients
            | CoreError::NotAMessage => ShideError::Invalid { message },
        }
    }
}

impl From<SyncError> for ShideError {
    /// Group a sync error.
    fn from(e: SyncError) -> Self {
        let message = e.to_string();
        match e {
            SyncError::Core(core) => core.into(),
            SyncError::Login(_) => ShideError::Login { message },
            SyncError::Io(_)
            | SyncError::Tls(_)
            | SyncError::Imap(_)
            | SyncError::Timeout { .. }
            | SyncError::Smtp(_)
            | SyncError::Protocol(_) => ShideError::Network { message },
        }
    }
}

impl From<LogoError> for ShideError {
    /// Group a sender logo error.
    fn from(e: LogoError) -> Self {
        match e {
            LogoError::Invalid(message) => ShideError::Invalid { message },
            LogoError::Store(store) => store.into(),
        }
    }
}
