//! An OpenPGP public key ("certificate") and the questions a signature
//! check asks of it: which addresses it names, which of its keys made a
//! signature, and whether that key was good at the time.
//!
//! rPGP parses keys and checks single signatures but leaves a key's
//! validity to the caller. The rules here are the usual ones: a user id
//! counts when the primary key signed it; the newest valid self-signature
//! sets the primary key's expiry and what it may be used for; a subkey may
//! sign data when its newest valid binding says so and carries the subkey's
//! own back signature; a revocation of any kind ends a key for good.

use std::io::Cursor;

use pgp::composed::{Deserializable, SignedPublicKey, SignedPublicSubKey};
use pgp::packet::{Signature, SignatureType};
use pgp::ser::Serialize;
use pgp::types::{KeyDetails, Tag, Timestamp};

use crate::user_id::email_of;

/// The largest key accepted, in bytes. Keys with thousands of third-party
/// signatures exist; nothing in mail needs one over a megabyte.
const MAX_KEY_BYTES: usize = 1024 * 1024;

/// Which key of a certificate made a signature.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Signer {
    /// The primary key.
    Primary,
    /// The subkey at this position.
    Subkey(usize),
}

/// An OpenPGP public key whose self-signatures have been checked.
#[derive(Debug, Clone)]
pub struct PgpKey {
    /// The key as parsed.
    key: SignedPublicKey,
    /// The addresses of the user ids the primary key signed.
    emails: Vec<String>,
}

impl PgpKey {
    /// Read a public key.
    ///
    /// Input: one key, binary or ASCII-armored (when several follow each
    /// other only the first is read). Returns the key, or `None` when the
    /// bytes are not a public key, are over a megabyte, or carry no user id
    /// with an address that the primary key itself signed: such a key
    /// names nobody, so it can vouch for no sender.
    pub fn from_bytes(bytes: &[u8]) -> Option<Self> {
        if bytes.len() > MAX_KEY_BYTES {
            return None;
        }
        let (key, _) = SignedPublicKey::from_reader_single(Cursor::new(bytes)).ok()?;
        let mut emails: Vec<String> = Vec::new();
        for user in &key.details.users {
            let revoked = user.signatures.iter().any(|sig| sig.typ() == Some(SignatureType::CertRevocation));
            let signed = user
                .signatures
                .iter()
                .any(|sig| sig.is_certification() && sig.verify_certification(&key.primary_key, Tag::UserId, &user.id).is_ok());
            if revoked || !signed {
                continue;
            }
            if let Some(email) = user.id.as_str().and_then(email_of) {
                if !emails.contains(&email) {
                    emails.push(email);
                }
            }
        }
        if emails.is_empty() {
            return None;
        }
        Some(Self { key, emails })
    }

    /// The key in binary form, as [`PgpKey::from_bytes`] reads it.
    ///
    /// Returns the serialized key; empty if it cannot be written (which a
    /// key that was parsed does not do).
    pub fn to_bytes(&self) -> Vec<u8> {
        self.key.to_bytes().unwrap_or_default()
    }

    /// The primary key's fingerprint.
    ///
    /// Returns it as upper-case hex without spaces (40 characters for the
    /// common version 4 keys, 64 for version 6).
    pub fn fingerprint(&self) -> String {
        self.key.primary_key.fingerprint().to_string().to_uppercase()
    }

    /// The primary key's key id, the short name people compare.
    ///
    /// Returns 16 upper-case hex characters.
    pub fn key_id(&self) -> String {
        self.key.primary_key.legacy_key_id().to_string().to_uppercase()
    }

    /// The key ids of the primary key and every subkey, which is what a
    /// signature names its maker by.
    ///
    /// Returns them as 16 upper-case hex characters each, the primary first.
    pub fn key_ids(&self) -> Vec<String> {
        std::iter::once(self.key_id())
            .chain(self.key.public_subkeys.iter().map(|sub| sub.key.legacy_key_id().to_string().to_uppercase()))
            .collect()
    }

    /// The addresses the key names: those of the user ids its primary key
    /// signed and did not revoke.
    ///
    /// Returns them lower-cased, in the key's order, never empty.
    pub fn emails(&self) -> &[String] {
        &self.emails
    }

    /// Find which key of this certificate a signature says made it.
    ///
    /// Input: a data signature. The signature names its maker by
    /// fingerprint, by key id, or both. Returns the first key that matches
    /// either, or `None` when the signature names another certificate (or
    /// nobody).
    pub(crate) fn signer_of(&self, signature: &Signature) -> Option<Signer> {
        let fingerprints = signature.issuer_fingerprint();
        let key_ids = signature.issuer_key_id();
        let named = |key: &dyn KeyDetails| {
            fingerprints.iter().any(|fp| **fp == key.fingerprint())
                || key_ids.iter().any(|id| **id == key.legacy_key_id())
        };
        if named(&self.key.primary_key) {
            return Some(Signer::Primary);
        }
        self.key.public_subkeys.iter().position(|sub| named(&sub.key)).map(Signer::Subkey)
    }

    /// Check a data signature against one key of this certificate.
    ///
    /// Inputs: which key, the signature and the signed bytes. Returns true
    /// when the signature is that key's signature over those bytes. Says
    /// nothing about whether the key was good: see [`PgpKey::usable_at`].
    pub(crate) fn verifies(&self, signer: Signer, signature: &Signature, content: &[u8]) -> bool {
        match signer {
            Signer::Primary => signature.verify(&self.key.primary_key, content).is_ok(),
            Signer::Subkey(index) => {
                self.key.public_subkeys.get(index).is_some_and(|sub| signature.verify(&sub.key, content).is_ok())
            }
        }
    }

    /// Whether one key of this certificate was good for signing data at a
    /// moment.
    ///
    /// Inputs: which key and the moment (a signature's creation time).
    /// The primary key must not be revoked, must exist by then and must
    /// not have expired by then; to sign itself it must not be limited to
    /// other uses. A subkey needs all of that from the primary key and, for
    /// itself, a valid binding that allows signing, no revocation, and the
    /// same for its dates. Returns true when all of it holds.
    pub(crate) fn usable_at(&self, signer: Signer, at: Timestamp) -> bool {
        let primary = &self.key.primary_key;
        if !self.key.details.revocation_signatures.is_empty() {
            return false;
        }
        let self_signature = self.newest_self_signature();
        let expiry = self_signature.and_then(|sig| sig.key_expiration_time()).and_then(|duration| duration.as_secs());
        if !in_lifetime(primary.created_at(), expiry, at) {
            return false;
        }
        match signer {
            Signer::Primary => self_signature.is_none_or(|sig| {
                let flags = sig.key_flags();
                let limited =
                    flags.certify() || flags.encrypt_comms() || flags.encrypt_storage() || flags.authentication();
                flags.sign() || !limited
            }),
            Signer::Subkey(index) => {
                self.key.public_subkeys.get(index).is_some_and(|sub| self.subkey_usable_at(sub, at))
            }
        }
    }

    /// The newest self-signature of the primary key that verifies: a
    /// certification of one of its user ids or a direct key signature.
    ///
    /// Returns it, or `None` when there is none with a creation time.
    fn newest_self_signature(&self) -> Option<&Signature> {
        let primary = &self.key.primary_key;
        let on_users = self.key.details.users.iter().flat_map(|user| {
            user.signatures.iter().filter(move |sig| {
                sig.is_certification() && sig.verify_certification(primary, Tag::UserId, &user.id).is_ok()
            })
        });
        let direct = self.key.details.direct_signatures.iter().filter(|sig| sig.verify_key(primary).is_ok());
        on_users.chain(direct).filter(|sig| sig.created().is_some()).max_by_key(|sig| sig.created())
    }

    /// Whether a subkey was good for signing data at a moment, the primary
    /// key's own state aside.
    ///
    /// Inputs: the subkey and the moment. Returns true when the subkey has
    /// no revocation, its newest valid binding (with a valid back signature
    /// from the subkey) allows signing, and the moment lies in the
    /// subkey's lifetime.
    fn subkey_usable_at(&self, sub: &SignedPublicSubKey, at: Timestamp) -> bool {
        let primary = &self.key.primary_key;
        if sub.signatures.iter().any(|sig| sig.typ() == Some(SignatureType::SubkeyRevocation)) {
            return false;
        }
        let binding = sub
            .signatures
            .iter()
            .filter(|sig| sig.typ() == Some(SignatureType::SubkeyBinding) && sig.created().is_some())
            .filter(|sig| sig.verify_subkey_binding(primary, &sub.key).is_ok())
            .max_by_key(|sig| sig.created());
        let Some(binding) = binding else { return false };
        let back_signed = binding
            .embedded_signature()
            .is_some_and(|back| back.verify_primary_key_binding(&sub.key, primary).is_ok());
        let expiry = binding.key_expiration_time().and_then(|duration| duration.as_secs());
        binding.key_flags().sign() && back_signed && in_lifetime(sub.key.created_at(), expiry, at)
    }
}

/// Whether a moment lies in a key's lifetime.
///
/// Inputs: when the key was made, how many seconds after that it expires
/// (`None` for never) and the moment. Returns true from the creation time
/// up to, not including, the expiry.
fn in_lifetime(created: Timestamp, expires_after: Option<u32>, at: Timestamp) -> bool {
    let (created, at) = (u64::from(created.as_secs()), u64::from(at.as_secs()));
    created <= at && expires_after.is_none_or(|seconds| at < created + u64::from(seconds))
}

#[cfg(test)]
mod tests {
    use super::*;

    const ANNA: &[u8] = include_bytes!("../tests/fixtures/pgp-anna.key");
    const EXPIRED: &[u8] = include_bytes!("../tests/fixtures/pgp-expired.key");

    #[test]
    fn a_key_names_its_addresses_and_ids() {
        let key = PgpKey::from_bytes(ANNA).unwrap();
        assert_eq!(key.emails(), ["anna@petrova.example".to_string()]);
        assert_eq!(key.fingerprint().len(), 40);
        assert_eq!(key.key_id().len(), 16);
        assert!(key.fingerprint().ends_with(&key.key_id()));
        assert_eq!(key.key_ids()[0], key.key_id());
        let again = PgpKey::from_bytes(&key.to_bytes()).unwrap();
        assert_eq!(again.fingerprint(), key.fingerprint());
    }

    #[test]
    fn bytes_that_are_not_a_key_give_none() {
        assert!(PgpKey::from_bytes(b"").is_none());
        assert!(PgpKey::from_bytes(b"not a key at all").is_none());
        assert!(PgpKey::from_bytes(&ANNA[..ANNA.len() / 2]).is_none());
        assert!(PgpKey::from_bytes(&vec![0x99; MAX_KEY_BYTES + 1]).is_none());
    }

    #[test]
    fn a_user_id_the_key_did_not_sign_names_nobody() {
        // Flip a byte inside the user id: its self-signature no longer fits.
        let mut bytes = ANNA.to_vec();
        let at = bytes.windows(4).position(|w| w == b"anna").unwrap();
        bytes[at] = b'e';
        assert!(PgpKey::from_bytes(&bytes).is_none());
    }

    #[test]
    fn a_key_is_good_only_inside_its_lifetime() {
        // Made on 1 Jan 2020, expired on 1 Jun 2020.
        let key = PgpKey::from_bytes(EXPIRED).unwrap();
        let day = |y: u32, days: u32| Timestamp::from_secs((y - 1970) * 31_557_600 + days * 86_400);
        assert!(!key.usable_at(Signer::Primary, day(2019, 300)), "before it was made");
        assert!(key.usable_at(Signer::Primary, day(2020, 60)));
        assert!(!key.usable_at(Signer::Primary, day(2020, 200)), "after it expired");
        assert!(!key.usable_at(Signer::Subkey(0), day(2020, 60)), "it has no subkey");
    }

    #[test]
    fn lifetimes_include_the_start_and_exclude_the_end() {
        let at = Timestamp::from_secs;
        assert!(in_lifetime(at(100), None, at(100)));
        assert!(!in_lifetime(at(100), None, at(99)));
        assert!(in_lifetime(at(100), Some(50), at(149)));
        assert!(!in_lifetime(at(100), Some(50), at(150)));
        assert!(in_lifetime(at(u32::MAX), Some(u32::MAX), at(u32::MAX)));
    }
}
