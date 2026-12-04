//! Where Rimu keeps its data.

use std::path::PathBuf;

use anyhow::Context;
use rimu_core::legacy::{adopt_legacy_directory, LEGACY_APP_NAMES, LEGACY_DATA_ENVS, LEGACY_DIR_NAMES};

/// Pick the data directory.
///
/// Input: an explicit directory from `--data` or `RIMU_DATA`, if given;
/// without one, the former variables `KITTE_DATA` and `SHIDE_DATA` are
/// honoured, in that order. Otherwise the
/// platform default is used: `~/Library/Application Support/Rimu` on macOS,
/// `$XDG_DATA_HOME/rimu` or `~/.local/share/rimu` elsewhere. A default
/// directory still under one of the app's former names (`Kitte`, `Shide`;
/// lower-case off macOS) is moved to the new name first, exactly as the app does it, so both always open
/// the same mail. Returns the path, or an error when no home directory is
/// known.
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
    for name in LEGACY_DATA_ENVS {
        if let Some(dir) = env(name).filter(|dir| !dir.as_os_str().is_empty()) {
            return Ok(dir);
        }
    }
    let home = env("HOME").context("HOME is not set; pass --data")?;
    let (current, legacy) = if cfg!(target_os = "macos") {
        let support = home.join("Library/Application Support");
        (support.join("Rimu"), LEGACY_APP_NAMES.map(|name| support.join(name)))
    } else {
        let base = match env("XDG_DATA_HOME") {
            Some(xdg) if !xdg.as_os_str().is_empty() => xdg,
            Some(_) | None => home.join(".local/share"),
        };
        (base.join("rimu"), LEGACY_DIR_NAMES.map(|name| base.join(name)))
    };
    Ok(adopt_legacy_directory(&current, &legacy).dir)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An environment with `HOME` (and, off macOS, the default XDG base)
    /// inside a scratch directory, plus the given extra variables.
    fn env_in(home: &std::path::Path, extra: &[(&str, PathBuf)]) -> impl Fn(&str) -> Option<PathBuf> {
        let mut vars: Vec<(String, PathBuf)> = vec![("HOME".to_string(), home.to_path_buf())];
        vars.extend(extra.iter().map(|(name, value)| (name.to_string(), value.clone())));
        move |name| vars.iter().find(|(n, _)| n == name).map(|(_, v)| v.clone())
    }

    /// The default directory and one of its former names (`"Kitte"` or
    /// `"Shide"`) under a scratch home.
    fn defaults_for(home: &std::path::Path, former: &str) -> (PathBuf, PathBuf) {
        if cfg!(target_os = "macos") {
            let support = home.join("Library/Application Support");
            (support.join("Rimu"), support.join(former))
        } else {
            (home.join(".local/share/rimu"), home.join(".local/share").join(former.to_lowercase()))
        }
    }

    /// The default directory and its newest former name under a scratch home.
    fn defaults(home: &std::path::Path) -> (PathBuf, PathBuf) {
        defaults_for(home, "Kitte")
    }

    #[test]
    fn explicit_directory_wins() {
        let home = tempfile::tempdir().unwrap();
        let env = env_in(home.path(), &[("SHIDE_DATA", PathBuf::from("/tmp/old"))]);
        assert_eq!(resolve(Some(PathBuf::from("/tmp/x")), &env).unwrap(), PathBuf::from("/tmp/x"));
    }

    #[test]
    fn the_former_variables_are_still_read() {
        let home = tempfile::tempdir().unwrap();
        for name in ["KITTE_DATA", "SHIDE_DATA"] {
            let env = env_in(home.path(), &[(name, PathBuf::from("/tmp/old"))]);
            assert_eq!(resolve(None, &env).unwrap(), PathBuf::from("/tmp/old"), "{name}");
            let empty = env_in(home.path(), &[(name, PathBuf::new())]);
            assert_eq!(resolve(None, &empty).unwrap(), defaults(home.path()).0, "{name}");
        }
        let both = env_in(
            home.path(),
            &[("SHIDE_DATA", PathBuf::from("/tmp/older")), ("KITTE_DATA", PathBuf::from("/tmp/newer"))],
        );
        assert_eq!(resolve(None, &both).unwrap(), PathBuf::from("/tmp/newer"), "the newer name wins");
    }

    #[test]
    fn the_default_directory_takes_over_the_one_under_a_former_name() {
        for former in ["Kitte", "Shide"] {
            let home = tempfile::tempdir().unwrap();
            let (current, legacy) = defaults_for(home.path(), former);
            std::fs::create_dir_all(legacy.join("store")).unwrap();
            std::fs::write(legacy.join("store/mail"), "kept").unwrap();
            let env = env_in(home.path(), &[]);
            assert_eq!(resolve(None, &env).unwrap(), current, "{former}");
            assert_eq!(std::fs::read_to_string(current.join("store/mail")).unwrap(), "kept");
            assert!(!legacy.exists());
            assert_eq!(resolve(None, &env).unwrap(), current, "a second run changes nothing");
        }
    }

    #[test]
    fn an_explicit_directory_moves_nothing() {
        let home = tempfile::tempdir().unwrap();
        let (current, legacy) = defaults(home.path());
        std::fs::create_dir_all(legacy.join("store")).unwrap();
        resolve(Some(home.path().join("elsewhere")), &env_in(home.path(), &[])).unwrap();
        assert!(legacy.exists() && !current.exists());
    }

    #[test]
    fn without_a_home_the_caller_is_told_to_pass_a_directory() {
        assert!(resolve(None, &|_| None).unwrap_err().to_string().contains("--data"));
    }
}
