//! What a recovery takes from a backup of the smaller things that belong to an
//! account or have parts in more than one table.

use std::collections::HashSet;

use super::data::{AccountData, LocalData};
use super::summary::Counts;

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
    let are_all_known = unread.iter().all(|one| backup.accounts.iter().filter(is_unread).any(|known| known.id == one.id));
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
