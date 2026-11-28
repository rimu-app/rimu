//! Account passwords in the system keychain.
//!
//! Passwords never touch Shide's database or its files: they are stored in
//! the macOS Keychain (or the Secret Service on Linux) under the service name
//! [`SERVICE`] and the account's e-mail address.

use anyhow::Context;
use keyring::Entry;

/// Keychain service name for Shide's account passwords.
pub const SERVICE: &str = "app.shide.mail";

/// Save the password of an account.
///
/// Inputs: the account's e-mail address and the password. Returns an error if
/// the keychain refuses the write.
pub fn store_password(email: &str, password: &str) -> anyhow::Result<()> {
    Entry::new(SERVICE, email)
        .and_then(|entry| entry.set_password(password))
        .with_context(|| format!("could not save the password for {email} in the keychain"))
}

/// Read the password of an account.
///
/// Input: the account's e-mail address. Returns the password, or an error
/// that tells the user how to store one.
pub fn load_password(email: &str) -> anyhow::Result<String> {
    Entry::new(SERVICE, email)
        .and_then(|entry| entry.get_password())
        .with_context(|| format!("no password for {email} in the keychain; run `shide account add {email}` first"))
}
