//! Account passwords in the system keychain.
//!
//! Passwords never touch Rimu's database or its files: they are stored in
//! the macOS Keychain (or the Secret Service on Linux) under the service name
//! [`SERVICE`] and the account's e-mail address.
//!
//! For development on machines where the keychain cannot be used (a remote
//! shell has no way to answer its prompt), a password can instead be kept in
//! a file readable only by the owner, under `dev-secrets/` in the data
//! directory. A password file, when present, is used before the keychain.

use std::io::Write;
use std::path::{Path, PathBuf};

use anyhow::Context;
use keyring::Entry;

/// Keychain service name for Rimu's account passwords.
pub const SERVICE: &str = "app.rimu.mail";

/// The service names used while the app was called Kitte and, before that,
/// Shide (newest first). A password found only under one of them is copied
/// to [`SERVICE`] when it is first read; the old item is left in place.
pub const LEGACY_SERVICES: [&str; 2] = ["app.kitte.mail", "app.shide.mail"];

/// Save the password of an account.
///
/// Inputs: the account's e-mail address and the password. Returns an error if
/// the keychain refuses the write.
pub fn store_password(email: &str, password: &str) -> anyhow::Result<()> {
    Entry::new(SERVICE, email)
        .and_then(|entry| entry.set_password(password))
        .with_context(|| format!("could not save the password for {email} in the keychain"))
}

/// Directory of development password files inside the data directory.
const DEV_SECRETS_DIR: &str = "dev-secrets";

/// Path of the development password file for an account.
///
/// Inputs: the data directory and the account's e-mail address. Returns the
/// path, whether or not the file exists.
fn password_file(data_dir: &Path, email: &str) -> PathBuf {
    let name: String =
        email.chars().map(|c| if c.is_ascii_alphanumeric() || "@.-_+".contains(c) { c } else { '_' }).collect();
    data_dir.join(DEV_SECRETS_DIR).join(name)
}

/// Save the password of an account in a private file instead of the keychain.
///
/// Inputs: the data directory, the account's e-mail address and the password.
/// The directory is created with mode 0700 and the file with mode 0600 on
/// Unix. Returns the file's path, or an error if it cannot be written.
pub fn store_password_file(data_dir: &Path, email: &str, password: &str) -> anyhow::Result<PathBuf> {
    let path = password_file(data_dir, email);
    let dir = path.parent().expect("password file has a parent");
    std::fs::create_dir_all(dir).with_context(|| format!("could not create {}", dir.display()))?;
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
        options.mode(0o600);
    }
    let mut file = options.open(&path).with_context(|| format!("could not write {}", path.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        // `mode` only applies to new files; tighten an existing one too.
        file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
    }
    file.write_all(password.as_bytes())?;
    Ok(path)
}

/// Read the password of an account.
///
/// Inputs: the data directory and the account's e-mail address. A development
/// password file is used if present, otherwise the keychain. Returns the
/// password, or an error that tells the user how to store one.
pub fn load_password(data_dir: &Path, email: &str) -> anyhow::Result<String> {
    let path = password_file(data_dir, email);
    match std::fs::read_to_string(&path) {
        Ok(password) => return Ok(password.trim_end_matches(['\r', '\n']).to_string()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(e).with_context(|| format!("could not read {}", path.display())),
    }
    let current = |email: &str| Entry::new(SERVICE, email).and_then(|entry| entry.get_password()).ok();
    let legacy = |email: &str| {
        LEGACY_SERVICES
            .into_iter()
            .find_map(|service| Entry::new(service, email).and_then(|entry| entry.get_password()).ok())
    };
    let store = |email: &str, password: &str| {
        if let Err(e) = store_password(email, password) {
            tracing::warn!(error = %e, "could not copy the password to the keychain service under the new name");
        }
    };
    keychain_password(email, &current, &legacy, &store)
        .with_context(|| format!("no password for {email} in the keychain; run `rimu account add {email}` first"))
}

/// Find a password in the keychain, under the current service name or a
/// former one.
///
/// Inputs: the account's e-mail address; lookups under the current and the
/// former service names; and a writer for the current one. A password found
/// only under the former name is written through to the current one (a
/// failed write is the writer's to report) and the old item is not touched.
/// Returns the password, or `None` when neither has it.
fn keychain_password(
    email: &str,
    current: &dyn Fn(&str) -> Option<String>,
    legacy: &dyn Fn(&str) -> Option<String>,
    store: &dyn Fn(&str, &str),
) -> Option<String> {
    if let Some(password) = current(email) {
        return Some(password);
    }
    let password = legacy(email)?;
    store(email, &password);
    Some(password)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn password_file_round_trips_and_is_private() {
        let dir = tempfile::tempdir().unwrap();
        let path = store_password_file(dir.path(), "me@example.com", "first").unwrap();
        store_password_file(dir.path(), "me@example.com", "s3cret").unwrap();
        assert_eq!(load_password(dir.path(), "me@example.com").unwrap(), "s3cret");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600);
            assert_eq!(std::fs::metadata(path.parent().unwrap()).unwrap().permissions().mode() & 0o777, 0o700);
        }
    }

    #[test]
    fn a_password_under_the_former_service_is_found_and_copied_once() {
        use std::cell::RefCell;
        let new_items: RefCell<Vec<(String, String)>> = RefCell::new(Vec::new());
        let current = |email: &str| new_items.borrow().iter().find(|(e, _)| e == email).map(|(_, p)| p.clone());
        let legacy = |email: &str| (email == "me@example.com").then(|| "old-secret".to_string());
        let writes = RefCell::new(0);
        let store = |email: &str, password: &str| {
            *writes.borrow_mut() += 1;
            new_items.borrow_mut().push((email.to_string(), password.to_string()));
        };
        assert_eq!(keychain_password("me@example.com", &current, &legacy, &store).as_deref(), Some("old-secret"));
        assert_eq!(keychain_password("me@example.com", &current, &legacy, &store).as_deref(), Some("old-secret"));
        assert_eq!(*writes.borrow(), 1, "the second read finds the copy");
        assert_eq!(keychain_password("other@example.com", &current, &legacy, &store), None);
    }

    #[test]
    fn odd_characters_cannot_escape_the_directory() {
        let path = password_file(Path::new("/data"), "../../etc/pass wd");
        assert_eq!(path, Path::new("/data/dev-secrets/.._.._etc_pass_wd"));
    }
}
