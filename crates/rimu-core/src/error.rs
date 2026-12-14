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
    /// The message offers no unsubscribe method of the kind asked for, or
    /// it does not qualify for an unsubscribe offer at all.
    #[error("the message offers no way to unsubscribe like this")]
    NoUnsubscribe,
    /// The one-click unsubscribe request was refused or failed; nothing was
    /// recorded.
    #[error("unsubscribing failed: {0}")]
    Unsubscribe(#[source] rimu_net::PostError),
    /// Only a conversation with mail in an Inbox can be snoozed.
    #[error("only a conversation in the Inbox can be snoozed")]
    NotInInbox,
    /// The message holds no invitation the user can answer: none at all, a
    /// cancelled event, or one whose card is read-only.
    #[error("this invitation cannot be answered")]
    InviteNotAnswerable,
    /// A folder cannot be created, renamed or deleted as asked; nothing was
    /// sent to the server (or the server refused it for this reason).
    #[error(transparent)]
    Folder(#[from] crate::mailbox_admin::FolderRefusal),
}

/// Result alias used across the core.
pub type Result<T> = std::result::Result<T, CoreError>;
