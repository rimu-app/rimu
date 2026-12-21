//! Signing outgoing mail across the bridge: an account's choice and whether
//! a message from an address will be signed. Why one was not is in the
//! outbox entry's error text, which starts with
//! [`rimu_core::COULD_NOT_SIGN`].

use rimu_store::AccountId;

use crate::{Result, Rimu};

/// A way of signing outgoing mail.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum OutgoingSigning {
    /// With the S/MIME certificate of the sending address.
    Smime,
    /// With the OpenPGP key of the sending address.
    Pgp,
}

impl From<rimu_core::OutgoingSigning> for OutgoingSigning {
    /// Convert the core's value.
    fn from(signing: rimu_core::OutgoingSigning) -> Self {
        match signing {
            rimu_core::OutgoingSigning::Smime => Self::Smime,
            rimu_core::OutgoingSigning::Pgp => Self::Pgp,
        }
    }
}

impl From<OutgoingSigning> for rimu_core::OutgoingSigning {
    /// Convert to the core's value.
    fn from(signing: OutgoingSigning) -> Self {
        match signing {
            OutgoingSigning::Smime => Self::Smime,
            OutgoingSigning::Pgp => Self::Pgp,
        }
    }
}

/// An account's OpenPGP key as the app keeps it between runs.
#[derive(Debug, Clone, uniffi::Record)]
pub struct StoredPgpSecret {
    /// The account the key belongs to.
    pub account_id: i64,
    /// The stored bytes: the key with its secret half, unlocked.
    pub secret: Vec<u8>,
}

#[uniffi::export]
impl Rimu {
    /// How an account signs the mail it sends ("Sign outgoing mail").
    ///
    /// Input: the account. Returns its choice; `None` for off, which every
    /// account starts with.
    pub fn sign_outgoing(&self, account_id: i64) -> Result<Option<OutgoingSigning>> {
        Ok(self.core.sign_outgoing(AccountId(account_id))?.map(OutgoingSigning::from))
    }

    /// Choose how an account signs the mail it sends.
    ///
    /// Inputs: the account and the way, `None` for off. Mail already in
    /// the Outbox keeps what it was queued with.
    pub fn set_sign_outgoing(&self, account_id: i64, signing: Option<OutgoingSigning>) -> Result<()> {
        self.core.set_sign_outgoing(AccountId(account_id), signing.map(Into::into))?;
        Ok(())
    }

    /// How a message from an address of an account will be signed: what
    /// the mark next to `From` shows.
    ///
    /// Inputs: the account and the chosen sending address (`None` for the
    /// account's default). Returns the account's way when the address has
    /// a certificate or key of that kind among those the core holds (see
    /// [`Rimu::load_keychain_identities`] and
    /// [`Rimu::set_pgp_secret_key`]); `None` when the account signs
    /// nothing or the address has none, and such a message goes unsigned.
    /// When the address has none and the certificates or keys were not
    /// read (see [`Rimu::set_pgp_secret_keys`] and
    /// [`Rimu::use_no_keychain_identities`]) or reading them failed, the
    /// answer is not known: an error, and such a message is not queued.
    pub fn signs_from(&self, account_id: i64, from: Option<String>) -> Result<Option<OutgoingSigning>> {
        Ok(self.core.signs_from(AccountId(account_id), from.as_deref())?.map(OutgoingSigning::from))
    }

    /// Hand the core every stored OpenPGP key and which accounts' key
    /// stores were read, in one step: at launch, when the key stores are
    /// read again, and when an account was added.
    ///
    /// Inputs: for each account that has a stored key, its id and the
    /// stored bytes; and the ids of the accounts whose store could be
    /// read (with or without a key in it). Accounts are named by id, so
    /// two accounts with addresses that differ only in case are kept
    /// apart. The keys replace the
    /// ones the core holds. Stored bytes the core cannot take as a key
    /// count as a failed read. The lookup is complete only while every
    /// account there is was read: an account whose store failed, and one
    /// added after these were read, leave it incomplete until a call
    /// that names it. Returns whether the lookup is complete; when it is
    /// not, "no key names this address" is not taken as settled, and mail
    /// of an account that signs with PGP from such an address is not
    /// queued unsigned.
    pub fn set_pgp_secret_keys(&self, keys: Vec<StoredPgpSecret>, accounts_read: Vec<i64>) -> bool {
        let stored: Vec<(AccountId, Vec<u8>)> =
            keys.into_iter().map(|key| (AccountId(key.account_id), key.secret)).collect();
        let read: Vec<AccountId> = accounts_read.into_iter().map(AccountId).collect();
        self.core.set_pgp_secret_keys_of(&stored, &read)
    }

    /// Tell the core that this run has no S/MIME identities and reads
    /// none from the Keychain (a development run on its own data
    /// directory): an address then has no certificate, for certain.
    /// A run that does read the Keychain calls
    /// [`Rimu::load_keychain_identities`] instead.
    pub fn use_no_keychain_identities(&self) {
        self.core.set_smime_identities(Vec::new());
    }

    /// Undo of Cancel: queue again a message that Cancel moved to Drafts.
    ///
    /// Inputs: the saved draft's id and the undo-send delay in seconds.
    /// The core reads the draft itself, as it is saved at that moment,
    /// and queues that version only: a draft saved again meanwhile is
    /// read again, so the app cannot hand in an older text. As
    /// [`Rimu::send`], except that a message that was not changed since
    /// Cancel is to be signed as it was before it was cancelled,
    /// whatever the account's setting and the keys say now (one that
    /// can no longer be signed stops in the Outbox as "could not sign"
    /// when it is sent), and has the signature after its quoted original
    /// that it had then. Returns the outbox id, or an error when the
    /// draft is gone.
    pub fn send_cancelled_again(&self, saved_draft_id: i64, undo_seconds: u32) -> Result<i64> {
        let undo = std::time::Duration::from_secs(u64::from(undo_seconds));
        Ok(self.core.send_cancelled_again(rimu_store::DraftId(saved_draft_id), undo)?.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_two_ways_convert_both_directions() {
        for way in rimu_core::OutgoingSigning::ALL {
            assert_eq!(rimu_core::OutgoingSigning::from(OutgoingSigning::from(way)), way);
        }
    }
}
