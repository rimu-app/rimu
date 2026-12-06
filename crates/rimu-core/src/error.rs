//! The core's error type.

use rimu_store::StoreError;

/// Anything that can go wrong in a core operation.
#[derive(Debug, thiserror::Error)]
pub enum CoreError {
    /// The local store failed.
    #[error(transparent)]
    Store(#[from] StoreError),
    /// The search index failed.
    #[error("search index error: {0}")]
    Search(#[source] anyhow::Error),
    /// The account has no mailbox for the requested purpose.
    #[error("the account has no {0} mailbox")]
    NoSuchRole(&'static str),
    /// A move was asked between mailboxes of two different accounts.
    #[error("the two mailboxes belong to different accounts")]
    DifferentAccounts,
    /// A draft has nobody to go to.
    #[error("the message has no recipients")]
    NoRecipients,
    /// Downloaded bytes could not be parsed as a message.
    #[error("not a mail message")]
    NotAMessage,
    /// An outgoing message is being handed to the SMTP server and can no
    /// longer be taken back.
    #[error("the message is already being sent")]
    AlreadySending,
}

/// Result alias used across the core.
pub type Result<T> = std::result::Result<T, CoreError>;
