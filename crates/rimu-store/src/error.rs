//! The store's error type.

use std::path::PathBuf;

/// Anything that can go wrong in the store.
#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    /// SQLite reported an error.
    #[error("database error: {0}")]
    Sqlite(#[from] rusqlite::Error),
    /// A file operation failed.
    #[error("I/O error on {path}: {source}")]
    Io {
        /// The file or directory involved.
        path: PathBuf,
        /// The underlying error.
        source: std::io::Error,
    },
    /// The database was written by a newer version of Rimu.
    #[error("database schema version {found} is newer than supported version {supported}")]
    SchemaTooNew {
        /// Version found in the file.
        found: u32,
        /// Highest version this build understands.
        supported: u32,
    },
    /// A row that the caller referred to does not exist.
    #[error("{0} not found")]
    NotFound(&'static str),
    /// The copy was moved locally and the server has not confirmed it yet,
    /// so it has no server-side identity to act on.
    #[error("the message is still being moved; try again once the move has synced")]
    MovePending,
    /// Deleting for good was asked for a mailbox that is not Trash or Spam.
    #[error("only mail in Trash or Spam can be deleted for good")]
    NotDeletable,
    /// The database's content is damaged, found by Rimu's own checks. SQLite
    /// reports damage as [`StoreError::Sqlite`]; [`StoreError::problem`]
    /// tells either.
    #[error("the database is damaged: {0}")]
    Damaged(String),
    /// A stored value could not be interpreted.
    #[error("corrupt value in database: {0}")]
    Corrupt(String),
}

/// Result alias used across the store.
pub type Result<T> = std::result::Result<T, StoreError>;

impl StoreError {
    /// The data is being used by another process.
    ///
    /// Input: what is in use, in words. Returns the error SQLite gives for a
    /// locked database, which [`StoreError::problem`] knows.
    pub fn in_use(what: &str) -> Self {
        let busy = rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_BUSY);
        StoreError::Sqlite(rusqlite::Error::SqliteFailure(busy, Some(what.to_string())))
    }

    /// Wrap an I/O error with the path it happened on.
    ///
    /// Inputs: the path and the error. Returns the [`StoreError::Io`] value.
    pub(crate) fn io(path: impl Into<PathBuf>, source: std::io::Error) -> Self {
        StoreError::Io { path: path.into(), source }
    }
}
