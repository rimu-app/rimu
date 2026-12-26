//! What a recovery takes from a backup of the smaller things that belong to an
//! account or have parts in more than one table.

use super::data::LocalData;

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
