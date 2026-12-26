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
/// Returns the originals that messages did not have.
pub(super) fn mend_files(accounts: &mut [AccountData], backup: &LocalData) -> Vec<OutboxFileData> {
    let mut given = Vec::new();
    let messages = accounts.iter_mut().flat_map(|account| &mut account.outbox);
    for message in messages.filter(|message| !message.key.is_empty()) {
        let mut known = backup.accounts.iter().flat_map(|account| &account.outbox);
        let Some(old) = known.find(|old| old.key == message.key) else { continue };
        if lacks_file(message) {
            message.file.clone_from(&old.file);
        }
        given.extend(give_originals(message, old));
    }
    given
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
/// of the others only those it does not have stay. Each is one of the backup's, the
/// one in its place before one with its bytes. Returns those it did not have; none if
/// one goes of which nobody can tell which of them it was.
fn give_originals(there: &mut OutboxData, old: &OutboxData) -> Vec<OutboxFileData> {
    let is_there: fn(&OutboxFileData, &OutboxFileData) -> bool =
        |one, file| (&one.inline_cid, one.place) == (&file.inline_cid, file.place);
    let has_bytes = |one: &OutboxFileData, file: &OutboxFileData| one.file.is_some() && one.file == file.file;
    let known: Vec<OutboxFileData> = old.files.iter().filter(|file| is_usable(file)).cloned().collect();
    let has_all = known.len() >= there.files.len();
    let mut given = known.clone();
    for is_same in [is_there, has_bytes] {
        there.files.retain(|file| {
            let at = given.iter().position(|one| is_same(one, file));
            at.map(|at| given.remove(at)).is_none()
        });
    }
    there.files.retain(|file| {
        let stays = is_usable(file) || !has_all;
        if !stays {
            given.clear();
        }
        stays
    });
    there.files.splice(0..0, known);
    given
}

/// Leave only the originals of which nobody can tell which message had them.
///
/// Inputs: the originals whose own row does not say it; those that messages got
/// from backups and did not have; and those among the latter that have a row of
/// their own, as it names a message that could not be read. Each that a message got
/// accounts for one that is the same in all that could be read, one that is the same
/// in everything before others. That some message has the same file says nothing.
pub(super) fn leave_unexplained(
    strays: &mut Vec<OutboxFileData>,
    mut given: Vec<OutboxFileData>,
    named: &[OutboxFileData],
) {
    let mut take = |file: &OutboxFileData, is_it: fn(&OutboxFileData, &OutboxFileData) -> bool| {
        let at = given.iter().position(|one| is_it(one, file));
        at.map(|at| given.swap_remove(at)).is_some()
    };
    let mut named: Vec<&OutboxFileData> = named.iter().collect();
    for is_it in [PartialEq::eq, may_be] {
        named.retain(|file| !take(file, is_it));
        strays.retain(|file| !take(file, is_it));
    }
}

/// Whether an original from a backup is the one of a damaged row.
///
/// Inputs: the original and what could be read of the row. Its bytes or its place
/// must be known, and nothing that is known may differ.
fn may_be(one: &OutboxFileData, row: &OutboxFileData) -> bool {
    let has_bytes = row.file.as_ref().is_some_and(|file| !file.is_empty());
    let is_placed = row.inline_cid.is_some() || row.place >= 0;
    // Bytes that are no text are read with this in their place.
    let is_named = !row.filename.is_empty() && !row.filename.contains(char::REPLACEMENT_CHARACTER);
    (has_bytes || is_placed)
        && (!has_bytes || one.file == row.file)
        && (!is_placed || (&one.inline_cid, one.place) == (&row.inline_cid, row.place))
        && (!is_named || one.filename == row.filename)
}

/// Settle which unsent messages there are, before anything is put back.
///
/// Inputs: the data read from the damaged database, that of the backup and
/// the tables that could not be read whole. Files are given to the messages
/// of the first, and only the messages to add are left in the second: one
/// that is not among those read was sent or discarded since, if they could
/// all be read. One that was read may be in another account than the backup has it
/// in, or in one that nobody can name. Returns the originals that messages did not
/// have, and all of those that are to be added.
pub(super) fn settle(
    salvaged: &mut LocalData,
    backup: &mut LocalData,
    incomplete: &BTreeSet<String>,
) -> Vec<OutboxFileData> {
    let missing = |table: &super::raw_table::Table| incomplete.contains(table.name);
    let mut given = Vec::new();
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
                given.extend(give_originals(there, old));
            }
            false
        });
        given.extend(account.outbox.iter().flat_map(|message| message.files.iter().cloned()));
    }
    given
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
