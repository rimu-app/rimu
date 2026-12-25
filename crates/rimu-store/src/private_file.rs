//! Writing a file whole and for its owner only.

use std::fs::File;
use std::io::{BufWriter, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

/// Write a file through a temporary one beside it.
///
/// Inputs: the path, what writes the content, and a check of the finished
/// file, given the temporary path. On Unix only the owner can read it. The
/// bytes are on the disk before the file takes its name, and whatever had
/// the name stays until then. On an error of either closure nothing is left
/// behind. `wrap` turns an I/O error into the caller's own.
pub(crate) fn write_private<E>(
    path: &Path,
    write: impl FnOnce(&mut dyn Write) -> std::io::Result<()>,
    check: impl FnOnce(&Path) -> Result<(), E>,
    wrap: impl Fn(std::io::Error) -> E,
) -> Result<(), E> {
    static WRITES: AtomicU64 = AtomicU64::new(0);
    let name = path.file_name().and_then(|name| name.to_str()).unwrap_or("file");
    let number = WRITES.fetch_add(1, Ordering::Relaxed);
    let tmp: PathBuf = path.with_file_name(format!(".{name}.{}.{number}.tmp", std::process::id()));
    let written = || -> std::io::Result<()> {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let mut out = BufWriter::new(options.open(&tmp)?);
        write(&mut out)?;
        out.into_inner().map_err(|e| e.into_error())?.sync_all()
    };
    let result = written()
        .map_err(&wrap)
        .and_then(|()| check(&tmp))
        .and_then(|()| std::fs::rename(&tmp, path).map_err(&wrap));
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
        return result;
    }
    sync_dir(path);
    Ok(())
}

/// Make the names in a file's directory last through a power cut, as far as
/// the system does that.
///
/// Input: a file in the directory.
pub(crate) fn sync_dir(path: &Path) {
    if let Some(dir) = path.parent() {
        // Best effort: not every file system syncs directories.
        let _ = File::open(dir).and_then(|dir| dir.sync_all());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A full disk while writing leaves the old file and no temporary one.
    #[test]
    fn a_failed_write_leaves_what_was_there() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("a");
        std::fs::write(&path, b"old").unwrap();
        let full = |out: &mut dyn Write| {
            out.write_all(b"half")?;
            Err(std::io::Error::from_raw_os_error(28))
        };
        let error = write_private(&path, full, |_| Ok(()), |e| e).unwrap_err();
        assert_eq!(error.kind(), std::io::ErrorKind::StorageFull);
        let refused = write_private(&path, |out| out.write_all(b"new"), |_| Err(std::io::Error::other("x")), |e| e);
        assert!(refused.is_err());
        assert_eq!(std::fs::read(&path).unwrap(), b"old");
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
        write_private(&path, |out| out.write_all(b"new"), |_| Ok(()), |e: std::io::Error| e).unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), b"new");
    }

    #[cfg(unix)]
    #[test]
    fn the_file_is_for_its_owner_only() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("a");
        write_private(&path, |out| out.write_all(b"x"), |_| Ok(()), |e: std::io::Error| e).unwrap();
        assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600);
    }
}
