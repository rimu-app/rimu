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

use super::data::{AccountData, LocalData, OutboxData};
use super::snapshot::tables;
use super::validate;

/// Whether a message was read without the hash of its raw bytes.
pub(super) fn lacks_file(message: &OutboxData) -> bool {
    message.file.is_empty()
}

/// Give messages of which the hash of the raw bytes could not be read the one a
/// backup has.
///
/// Inputs: the accounts with what was read and the data of the backup. A
/// message is known by its permanent key.
pub(super) fn mend_files(accounts: &mut [AccountData], backup: &LocalData) {
    let messages = accounts.iter_mut().flat_map(|account| &mut account.outbox);
    for message in messages.filter(|message| lacks_file(message) && !message.key.is_empty()) {
        let known = backup.accounts.iter().flat_map(|account| &account.outbox);
        let mut known = known.filter(|old| !lacks_file(old) && old.key == message.key);
        if let Some(old) = known.next() {
            message.file.clone_from(&old.file);
        }
    }
}

/// Settle which unsent messages there are, before anything is put back.
///
/// Inputs: the data read from the damaged database, that of the backup and
/// the tables that could not be read whole. Files are given to the messages
/// of the first, and only the messages to add are left in the second: one
/// that is not among those read was sent or discarded since, if they could
/// all be read. One that was read without knowing whose it is was read.
pub(super) fn settle(salvaged: &mut LocalData, backup: &mut LocalData, incomplete: &BTreeSet<String>) {
    let missing = |table: &super::raw_table::Table| incomplete.contains(table.name);
    let unnamed = salvaged.accounts.iter().filter(|account| !validate::has_usable_address(account));
    let unnamed = unnamed.flat_map(|account| &account.outbox).map(|message| message.key.clone());
    let unnamed: HashSet<String> = unnamed.filter(|key| !key.is_empty()).collect();
    for account in &mut backup.accounts {
        account.outbox.retain(|old| !unnamed.contains(&old.key));
        let address = rimu_model::mailbox_key(&account.email);
        let read = salvaged.accounts.iter_mut().find(|one| rimu_model::mailbox_key(&one.email) == address);
        let Some(read) = read else {
            if !missing(&tables::ACCOUNT) {
                account.outbox.clear();
            }
            continue;
        };
        let mut free: Vec<&mut OutboxData> = read.outbox.iter_mut().collect();
        account.outbox.retain(|old| {
            let same = |there: &&mut OutboxData| is_same(old, there);
            let at_its_time = free.iter().position(|there| same(there) && there.queued_at == old.queued_at);
            let Some(place) = at_its_time.or_else(|| free.iter().position(same)) else {
                return missing(&tables::OUTBOX);
            };
            let there = free.remove(place);
            if missing(&tables::OUTBOX_FILE) {
                let is_known = |file: &super::data::OutboxFileData| {
                    old.files.iter().any(|one| (&one.inline_cid, one.place) == (&file.inline_cid, file.place))
                };
                there.files.retain(|file| !is_known(file));
                there.files.splice(0..0, old.files.iter().cloned());
            }
            false
        });
    }
}

/// Whether two messages of one account are the same: by their keys, or where
/// one has none, by their bytes and their envelope.
fn is_same(a: &OutboxData, b: &OutboxData) -> bool {
    if a.key.is_empty() || b.key.is_empty() {
        (&a.file, &a.mail_from, &a.rcpt_to) == (&b.file, &b.mail_from, &b.rcpt_to)
    } else {
        a.key == b.key
    }
}
