//! Where Rimu keeps its data.

use std::path::PathBuf;

use anyhow::Context;

/// Pick the data directory.
///
/// Input: an explicit directory from `--data` or `RIMU_DATA`, if given.
/// Otherwise the platform default is used: `~/Library/Application Support/Rimu`
/// on macOS, `$XDG_DATA_HOME/rimu` or `~/.local/share/rimu` elsewhere.
/// Returns the path, or an error when no home directory is known.
pub fn data_dir(explicit: Option<PathBuf>) -> anyhow::Result<PathBuf> {
    resolve(explicit, &|name| std::env::var_os(name).map(PathBuf::from))
}

/// [`data_dir`] with the environment passed in.
///
/// Inputs: the explicit directory, if any, and a lookup for environment
/// variables. Returns the path, or an error when no home directory is known.
fn resolve(explicit: Option<PathBuf>, env: &dyn Fn(&str) -> Option<PathBuf>) -> anyhow::Result<PathBuf> {
    if let Some(dir) = explicit {
        return Ok(dir);
    }
    let home = env("HOME").context("HOME is not set; pass --data")?;
    if cfg!(target_os = "macos") {
        return Ok(home.join("Library/Application Support/Rimu"));
    }
    let base = match env("XDG_DATA_HOME") {
        Some(xdg) if !xdg.as_os_str().is_empty() => xdg,
        Some(_) | None => home.join(".local/share"),
    };
    Ok(base.join("rimu"))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An environment with only `HOME`, a directory that need not exist.
    fn home_only(name: &str) -> Option<PathBuf> {
        (name == "HOME").then(|| PathBuf::from("/home/me"))
    }

    #[test]
    fn explicit_directory_wins() {
        assert_eq!(resolve(Some(PathBuf::from("/tmp/x")), &home_only).unwrap(), PathBuf::from("/tmp/x"));
    }

    #[test]
    fn the_default_directory_is_the_platforms() {
        let expected = if cfg!(target_os = "macos") {
            "/home/me/Library/Application Support/Rimu"
        } else {
            "/home/me/.local/share/rimu"
        };
        assert_eq!(resolve(None, &home_only).unwrap(), PathBuf::from(expected));
    }

    #[test]
    fn without_a_home_the_caller_is_told_to_pass_a_directory() {
        assert!(resolve(None, &|_| None).unwrap_err().to_string().contains("--data"));
    }
}
