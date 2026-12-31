//! The core's error type.

use rimu_store::{StoreError, StoreProblem};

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
    /// A message from an account that signs its mail cannot be queued:
    /// no certificate or key the core holds names the sending address,
    /// and they were not read in this run or reading them failed, so
    /// there may be one. Sending it unsigned would be a guess.
    #[error("{}", signing_unavailable(.0))]
    SigningUnavailable(rimu_store::OutgoingSigning),
    /// A message would go out from another address than the user was
    /// shown at Send, or without the signature shown; nothing was queued.
    #[error("the sender changed since Send was pressed")]
    SenderChanged,
    /// A message that is to be encrypted cannot be: somebody has no key, the
    /// sender's own cannot be used, or there is a Bcc. Nothing was queued.
    #[error("{}", .0.reason())]
    CannotEncrypt(crate::outgoing_encryption::EncryptionFailure),
    /// A folder cannot be created, renamed, moved or deleted as asked; nothing was
    /// sent to the server (or the server refused it for this reason).
    #[error(transparent)]
    Folder(#[from] crate::mailbox_admin::FolderRefusal),
}

impl CoreError {
    /// What kind of trouble with the stored data or the disk an error is.
    ///
    /// Returns the problem, or `None` for an error that is about one request
    /// or of no known kind. A search index another process has open means
    /// that the whole data directory is in use. A damaged index never shows
    /// up here: it is made again from the store.
    pub fn problem(&self) -> Option<StoreProblem> {
        match self {
            CoreError::Store(error) => error.problem(),
            CoreError::Search(error) if rimu_search::is_in_use(error) => Some(StoreProblem::InUse),
            CoreError::Search(error) => {
                error.chain().find_map(|cause| cause.downcast_ref::<std::io::Error>().and_then(StoreProblem::of_io))
            }
            CoreError::NoSuchRole(_)
            | CoreError::DifferentAccounts
            | CoreError::NoRecipients
            | CoreError::NotAMessage
            | CoreError::AlreadySending
            | CoreError::NoUnsubscribe
            | CoreError::Unsubscribe(_)
            | CoreError::NotInInbox
            | CoreError::InviteNotAnswerable
            | CoreError::SigningUnavailable(_)
            | CoreError::SenderChanged
            | CoreError::CannotEncrypt(_)
            | CoreError::Folder(_) => None,
        }
    }
}

/// The text of [`CoreError::SigningUnavailable`].
///
/// Input: the account's way of signing. Returns a sentence for the user.
fn signing_unavailable(way: &rimu_store::OutgoingSigning) -> &'static str {
    match way {
        rimu_store::OutgoingSigning::Smime => {
            "The S/MIME certificates could not be read, so the message cannot be signed"
        }
        rimu_store::OutgoingSigning::Pgp => "The PGP keys could not be read, so the message cannot be signed",
    }
}

/// Result alias used across the core.
pub type Result<T> = std::result::Result<T, CoreError>;
