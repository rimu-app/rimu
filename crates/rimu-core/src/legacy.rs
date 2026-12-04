//! Carrying data over from the app's former names.
//!
//! The app was called Shide until 2026-12-03 and Kitte until 2026-12-04, and
//! kept its data in a directory named after itself. The first run under the
//! new name adopts that directory with one rename, so nothing is copied and
//! nothing is lost. The app and the CLI both resolve their default data
//! directory through [`adopt_legacy_directory`], so they always agree on
//! where the mail is.

use std::path::{Path, PathBuf};

/// The app's former names as they appear in the macOS data directory,
/// newest first.
pub const LEGACY_APP_NAMES: [&str; 2] = ["Kitte", "Shide"];
/// The former names of the data directory on other systems, newest first.
pub const LEGACY_DIR_NAMES: [&str; 2] = ["kitte", "shide"];
/// The former environment variables for the data directory, newest first.
/// They are still read, in this order, when `RIMU_DATA` is not set.
pub const LEGACY_DATA_ENVS: [&str; 2] = ["KITTE_DATA", "SHIDE_DATA"];

/// What [`adopt_legacy_directory`] found and did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Adoption {
    /// There is no directory under the former name; nothing to do.
    NothingToAdopt,
    /// The former directory was renamed to the current one.
    Moved,
    /// Both directories hold data. Nothing was merged or deleted; the
    /// current one is used.
    BothExist,
    /// The rename failed, with the reason. The former directory is used as
    /// it is, so the app never starts on an empty one.
    MoveFailed(String),
}

/// The directory to use and how it came about.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdoptedDirectory {
    /// The data directory to open.
    pub dir: PathBuf,
    /// What was found and done.
    pub adoption: Adoption,
}

/// Pick the default data directory, moving the one kept under a former
/// name into place when the current one is absent or empty.
///
/// Inputs: the directory under the current name and the ones under the
/// former names, newest first. The newest former directory that exists is
/// the one the app last used, so it is the one adopted; an older one beside
/// it is left alone. Calling it again after a move finds nothing left to
/// adopt (unless such an older directory remains, which then counts as
/// [`Adoption::BothExist`]). Returns the directory to open (a former one
/// only when the move failed) and what happened. Never fails and never
/// deletes data.
pub fn adopt_legacy_directory(current: &Path, legacy: &[PathBuf]) -> AdoptedDirectory {
    let adopted = |dir: &Path, adoption: Adoption| AdoptedDirectory { dir: dir.to_path_buf(), adoption };
    let Some(legacy) = legacy.iter().find(|dir| dir.is_dir()) else {
        return adopted(current, Adoption::NothingToAdopt);
    };
    match is_absent_or_empty(current) {
        Ok(true) => {}
        Ok(false) => {
            tracing::warn!(
                current = %current.display(),
                legacy = %legacy.display(),
                "both data directories hold data; using the current one and leaving the former one alone"
            );
            return adopted(current, Adoption::BothExist);
        }
        Err(e) => return failed(legacy, format!("could not read {}: {e}", current.display())),
    }
    match move_into_place(current, legacy) {
        Ok(()) => {
            tracing::info!(from = %legacy.display(), to = %current.display(), "moved the data directory to its new name");
            adopted(current, Adoption::Moved)
        }
        Err(e) => failed(legacy, format!("could not move {} to {}: {e}", legacy.display(), current.display())),
    }
}

/// The outcome of a failed move: stay on the former directory.
///
/// Inputs: the former directory and the reason. Logs the reason and returns
/// the outcome.
fn failed(legacy: &Path, reason: String) -> AdoptedDirectory {
    tracing::warn!(reason = %reason, "keeping the data directory under its former name");
    AdoptedDirectory { dir: legacy.to_path_buf(), adoption: Adoption::MoveFailed(reason) }
}

/// Whether a directory is missing or holds nothing but Finder's `.DS_Store`.
///
/// Input: the path. Returns the answer, or the error from reading it (a
/// file in its place is an error too).
fn is_absent_or_empty(dir: &Path) -> std::io::Result<bool> {
    let entries = match std::fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(true),
        Err(e) => return Err(e),
    };
    for entry in entries {
        if entry?.file_name() != ".DS_Store" {
            return Ok(false);
        }
    }
    Ok(true)
}

/// Rename the former directory to the current one.
///
/// Inputs: the current path (absent or empty) and the former directory. An
/// empty directory in the way is removed first; the parent is created as
/// needed. Returns the error of the step that failed.
fn move_into_place(current: &Path, legacy: &Path) -> std::io::Result<()> {
    if current.exists() {
        match std::fs::remove_file(current.join(".DS_Store")) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e),
        }
        std::fs::remove_dir(current)?;
    } else if let Some(parent) = current.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::rename(legacy, current)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A scratch parent directory with the current path and the newest
    /// former one inside it.
    fn paths() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let root = tempfile::tempdir().unwrap();
        let current = root.path().join("Rimu");
        let legacy = root.path().join(LEGACY_APP_NAMES[0]);
        (root, current, legacy)
    }

    /// [`adopt_legacy_directory`] with one former directory.
    fn adopt(current: &Path, legacy: &Path) -> AdoptedDirectory {
        adopt_legacy_directory(current, &[legacy.to_path_buf()])
    }

    /// Fill a directory with a file in a subdirectory, as a store would.
    fn fill(dir: &Path, text: &str) {
        std::fs::create_dir_all(dir.join("store")).unwrap();
        std::fs::write(dir.join("store/mail"), text).unwrap();
    }

    #[test]
    fn a_fresh_install_has_nothing_to_adopt() {
        let (_root, current, legacy) = paths();
        let got = adopt(&current, &legacy);
        assert_eq!(got, AdoptedDirectory { dir: current.clone(), adoption: Adoption::NothingToAdopt });
        assert!(!current.exists(), "nothing is created");
    }

    #[test]
    fn the_former_directory_moves_whole_and_only_once() {
        let (_root, current, legacy) = paths();
        fill(&legacy, "old mail");
        let got = adopt(&current, &legacy);
        assert_eq!(got, AdoptedDirectory { dir: current.clone(), adoption: Adoption::Moved });
        assert_eq!(std::fs::read_to_string(current.join("store/mail")).unwrap(), "old mail");
        assert!(!legacy.exists());
        let again = adopt(&current, &legacy);
        assert_eq!(again, AdoptedDirectory { dir: current.clone(), adoption: Adoption::NothingToAdopt });
        assert_eq!(std::fs::read_to_string(current.join("store/mail")).unwrap(), "old mail");
    }

    #[test]
    fn an_empty_current_directory_gives_way() {
        let (_root, current, legacy) = paths();
        fill(&legacy, "old mail");
        std::fs::create_dir_all(&current).unwrap();
        std::fs::write(current.join(".DS_Store"), "finder").unwrap();
        assert_eq!(adopt(&current, &legacy).adoption, Adoption::Moved);
        assert_eq!(std::fs::read_to_string(current.join("store/mail")).unwrap(), "old mail");
    }

    #[test]
    fn two_directories_with_data_are_both_left_alone() {
        let (_root, current, legacy) = paths();
        fill(&legacy, "old mail");
        fill(&current, "new mail");
        let got = adopt(&current, &legacy);
        assert_eq!(got, AdoptedDirectory { dir: current.clone(), adoption: Adoption::BothExist });
        assert_eq!(std::fs::read_to_string(current.join("store/mail")).unwrap(), "new mail");
        assert_eq!(std::fs::read_to_string(legacy.join("store/mail")).unwrap(), "old mail");
    }

    #[test]
    fn a_failed_move_keeps_the_former_directory_in_use() {
        let (root, _current, legacy) = paths();
        fill(&legacy, "old mail");
        // A file where the parent directory should be: the rename cannot work.
        std::fs::write(root.path().join("blocked"), "").unwrap();
        let current = root.path().join("blocked/Rimu");
        let got = adopt(&current, &legacy);
        assert_eq!(got.dir, legacy);
        assert!(matches!(got.adoption, Adoption::MoveFailed(_)), "{:?}", got.adoption);
        assert_eq!(std::fs::read_to_string(legacy.join("store/mail")).unwrap(), "old mail");
    }

    #[test]
    fn every_former_name_is_adopted() {
        for name in LEGACY_APP_NAMES {
            let root = tempfile::tempdir().unwrap();
            let current = root.path().join("Rimu");
            let all: Vec<PathBuf> = LEGACY_APP_NAMES.iter().map(|n| root.path().join(n)).collect();
            fill(&root.path().join(name), "old mail");
            assert_eq!(adopt_legacy_directory(&current, &all).adoption, Adoption::Moved, "{name}");
            assert_eq!(std::fs::read_to_string(current.join("store/mail")).unwrap(), "old mail");
            assert!(!root.path().join(name).exists());
        }
    }

    #[test]
    fn the_newest_former_directory_is_adopted_and_an_older_one_stays() {
        let root = tempfile::tempdir().unwrap();
        let current = root.path().join("Rimu");
        let (kitte, shide) = (root.path().join("Kitte"), root.path().join("Shide"));
        fill(&kitte, "newer mail");
        fill(&shide, "older mail");
        let all = [kitte.clone(), shide.clone()];
        assert_eq!(adopt_legacy_directory(&current, &all).adoption, Adoption::Moved);
        assert_eq!(std::fs::read_to_string(current.join("store/mail")).unwrap(), "newer mail");
        assert!(!kitte.exists());
        assert_eq!(std::fs::read_to_string(shide.join("store/mail")).unwrap(), "older mail");
        let again = adopt_legacy_directory(&current, &all);
        assert_eq!(again, AdoptedDirectory { dir: current.clone(), adoption: Adoption::BothExist });
        assert_eq!(std::fs::read_to_string(current.join("store/mail")).unwrap(), "newer mail");
    }

    #[test]
    fn a_file_under_the_former_name_is_not_a_data_directory() {
        let (_root, current, legacy) = paths();
        std::fs::write(&legacy, "not a directory").unwrap();
        assert_eq!(adopt(&current, &legacy).adoption, Adoption::NothingToAdopt);
        assert!(legacy.exists());
    }
}
