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
    pub fn signs_from(&self, account_id: i64, from: Option<String>) -> Result<Option<OutgoingSigning>> {
        Ok(self.core.signs_from(AccountId(account_id), from.as_deref())?.map(OutgoingSigning::from))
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
