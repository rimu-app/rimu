//! Creating a mailbox (a folder, or a label on Gmail) on the server.

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{Account, AccountId, MailboxId};

use crate::connect::{connect_tls, login_with, ImapServer, ImapStream};
use crate::credential::{with_credential, Credential, CredentialSource};
use crate::error::{Result, SyncError};
use crate::timeout::{self, within};

/// Create a mailbox on an account's server and in the local store.
///
/// Inputs: the core, the account (with its IMAP server configured), its
/// credential source and the name as the user typed it; a name with the
/// server's hierarchy separator in it ("Clients/Acme") makes a nested
/// mailbox. Returns the new mailbox's id, so it can be used at once (a move
/// or a label queued right after waits for this call to finish anyway). An
/// empty name, or one the server refuses (it exists already, a character it
/// does not allow), is an error and nothing is stored.
pub async fn create_mailbox(
    core: &Core,
    account: &Account,
    credentials: &dyn CredentialSource,
    name: &str,
) -> Result<MailboxId> {
    with_credential(credentials, |credential| async move { create_once(core, account, &credential, name).await }).await
}

/// One attempt of [`create_mailbox`] with a given credential.
///
/// Inputs: the core, the account, the credential and the name. Returns the
/// new mailbox's id.
async fn create_once(core: &Core, account: &Account, credential: &Credential, name: &str) -> Result<MailboxId> {
    let (host, port) = account.imap.clone().ok_or_else(|| SyncError::Protocol("no IMAP server configured".into()))?;
    let stream = connect_tls(&ImapServer { host, port }).await?;
    let mut session = login_with(stream, account.login_name(), credential).await?;
    let created = create_mailbox_on(core, account.id, &mut session, name).await;
    // A failed LOGOUT loses nothing: the mailbox is already created or refused.
    let _ = session.logout().await;
    created
}

/// Create a mailbox over an open session and record it in the store.
///
/// Inputs: the core, the account, an authenticated session and the name as
/// the user typed it (surrounding spaces are dropped). The store keeps the
/// name the way the server lists it, in modified UTF-7. Returns the new
/// mailbox's id; an empty name or a server refusal is an error.
pub async fn create_mailbox_on<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    name: &str,
) -> Result<MailboxId> {
    let name = name.trim();
    if name.is_empty() {
        return Err(SyncError::Protocol("a mailbox needs a name".into()));
    }
    let wire = encode_mailbox_name(name);
    within("creating a mailbox", timeout::COMMAND, session.create(&wire)).await?;
    Ok(tokio::task::block_in_place(|| core.store().upsert_mailbox(account, &wire, None))?)
}

/// Write a mailbox name in IMAP's modified UTF-7 (RFC 3501, section 5.1.3).
///
/// Input: the name in Unicode. Printable ASCII stays as it is, except `&`,
/// which becomes `&-`; every other run of characters becomes `&`, its
/// UTF-16 in modified base64 (no padding, `,` for `/`), and `-`. Returns the
/// encoded name.
pub fn encode_mailbox_name(name: &str) -> String {
    let mut out = String::with_capacity(name.len());
    let mut pending: Vec<u16> = Vec::new();
    for c in name.chars() {
        if (' '..='~').contains(&c) {
            flush_utf16(&mut pending, &mut out);
            if c == '&' {
                out.push_str("&-");
            } else {
                out.push(c);
            }
        } else {
            let mut units = [0u16; 2];
            pending.extend_from_slice(c.encode_utf16(&mut units));
        }
    }
    flush_utf16(&mut pending, &mut out);
    out
}

/// Append a run of UTF-16 units as one `&...-` section and empty the run.
///
/// Inputs: the pending units and the text built so far. Does nothing for an
/// empty run.
fn flush_utf16(pending: &mut Vec<u16>, out: &mut String) {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+,";
    if pending.is_empty() {
        return;
    }
    let bytes: Vec<u8> = pending.drain(..).flat_map(u16::to_be_bytes).collect();
    out.push('&');
    for chunk in bytes.chunks(3) {
        let group = u32::from(chunk[0]) << 16
            | u32::from(chunk.get(1).copied().unwrap_or(0)) << 8
            | u32::from(chunk.get(2).copied().unwrap_or(0));
        // Three bytes give four characters, two give three, one gives two; no padding.
        for index in 0..=chunk.len() {
            out.push(char::from(ALPHABET[(group >> (18 - 6 * index) & 63) as usize]));
        }
    }
    out.push('-');
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_written_in_modified_utf7() {
        assert_eq!(encode_mailbox_name("Clients/Acme"), "Clients/Acme");
        assert_eq!(encode_mailbox_name("R&D"), "R&-D");
        // The examples of RFC 3501.
        assert_eq!(encode_mailbox_name("~peter/mail/台北/日本語"), "~peter/mail/&U,BTFw-/&ZeVnLIqe-");
        assert_eq!(encode_mailbox_name("Entwürfe"), "Entw&APw-rfe");
        assert_eq!(encode_mailbox_name("Счета"), "&BCEERwQ1BEIEMA-");
        assert_eq!(encode_mailbox_name("😀"), "&2D3eAA-");
    }
}
