//! What a recovery takes from a backup of the smaller things that belong to an
//! account or have parts in more than one table.

use std::collections::{BTreeSet, HashSet};

use super::data::{AccountData, LocalData, PgpKeyData, SnoozeData};
use super::snapshot::{tables, NOBODY, SNOOZE_MESSAGES, UNKNOWN_TIME};
use super::summary::Counts;
use super::validate;

/// Make the default sender addresses of a backup those that were read.
///
/// Inputs: the data read from the damaged database and that of the backup.
/// The address itself may have to come from the backup, the choice not: it is
/// in the row of the account.
pub(super) fn keep_default_senders(salvaged: &LocalData, backup: &mut LocalData) {
    for account in &mut backup.accounts {
        let address = rimu_model::mailbox_key(&account.email);
        let read = salvaged.accounts.iter().find(|one| rimu_model::mailbox_key(&one.email) == address);
        if let Some(read) = read {
            account.default_from.clone_from(&read.default_from);
        }
    }
}

/// Give the accounts whose address is damaged the one the backup has.
///
/// Inputs: the salvaged data and that of the backup. An account is known by
/// its id, which is never given to another. One whose address another account
/// has by now is left as it is.
pub(super) fn mend_addresses(salvaged: &mut LocalData, backup: &LocalData) {
    let mut taken: HashSet<String> =
        salvaged.accounts.iter().map(|one| rimu_model::mailbox_key(&one.email)).collect();
    for account in salvaged.accounts.iter_mut().filter(|one| !validate::has_usable_address(one)) {
        let known = backup.accounts.iter().find(|one| one.id == account.id && validate::has_usable_address(one));
        if let Some(known) = known.filter(|known| taken.insert(rimu_model::mailbox_key(&known.email))) {
            account.email.clone_from(&known.email);
        }
    }
}

/// Add the accounts whose own row could not be read to the salvaged data,
/// with what the backup knows of them: then it is known what belonged to them,
/// and what the backup has beyond it was deleted since.
///
/// Inputs: the salvaged data, that of the backup and what was read of such
/// accounts, each with its id, which is never given to another. If one of
/// them is not in the backup, nobody can tell whether it is another account or one
/// that was added again, so those of which nothing was read are left alone.
/// Returns how many accounts and signatures are taken from the backup so.
pub(super) fn name_unread_accounts(salvaged: &mut LocalData, backup: &LocalData, unread: &[AccountData]) -> Counts {
    let mut taken = Counts::default();
    let read: HashSet<String> = salvaged.accounts.iter().map(|one| rimu_model::mailbox_key(&one.email)).collect();
    let is_unread = |known: &&AccountData| !read.contains(&rimu_model::mailbox_key(&known.email));
    let is_known = |one: &AccountData| backup.accounts.iter().filter(is_unread).any(|known| known.id == one.id);
    // Rows that do not say whose they are are of any account.
    let are_all_known = unread.iter().filter(|one| one.id != NOBODY).all(is_known);
    for known in backup.accounts.iter().filter(is_unread) {
        let there = unread.iter().find(|one| one.id == known.id).cloned();
        let Some(there) = there.or_else(|| are_all_known.then(AccountData::default)) else { continue };
        taken.accounts += 1;
        taken.signatures += usize::from(!known.signature.trim().is_empty());
        let mailboxes = if there.mailboxes.is_empty() { known.mailboxes.clone() } else { there.mailboxes };
        salvaged.accounts.push(AccountData {
            aliases: there.aliases,
            mailboxes,
            rules: there.rules,
            snoozes: there.snoozes,
            invite_answers: there.invite_answers,
            drafts: there.drafts,
            outbox: there.outbox,
            ..known.clone()
        });
    }
    taken
}

/// Give the snoozes of which the conversation or the time could not be read what
/// a backup has of them.
///
/// Inputs: the salvaged data, that of a backup and these snoozes. One that the
/// backup has too, by its permanent key, goes from the third into the first; the
/// others stay there.
pub(super) fn mend_snoozes(salvaged: &mut LocalData, backup: &LocalData, unread: &mut Vec<SnoozeData>) {
    unread.retain(|row| {
        let of_backup = backup.accounts.iter().find_map(|account| {
            let snooze = account.snoozes.iter().find(|old| !row.key.is_empty() && old.key == row.key)?;
            Some((rimu_model::mailbox_key(&account.email), snooze))
        });
        let Some((address, old)) = of_backup else { return true };
        let there = salvaged.accounts.iter_mut().find(|one| rimu_model::mailbox_key(&one.email) == address);
        let Some(there) = there else { return true };
        let until = if row.until == UNKNOWN_TIME { old.until } else { row.until };
        there.snoozes.push(SnoozeData { until, messages: old.messages.clone(), ..row.clone() });
        false
    });
}

/// Settle which conversations are snoozed, before anything is put back.
///
/// Inputs: the data read from the damaged database, that of the backup and the
/// tables that could not be read whole. A snooze is known by its permanent key, or where one
/// has none, by a message that both have. One that was read keeps its time and
/// gets the messages the backup has for it, where some may be missing. One that was not read was
/// ended since, if they could all be read; without keys that is also said
/// of one that only may have been: its mail is in the Inbox then, not hidden.
pub(super) fn settle_snoozes(
    salvaged: &mut LocalData,
    backup: &mut LocalData,
    incomplete: &BTreeSet<String>,
) {
    let missing = [tables::SNOOZE, tables::WAITING_SNOOZE].iter().any(|table| incomplete.contains(table.name));
    let mail = ["message", "thread", tables::WAITING_SNOOZE_MESSAGE.name];
    let mail_missing = mail.iter().any(|table| incomplete.contains(*table));
    for account in &mut backup.accounts {
        let address = rimu_model::mailbox_key(&account.email);
        let read = salvaged.accounts.iter_mut().find(|one| rimu_model::mailbox_key(&one.email) == address);
        let Some(read) = read else { continue };
        account.snoozes.retain(|old| {
            let same = |new: &&mut SnoozeData| {
                if old.key.is_empty() || new.key.is_empty() {
                    old.messages.iter().any(|message| new.messages.contains(message))
                } else {
                    old.key == new.key
                }
            };
            if let Some(there) = read.snoozes.iter_mut().find(same) {
                for message in &old.messages {
                    if mail_missing && there.messages.len() < SNOOZE_MESSAGES && !there.messages.contains(message) {
                        there.messages.push(message.clone());
                    }
                }
                return false;
            }
            missing
        });
    }
}

/// Leave in a backup only the OpenPGP keys that the user has not removed.
///
/// Inputs: the data read from the damaged database, that of the backup, the
/// keys of which only a part was read, and the tables that could not be read
/// whole. The list of addresses says best which keys the user added and
/// for whom; without it, the list of keys says which are gone.
pub(super) fn settle_pgp_keys(
    salvaged: &LocalData,
    backup: &mut LocalData,
    unread: &[PgpKeyData],
    incomplete: &BTreeSet<String>,
) {
    let missing = |table: &super::raw_table::Table| incomplete.contains(table.name);
    backup.pgp_keys.retain_mut(|key| {
        let there = salvaged.pgp_keys.iter().chain(unread).find(|one| one.fingerprint == key.fingerprint);
        if missing(&tables::PGP_KEY_ADDRESS) {
            return there.is_some() || missing(&tables::PGP_KEY);
        }
        key.emails = there.map(|key| key.emails.clone()).unwrap_or_default();
        !key.emails.is_empty()
    });
}
