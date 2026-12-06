//! Directories only their owner can enter.
//!
//! The data directory holds mail, the search indexes and, for the CLI, the
//! account secrets. On Unix it is created with mode 0700 and tightened to it
//! when found more open, so other users on the machine cannot read it. Only
//! the directories themselves are changed: everything inside is reached
//! through them, so the files (hundreds of thousands of message files) are
//! never walked. Elsewhere these are plain directory operations.

use std::path::Path;

use crate::error::{Result, StoreError};

/// Create a directory that only its owner can enter, unless it exists.
///
/// Input: the directory. Missing parents are created with the usual mode;
/// the directory itself gets 0700 on Unix. An existing directory is left as
/// it is (see [`restrict_to_owner`]). Returns an error when it cannot be
/// created or the path is taken by something that is not a directory.
pub fn create_private_dir(dir: &Path) -> Result<()> {
    if let Some(parent) = dir.parent().filter(|parent| !parent.as_os_str().is_empty()) {
        std::fs::create_dir_all(parent).map_err(|e| StoreError::io(parent, e))?;
    }
    let mut builder = std::fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    match builder.create(dir) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists && dir.is_dir() => Ok(()),
        Err(e) => Err(StoreError::io(dir, e)),
    }
}

/// Take away every access to a directory by its group and other users.
///
/// Input: an existing directory that Rimu owns (never a parent the user
/// chose, such as a home folder). On Unix a mode with any group or other
/// bit becomes 0700; a private one is left alone. Elsewhere nothing
/// changes. Returns whether the mode was changed, or an error when it could
/// not be read or set.
pub fn restrict_to_owner(dir: &Path) -> Result<bool> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(dir).map_err(|e| StoreError::io(dir, e))?.permissions().mode();
        if mode & 0o077 == 0 {
            return Ok(false);
        }
        std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700)).map_err(|e| StoreError::io(dir, e))?;
        Ok(true)
    }
    #[cfg(not(unix))]
    {
        let _ = dir;
        Ok(false)
    }
}
