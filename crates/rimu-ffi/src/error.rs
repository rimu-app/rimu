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
    /// A message would go out from another address than the editor showed
    /// at Send, or without the signature it showed. Nothing was queued
    /// and the saved draft is as it was.
    #[error("{message}")]
    SenderChanged {
        /// "the sender changed since Send was pressed".
        message: String,
    },
    /// The folder is a special folder of the mail service (Inbox, Sent,
    /// Drafts, Trash, Spam, Archive, All Mail, Gmail's own labels), or has
    /// one below it, and is not renamed, moved or deleted; on Gmail nothing is
    /// created inside one or moved into one. Nothing was sent.
    #[error("{message}")]
    MailboxProtected {
        /// "this is a special folder of the mail service".
        message: String,
    },
    /// A queued change or a message waiting for its server copy still
    /// involves the folder or one below it; try again once it is sent.
    /// Nothing was sent or dropped.
    #[error("{message}")]
    MailboxBusy {
        /// "this folder has changes that are still being sent".
        message: String,
    },
    /// The folder name cannot be used. Nothing was sent.
    #[error("{message}")]
    MailboxNameInvalid {
        /// What is wrong with it.
        reason: MailboxNameProblem,
        /// The problem in words, e.g. "a folder name cannot contain “/”".
        message: String,
    },
    /// A folder of that name already exists in the same place (in the
    /// store, or the server said so).
    #[error("{message}")]
    MailboxExists {
        /// "a folder with this name already exists here".
        message: String,
    },
    /// The folder would be moved into itself or a folder inside it. Nothing
    /// was sent.
    #[error("{message}")]
    MailboxIntoItself {
        /// "a folder cannot be moved into itself".
        message: String,
    },
}

/// Why a folder name was refused ([`RimuError::MailboxNameInvalid`]).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum MailboxNameProblem {
    /// Nothing but spaces.
    Empty,
    /// It contains the server's hierarchy delimiter.
    ContainsDelimiter {
        /// The delimiter ("/" or ".").
        delimiter: String,
    },
    /// It contains a control character (a line break, a tab).
    ControlCharacter,
}

impl From<rimu_core::MailboxNameProblem> for MailboxNameProblem {
    /// Carry a refused name's problem across the bridge.
    ///
    /// Input: the core's problem. Returns the bridge's.
    fn from(problem: rimu_core::MailboxNameProblem) -> Self {
        match problem {
            rimu_core::MailboxNameProblem::Empty => MailboxNameProblem::Empty,
            rimu_core::MailboxNameProblem::ContainsDelimiter(delimiter) => {
                MailboxNameProblem::ContainsDelimiter { delimiter: delimiter.to_string() }
            }
            rimu_core::MailboxNameProblem::ControlCharacter => MailboxNameProblem::ControlCharacter,
        }
    }
}

impl From<rimu_core::FolderRefusal> for RimuError {
    /// Turn a refused folder change into its own case.
    ///
    /// Input: the refusal. Returns the error, with the refusal's words.
    fn from(refusal: rimu_core::FolderRefusal) -> Self {
        let message = refusal.to_string();
        match refusal {
            rimu_core::FolderRefusal::Protected => RimuError::MailboxProtected { message },
            rimu_core::FolderRefusal::Busy => RimuError::MailboxBusy { message },
            rimu_core::FolderRefusal::NameInvalid(problem) => {
                RimuError::MailboxNameInvalid { reason: problem.into(), message }
            }
            rimu_core::FolderRefusal::Exists => RimuError::MailboxExists { message },
            rimu_core::FolderRefusal::IntoItself => RimuError::MailboxIntoItself { message },
        }
    }
}

impl From<StoreError> for RimuError {
    /// Group a store error.
    fn from(e: StoreError) -> Self {
        let message = e.to_string();
        match e {
            StoreError::NotFound(_) => RimuError::NotFound { message },
            StoreError::MovePending | StoreError::NotDeletable => RimuError::Invalid { message },
            StoreError::Sqlite(_)
            | StoreError::Io { .. }
            | StoreError::SchemaTooNew { .. }
            | StoreError::Damaged(_)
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
            | CoreError::InviteNotAnswerable
            | CoreError::SigningUnavailable(_)
            | CoreError::CannotEncrypt(_) => RimuError::Invalid { message },
            CoreError::SenderChanged => RimuError::SenderChanged { message },
            CoreError::Folder(refusal) => refusal.into(),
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
