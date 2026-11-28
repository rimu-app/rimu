//! The core's error type.

use shide_store::StoreError;

/// Anything that can go wrong in a core operation.
#[derive(Debug, thiserror::Error)]
pub enum CoreError {
    /// The local store failed.
    #[error(transparent)]
    Store(#[from] StoreError),
    /// The search index failed.
    #[error("search index error: {0}")]
    Search(#[source] anyhow::Error),
    /// Downloaded bytes could not be parsed as a message.
    #[error("not a mail message")]
    NotAMessage,
}

/// Result alias used across the core.
pub type Result<T> = std::result::Result<T, CoreError>;
