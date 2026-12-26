//! Which unsent messages of a backup a recovery takes, and which files, as
//! the user attached them, it gives back to those that were read.
//!
//! As with drafts (`recovery_drafts.rs`) the permanent key says which message
//! is meant. From before the keys it is the raw message together with the account
//! and the addresses it goes from and to: two accounts, or one
//! account for two recipients, may have queued the same bytes. What
//! goes back to a message are only the files it was built from, which never
//! change while it waits, so among equal ones it does not matter which is which.

use std::collections::{BTreeSet, HashSet};

use super::data::{AccountData, LocalData, OutboxData, OutboxFileData};
use super::restore::message_file;
use super::snapshot::tables;
use super::validate;

/// Whether a message was read without the hash of its raw bytes.
pub(super) fn lacks_file(message: &OutboxData) -> bool {
    message.file.is_empty()
}

/// Give messages what a backup knows of their files and they do not: the hash
/// of the raw bytes, and the list of the originals.
///
/// Inputs: the accounts with what was read and the data of the backup. A
/// message is known by its permanent key, whichever account either says it is of.
pub(super) fn mend_files(accounts: &mut [AccountData], backup: &LocalData) {
    let messages = accounts.iter_mut().flat_map(|account| &mut account.outbox);
    for message in messages.filter(|message| !message.key.is_empty()) {
        let mut known = backup.accounts.iter().flat_map(|account| &account.outbox);
        let Some(old) = known.find(|old| old.key == message.key) else { continue };
        if lacks_file(message) {
            message.file.clone_from(&old.file);
        }
        give_originals(message, old);
    }
}

/// Whether an original can be used: it is known which file of the message it is,
/// and what it is.
pub(super) fn is_usable(file: &OutboxFileData) -> bool {
    let is_placed = file.inline_cid.is_some() || file.place >= 0;
    is_placed && file.file.as_deref().is_none_or(|name| message_file(name).is_some())
}

/// Give a message the originals that a backup has for it.
///
/// Inputs: the message that was read and the same one in the backup. What it was
/// built from never changes while it waits, so what the backup has is right, and
/// of the others only those it does not have stay.
fn give_originals(there: &mut OutboxData, old: &OutboxData) {
    let known: Vec<OutboxFileData> = old.files.iter().filter(|file| is_usable(file)).cloned().collect();
    let has_all = known.len() >= there.files.len();
    there.files.retain(|file| {
        let is_it = |one: &OutboxFileData| {
            let is_there = (&one.inline_cid, one.place) == (&file.inline_cid, file.place);
            is_there || (one.file.is_some() && one.file == file.file)
        };
        !known.iter().any(is_it) && (is_usable(file) || !has_all)
    });
    there.files.splice(0..0, known);
}

/// Settle which unsent messages there are, before anything is put back.
///
/// Inputs: the data read from the damaged database, that of the backup and
/// the tables that could not be read whole. Files are given to the messages
/// of the first, and only the messages to add are left in the second: one
/// that is not among those read was sent or discarded since, if they could
/// all be read. One that was read may be in another account than the backup has it
/// in, or in one that nobody can name.
pub(super) fn settle(salvaged: &mut LocalData, backup: &mut LocalData, incomplete: &BTreeSet<String>) {
    let missing = |table: &super::raw_table::Table| incomplete.contains(table.name);
    let mut known: HashSet<String> = HashSet::new();
    let mut free: Vec<(Home, &mut OutboxData)> = Vec::new();
    for account in &mut salvaged.accounts {
        let address = rimu_model::mailbox_key(&account.email);
        known.insert(address.clone());
        let home = validate::has_usable_address(account).then_some(address);
        free.extend(account.outbox.iter_mut().map(|message| (home.clone(), message)));
    }
    for account in &mut backup.accounts {
        let address = rimu_model::mailbox_key(&account.email);
        let may_be_unread = if known.contains(&address) { missing(&tables::OUTBOX) } else { missing(&tables::ACCOUNT) };
        account.outbox.retain(|old| {
            let Some(place) = find(old, &address, &free) else { return may_be_unread };
            let (_, there) = free.remove(place);
            if missing(&tables::OUTBOX_FILE) {
                give_originals(there, old);
            }
            false
        });
    }
}

/// The address of the account a message is in ([`rimu_model::mailbox_key`]);
/// `None` when nobody can tell it.
type Home = Option<String>;

/// Find a message of a backup among those that were read.
///
/// Inputs: the message, the address of its account and those that were read and
/// are not found yet. A permanent key says which it is wherever it is. Where one
/// of two has none, they are the same if their bytes and their envelope are, in
/// one account, or if nobody knows the account of the one that was read. Returns
/// the place.
fn find(old: &OutboxData, address: &str, free: &[(Home, &mut OutboxData)]) -> Option<usize> {
    let has_keys = |there: &OutboxData| !old.key.is_empty() && !there.key.is_empty();
    let is_alike = |there: &OutboxData| {
        !has_keys(there) && (&old.file, &old.mail_from, &old.rcpt_to) == (&there.file, &there.mail_from, &there.rcpt_to)
    };
    let at_its_time = |there: &OutboxData| there.queued_at == old.queued_at;
    let is_here = |home: &Home| home.as_deref() == Some(address);
    free.iter()
        .position(|(_, there)| has_keys(there) && old.key == there.key)
        .or_else(|| free.iter().position(|(home, there)| is_here(home) && is_alike(there) && at_its_time(there)))
        .or_else(|| free.iter().position(|(home, there)| is_here(home) && is_alike(there)))
        .or_else(|| free.iter().position(|(home, there)| home.is_none() && is_alike(there) && at_its_time(there)))
}
