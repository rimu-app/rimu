//! The OpenPGP public keys a signature is checked with: the ones learned
//! from mail, and the user's own.
//!
//! The two answer "whose key is this?" differently. A learned key speaks
//! only for the addresses that announced it, because the addresses in a
//! key are its maker's claim. The user's own key, held for an account in
//! Settings, needs no announcement: the user put it there, so it speaks
//! for every address it names.

use rimu_crypto::{PgpKey, PgpSecretKey};
use rimu_store::{AccountId, PgpKeySource, StoredPgpKey};

use crate::error::Result;
use crate::Core;

/// Whose word ties a key to its addresses.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum SignerKeyOwner {
    /// The key is the user's own, held for one of their accounts.
    User,
    /// The key was learned from mail: the addresses that announced it,
    /// first announcement first.
    Announced(Vec<String>),
}

/// A key that signatures are checked with, and whose it is.
#[derive(Debug, Clone)]
pub(crate) struct SignerKey {
    /// The public key.
    pub(crate) key: PgpKey,
    /// Whose it is.
    pub(crate) owner: SignerKeyOwner,
}

/// Put the user's own keys and the learned ones together.
///
/// Inputs: the key ids a signature names its maker by, the user's keys in
/// the order they were handed over, and the learned keys with one of the
/// ids. A key that is both the user's and learned is the user's, with
/// what the learned copy adds: a copy that arrived by mail can carry a
/// revocation or an end the one in Settings does not have. When such a
/// copy cannot be read back (see [`PgpKey::merged_with`] on size), the key
/// is left out, because what it said about the key is not known. Returns
/// each key once, the user's first.
fn together(ids: &[String], own: &[(AccountId, PgpSecretKey)], learned: &[StoredPgpKey]) -> Vec<SignerKey> {
    let mut keys: Vec<SignerKey> = Vec::new();
    let mut own_fingerprints: Vec<String> = Vec::new();
    for (_, secret) in own {
        let public = secret.public_key();
        let fingerprint = public.fingerprint();
        if own_fingerprints.contains(&fingerprint) || !public.key_ids().iter().any(|id| ids.contains(id)) {
            continue;
        }
        let key = match learned.iter().find(|stored| stored.fingerprint == fingerprint) {
            None => Some(public.clone()),
            Some(stored) => PgpKey::from_bytes_unnamed(&stored.key).map(|copy| public.merged_with(&copy)),
        };
        own_fingerprints.push(fingerprint);
        keys.extend(key.map(|key| SignerKey { key, owner: SignerKeyOwner::User }));
    }
    for stored in learned.iter().filter(|stored| !own_fingerprints.contains(&stored.fingerprint)) {
        let Some(key) = PgpKey::from_bytes_unnamed(&stored.key) else { continue };
        let addresses = stored
            .addresses
            .iter()
            .map(|address| match address.source {
                // Every way of learning a key that exists so far is the
                // address's own announcement.
                PgpKeySource::Autocrypt => address.email.clone(),
            })
            .collect();
        keys.push(SignerKey { key, owner: SignerKeyOwner::Announced(addresses) });
    }
    keys
}

impl Core {
    /// The keys to check a signature with.
    ///
    /// Input: the key ids the signature names its maker by, 16 upper-case
    /// hex characters each. Returns the keys that have one of them: the
    /// user's own, of accounts that are still here, then the ones learned
    /// from mail.
    pub(crate) fn signer_keys(&self, ids: &[String]) -> Result<Vec<SignerKey>> {
        let learned = self.store().pgp_keys_with_ids(ids)?;
        Ok(together(ids, &self.pgp_credentials().items, &learned))
    }
}
