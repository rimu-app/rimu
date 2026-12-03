//! Where Kitte keeps its data.

use std::path::PathBuf;

use anyhow::Context;

/// Pick the data directory.
///
/// Input: an explicit directory from `--data` or `KITTE_DATA`, if given.
/// Otherwise the platform default is used: `~/Library/Application
/// Support/Kitte` on macOS, `$XDG_DATA_HOME/kitte` or `~/.local/share/kitte`
/// elsewhere. Returns the path, or an error when no home directory is known.
pub fn data_dir(explicit: Option<PathBuf>) -> anyhow::Result<PathBuf> {
    if let Some(dir) = explicit {
        return Ok(dir);
    }
    let home = std::env::var_os("HOME").map(PathBuf::from).context("HOME is not set; pass --data")?;
    if cfg!(target_os = "macos") {
        return Ok(home.join("Library/Application Support/Kitte"));
    }
    match std::env::var_os("XDG_DATA_HOME") {
        Some(xdg) if !xdg.is_empty() => Ok(PathBuf::from(xdg).join("kitte")),
        Some(_) | None => Ok(home.join(".local/share/kitte")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn explicit_directory_wins() {
        assert_eq!(data_dir(Some(PathBuf::from("/tmp/x"))).unwrap(), PathBuf::from("/tmp/x"));
    }
}
