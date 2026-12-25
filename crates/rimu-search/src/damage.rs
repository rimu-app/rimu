//! Telling a damaged index from one that is only unavailable, and clearing
//! its directory.
//!
//! The index can be built again from the store, so a damaged one is thrown
//! away. One that another process has open, or that cannot be read or
//! written for now, must be left alone.

use std::io::{Error as IoError, ErrorKind};
use std::path::Path;

use tantivy::directory::error::{OpenDirectoryError, OpenReadError};
use tantivy::directory::{Directory, MmapDirectory, INDEX_WRITER_LOCK, META_LOCK};
use tantivy::TantivyError;

/// Whether opening the index failed because its files are damaged.
///
/// Input: the error of opening the index, its writer or its reader. Returns
/// true when a file is missing, cut short, holds something else, or was
/// written by a Tantivy version this one cannot read. Returns false for
/// everything a rebuild would not help with: a lock held elsewhere, no
/// permission, a full disk, too many open files, and faults of the program.
pub(crate) fn is_damage(error: &TantivyError) -> bool {
    match error {
        TantivyError::DataCorruption(_) | TantivyError::IncompatibleIndex(_) => true,
        TantivyError::OpenReadError(OpenReadError::FileDoesNotExist(_) | OpenReadError::IncompatibleIndex(_)) => true,
        TantivyError::OpenReadError(OpenReadError::IoError { io_error, .. }) => is_bad_content(io_error),
        TantivyError::IoError(io_error) => is_bad_content(io_error),
        TantivyError::OpenDirectoryError(
            OpenDirectoryError::DoesNotExist(_)
            | OpenDirectoryError::NotADirectory(_)
            | OpenDirectoryError::FailedToCreateTempDir(_)
            | OpenDirectoryError::IoError { .. },
        ) => false,
        TantivyError::AggregationError(_)
        | TantivyError::OpenWriteError(_)
        | TantivyError::IndexAlreadyExists
        | TantivyError::LockFailure(..)
        | TantivyError::Poisoned
        | TantivyError::FieldNotFound(_)
        | TantivyError::InvalidArgument(_)
        | TantivyError::ErrorInThread(_)
        | TantivyError::IndexBuilderMissingArgument(_)
        | TantivyError::SchemaError(_)
        | TantivyError::SystemError(_)
        | TantivyError::InternalError(_)
        | TantivyError::DeserializeError(_)
        | TantivyError::MissingPlugin(_)
        | TantivyError::ConflictingPlugins(_)
        | TantivyError::UnexpectedPlugin(_) => false,
    }
}

/// Whether opening the index failed because another process has it open.
///
/// Input: the error of [`crate::SearchIndex::open`]. Returns true for a lock
/// held elsewhere, whatever the error was wrapped in.
pub fn is_in_use(error: &anyhow::Error) -> bool {
    use tantivy::directory::error::LockError;
    error.chain().any(|cause| {
        matches!(cause.downcast_ref::<TantivyError>(), Some(TantivyError::LockFailure(LockError::LockBusy, _)))
    })
}

/// Whether some process has the index in a directory open.
///
/// Input: the index directory. Returns false when there is none or it cannot
/// be looked at; nothing in it is changed.
pub fn index_in_use(dir: &Path) -> bool {
    use tantivy::directory::error::LockError;
    if !dir.is_dir() {
        return false;
    }
    let Ok(directory) = MmapDirectory::open(dir) else { return false };
    let locked = directory.acquire_lock(&INDEX_WRITER_LOCK);
    matches!(locked, Err(LockError::LockBusy))
}

/// Whether an I/O error is Tantivy's word for a file with bad content.
///
/// Input: the error. Tantivy reports a file that is too short or has no
/// valid footer with one of two kinds. The other kinds come from the system,
/// which may add new ones: none of them says that the content is bad.
fn is_bad_content(error: &IoError) -> bool {
    matches!(error.kind(), ErrorKind::UnexpectedEof | ErrorKind::InvalidData)
}

/// Delete an index's files, keeping the directory and its lock files.
///
/// Input: the index directory. The writer lock is held meanwhile, so an
/// index another process has open is not touched. Returns
/// [`TantivyError::LockFailure`] in that case, or the first I/O error.
pub(crate) fn clear(dir: &Path) -> tantivy::Result<()> {
    let directory = MmapDirectory::open(dir)?;
    let _lock = directory.acquire_lock(&INDEX_WRITER_LOCK).map_err(|error| TantivyError::LockFailure(error, None))?;
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let name = entry.file_name();
        if name == INDEX_WRITER_LOCK.filepath.as_os_str() || name == META_LOCK.filepath.as_os_str() {
            continue;
        }
        if entry.file_type()?.is_dir() {
            std::fs::remove_dir_all(entry.path())?;
        } else {
            std::fs::remove_file(entry.path())?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;
    use std::sync::Arc;

    use tantivy::directory::error::LockError;

    use super::*;

    /// Trouble with the machine does not count as damage, wherever Tantivy
    /// reports it; bad content does.
    #[test]
    fn only_bad_files_count_as_damage() {
        let read =
            |error: IoError| TantivyError::OpenReadError(OpenReadError::wrap_io_error(error, PathBuf::from("a.term")));
        let (not_allowed, too_many_files, disk_full, read_failed) = (13, 24, 28, 5);
        for code in [not_allowed, too_many_files, disk_full, read_failed] {
            assert!(!is_damage(&read(IoError::from_raw_os_error(code))), "{code}");
            assert!(!is_damage(&TantivyError::IoError(Arc::new(IoError::from_raw_os_error(code)))), "{code}");
        }
        assert!(!is_damage(&TantivyError::LockFailure(LockError::LockBusy, None)));
        assert!(is_damage(&read(IoError::new(ErrorKind::InvalidData, "Footer magic byte mismatch"))));
        assert!(is_damage(&TantivyError::OpenReadError(OpenReadError::FileDoesNotExist("a.term".into()))));
    }
}
