//! The error type Swift sees.

use rimu_core::CoreError;
use rimu_logo::LogoError;
use rimu_store::StoreError;
use rimu_sync::SyncError;

/// An error from the core, grouped by what the UI should do about it.
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum RimuError {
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

impl From<StoreError> for RimuError {
    /// Group a store error.
    fn from(e: StoreError) -> Self {
        let message = e.to_string();
        match e {
            StoreError::NotFound(_) => RimuError::NotFound { message },
            StoreError::MovePending => RimuError::Invalid { message },
            StoreError::Sqlite(_)
            | StoreError::Io { .. }
            | StoreError::SchemaTooNew { .. }
            | StoreError::Corrupt(_) => RimuError::Storage { message },
        }
    }
}

impl From<CoreError> for RimuError {
    /// Group a core error.
    fn from(e: CoreError) -> Self {
        let message = e.to_string();
        match e {
            CoreError::Store(store) => store.into(),
            CoreError::Search(_) => RimuError::Storage { message },
            CoreError::NoSuchRole(_)
            | CoreError::DifferentAccounts
            | CoreError::NoRecipients
            | CoreError::NotAMessage
            | CoreError::AlreadySending
            | CoreError::NoUnsubscribe
            | CoreError::NotInInbox
            | CoreError::InviteNotAnswerable => RimuError::Invalid { message },
            // A refused link will be refused again; a failed request or a
            // status other than 2xx may work later, like a failed download.
            CoreError::Unsubscribe(post) => match post {
                rimu_net::PostError::Refused(_) => RimuError::Invalid { message },
                rimu_net::PostError::Status(_) | rimu_net::PostError::Network(_) => RimuError::Network { message },
            },
        }
    }
}

impl From<SyncError> for RimuError {
    /// Group a sync error.
    fn from(e: SyncError) -> Self {
        // Plain words for the user; the raw text is in the log.
        let message = e.plain_text();
        match e {
            SyncError::Core(core) => core.into(),
            SyncError::Login(_) => RimuError::Login { message },
            SyncError::Io(_)
            | SyncError::Tls(_)
            | SyncError::Connect { .. }
            | SyncError::Imap(_)
            | SyncError::Timeout { .. }
            | SyncError::Smtp(_)
            | SyncError::Protocol(_) => RimuError::Network { message },
        }
    }
}

impl From<LogoError> for RimuError {
    /// Group a sender logo error.
    fn from(e: LogoError) -> Self {
        match e {
            LogoError::Invalid(message) => RimuError::Invalid { message },
            LogoError::Store(store) => store.into(),
        }
    }
}
