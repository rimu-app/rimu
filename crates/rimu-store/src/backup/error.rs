//! What can go wrong with backups and recovery.

use std::path::Path;

use crate::error::StoreError;

/// Why a backup could not be written, read or put back, or why a recovery
/// was refused.
#[derive(Debug, thiserror::Error)]
pub enum BackupError {
    /// The store or a file operation failed.
    #[error(transparent)]
    Store(#[from] StoreError),
    /// The file is no backup of Rimu's.
    #[error("this file is not a Rimu backup")]
    NotABackup,
    /// The file was written by a newer version of Rimu.
    #[error("this backup was made by a newer version of Rimu")]
    TooNew {
        /// The file's format version.
        found: u32,
        /// The newest version this build reads.
        supported: u32,
    },
    /// The file is cut off or was changed; nothing in it is used.
    #[error("this backup is damaged: {0}")]
    Damaged(String),
    /// The file holds more than a backup may ([`super::format`] has the limits).
    #[error("this backup is too large")]
    TooLarge,
    /// There is nothing to back up: no account, template or list.
    #[error("there is nothing to back up yet")]
    NothingToBackUp,
    /// Recovery was asked for a database that is in order.
    #[error("the database is not damaged")]
    NotDamaged,
}

impl BackupError {
    /// Wrap an I/O error with the path it happened on.
    ///
    /// Inputs: the path and the error. Returns the error.
    pub(super) fn io(path: &Path, source: std::io::Error) -> Self {
        BackupError::Store(StoreError::io(path, source))
    }
}
