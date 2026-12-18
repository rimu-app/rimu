//! An OpenPGP public key ("certificate") and the questions a signature
//! check asks of it: which addresses it names, which of its keys made a
//! signature, and whether that key was good at the time.
//!
//! rPGP parses keys and checks single signatures but leaves a key's
//! validity to the caller. The rules here are the usual ones. Only
//! signatures the primary key made itself, with a hash strong enough (see
//! [`crate::pgp_policy`]), are looked at. A user id counts when the primary
//! key signed it and has not revoked it, from the time of that signature
//! on. What a key may do and when it
//! expires is read from the self-signature that was the newest when the
//! message was signed; a key whose older self-signatures have been
//! stripped is judged by the newest it has. A subkey may sign data when
//! that binding says so and carries the subkey's own back signature. A
//! revocation the primary key made ends a key: for good, unless it says
//! the key was merely retired or superseded, in which case signatures made
//! before the revocation still count.

use std::io::Cursor;

use pgp::composed::{Deserializable, Message, SignedPublicKey, SignedPublicSubKey};
use pgp::composed::SignedKeyDetails;
use pgp::packet::{RevocationCode, Signature, SignatureType};
use pgp::ser::Serialize;
use pgp::types::{KeyDetails, Tag, Timestamp};

use crate::pgp_policy::{hash_accepted, SignatureUse};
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
    /// The addresses of the user ids the primary key signed and did not
    /// revoke, each with the time of the oldest such signature (`None`
    /// for a signature that carries no time).
    named: Vec<(String, Option<Timestamp>)>,
    /// Those addresses alone, in the key's order.
    emails: Vec<String>,
}

impl PgpKey {
    /// Read a public key that names somebody.
    ///
    /// Input: one key, binary or ASCII-armored (when several follow each
    /// other only the first is read). Returns the key, or `None` when the
    /// bytes are not a public key, are over a megabyte, or carry no user id
    /// with an address that the primary key itself signed: such a key
    /// names nobody, so it can vouch for no sender.
    pub fn from_bytes(bytes: &[u8]) -> Option<Self> {
        Self::from_bytes_unnamed(bytes).filter(|key| !key.emails.is_empty())
    }

    /// Read a public key, whether or not it names anybody.
    ///
    /// Input: one key, as for [`PgpKey::from_bytes`]. This is for a copy
    /// of a key that is already known, or may be: a copy in which the
    /// owner has revoked every address still carries that news, and a
    /// stored key that took such news in names nobody afterwards. Returns
    /// the key, or `None` when the bytes are not a public key or are over
    /// a megabyte.
    pub fn from_bytes_unnamed(bytes: &[u8]) -> Option<Self> {
        if bytes.len() > MAX_KEY_BYTES {
            return None;
        }
        let (key, _) = SignedPublicKey::from_reader_single(Cursor::new(bytes)).ok()?;
        Some(Self::from_key(key))
    }

    /// Wrap a parsed key.
    ///
    /// Input: the key. A user id counts when the primary key certified it
    /// (with a hash strong enough) and did not revoke it; a revocation
    /// ends a user id for all time. Returns the key with the addresses of
    /// those user ids, which may be none.
    pub(crate) fn from_key(key: SignedPublicKey) -> Self {
        let mut named: Vec<(String, Option<Timestamp>)> = Vec::new();
        for user in &key.details.users {
            let by_primary =
                |sig: &&Signature| sig.verify_certification(&key.primary_key, Tag::UserId, &user.id).is_ok();
            let revoked =
                user.signatures.iter().filter(|sig| sig.typ() == Some(SignatureType::CertRevocation)).any(|sig| by_primary(&sig));
            let since: Vec<Option<Timestamp>> = user
                .signatures
                .iter()
                .filter(|sig| sig.is_certification() && hash_accepted(sig, SignatureUse::OwnKey))
                .filter(by_primary)
                .map(|sig| sig.created())
                .collect();
            if revoked || since.is_empty() {
                continue;
            }
            // `None` sorts first: a signature without a time counts always.
            let since = since.into_iter().min().flatten();
            let Some(email) = user.id.as_str().and_then(email_of) else { continue };
            match named.iter_mut().find(|(known, _)| *known == email) {
                Some((_, known_since)) => *known_since = (*known_since).min(since),
                None => named.push((email, since)),
            }
        }
        let emails = named.iter().map(|(email, _)| email.clone()).collect();
        Self { key, named, emails }
    }

    /// This key with everything another copy of it adds.
    ///
    /// Input: another copy of the same key, such as a newer export. Taken
    /// from it are the signatures the primary key itself made and this
    /// copy lacks: revocations of the key, of a user id or of a subkey,
    /// direct key signatures, certifications of user ids (with user ids
    /// this copy has not seen), and subkey bindings (with subkeys this
    /// copy has not seen). Nothing is ever dropped, so an older copy
    /// cannot undo a revocation, and a signature that does not verify
    /// against the primary key is not taken. A revocation of the last
    /// user id is taken like any other: the merged key then names nobody.
    /// Returns the merged key; this key unchanged when the other has a
    /// different fingerprint, adds nothing, or would make the key larger
    /// than a megabyte.
    pub fn merged_with(&self, other: &PgpKey) -> PgpKey {
        if other.key.primary_key.fingerprint() != self.key.primary_key.fingerprint() {
            return self.clone();
        }
        let primary = &self.key.primary_key;
        let mut key = self.key.clone();
        let SignedKeyDetails { revocation_signatures, direct_signatures, users, user_attributes: _ } = &mut key.details;
        for sig in &other.key.details.revocation_signatures {
            if !revocation_signatures.contains(sig) && sig.verify_key(primary).is_ok() {
                revocation_signatures.push(sig.clone());
            }
        }
        for sig in &other.key.details.direct_signatures {
            if !direct_signatures.contains(sig) && sig.verify_key(primary).is_ok() {
                direct_signatures.push(sig.clone());
            }
        }
        for theirs in &other.key.details.users {
            let verified = theirs
                .signatures
                .iter()
                .filter(|sig| sig.verify_certification(primary, Tag::UserId, &theirs.id).is_ok());
            match users.iter_mut().find(|ours| ours.id == theirs.id) {
                Some(ours) => {
                    for sig in verified {
                        if !ours.signatures.contains(sig) {
                            ours.signatures.push(sig.clone());
                        }
                    }
                }
                None => {
                    let mut user = theirs.clone();
                    user.signatures = verified.cloned().collect();
                    if !user.signatures.is_empty() {
                        users.push(user);
                    }
                }
            }
        }
        for theirs in &other.key.public_subkeys {
            let verified = theirs.signatures.iter().filter(|sig| sig.verify_subkey_binding(primary, &theirs.key).is_ok());
            let known = key.public_subkeys.iter_mut().find(|ours| ours.key.fingerprint() == theirs.key.fingerprint());
            match known {
                Some(ours) => {
                    for sig in verified {
                        if !ours.signatures.contains(sig) {
                            ours.signatures.push(sig.clone());
                        }
                    }
                }
                None => {
                    let mut subkey = theirs.clone();
                    subkey.signatures = verified.cloned().collect();
                    if !subkey.signatures.is_empty() {
                        key.public_subkeys.push(subkey);
                    }
                }
            }
        }
        let merged = Self::from_key(key);
        if merged.to_bytes().len() <= MAX_KEY_BYTES {
            merged
        } else {
            self.clone()
        }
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
    /// Returns them lower-cased, in the key's order; empty only for a key
    /// read with [`PgpKey::from_bytes_unnamed`] or merged with a copy that
    /// revokes its addresses.
    pub fn emails(&self) -> &[String] {
        &self.emails
    }

    /// The addresses the key named at a moment.
    ///
    /// Input: the moment (a signature's creation time). An address counts
    /// from the time of the oldest signature the primary key put on its
    /// user id; a revoked one never counts. When the key carries no
    /// self-signature as old as the moment (keys are often published with
    /// their older signatures stripped), every address it names counts,
    /// as in [`in_force_at`]. Returns the addresses lower-cased, in the
    /// key's order.
    pub(crate) fn emails_at(&self, at: Timestamp) -> Vec<String> {
        let by_then = |since: &Option<Timestamp>| since.is_none_or(|since| since <= at);
        let stripped = !self.self_signatures().iter().any(|sig| sig.created().is_some_and(|created| created <= at));
        self.named.iter().filter(|(_, since)| stripped || by_then(since)).map(|(email, _)| email.clone()).collect()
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

    /// Check a signature that travels inside an OpenPGP message against
    /// one key of this certificate.
    ///
    /// Inputs: which key, the message (decrypted, decompressed and read to
    /// its end) and the position of the signature in it. Returns true when
    /// that signature is the key's signature over the message's text. Says
    /// nothing about whether the key was good: see [`PgpKey::usable_at`].
    pub(crate) fn verifies_inside(&self, signer: Signer, message: &Message<'_>, index: usize) -> bool {
        match signer {
            Signer::Primary => message.verify_nested_explicit(index, &self.key.primary_key).is_ok(),
            Signer::Subkey(position) => self
                .key
                .public_subkeys
                .get(position)
                .is_some_and(|sub| message.verify_nested_explicit(index, &sub.key).is_ok()),
        }
    }

    /// Whether one key of this certificate was good for signing data at a
    /// moment.
    ///
    /// Inputs: which key and the moment (a signature's creation time).
    /// The primary key must not be revoked by then (see [`revoked_at`]),
    /// must exist by then and must not have expired by then; to sign
    /// itself it must not be limited to other uses. Expiry and uses come
    /// from the self-signature in force at the moment (see
    /// [`in_force_at`]). A subkey needs all of that from the primary key
    /// and, for itself, a binding in force at the moment that allows
    /// signing, no revocation by then, and the same for its dates. A key
    /// that names nobody (every user id revoked or never signed) signs
    /// for nobody. Returns true when all of it holds.
    pub(crate) fn usable_at(&self, signer: Signer, at: Timestamp) -> bool {
        if self.emails.is_empty() {
            return false;
        }
        let primary = &self.key.primary_key;
        let revocations = self
            .key
            .details
            .revocation_signatures
            .iter()
            .filter(|sig| sig.typ() == Some(SignatureType::KeyRevocation) && sig.verify_key(primary).is_ok());
        if revoked_at(revocations, at) {
            return false;
        }
        let self_signature = in_force_at(self.self_signatures(), at);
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

    /// The self-signatures of the primary key that verify: certifications
    /// of its user ids and direct key signatures, with a hash strong
    /// enough and a creation time.
    ///
    /// Returns them in the key's order.
    fn self_signatures(&self) -> Vec<&Signature> {
        let primary = &self.key.primary_key;
        let on_users = self.key.details.users.iter().flat_map(|user| {
            user.signatures.iter().filter(move |sig| {
                sig.is_certification() && sig.verify_certification(primary, Tag::UserId, &user.id).is_ok()
            })
        });
        let direct = self
            .key
            .details
            .direct_signatures
            .iter()
            .filter(|sig| sig.typ() == Some(SignatureType::Key) && sig.verify_key(primary).is_ok());
        on_users
            .chain(direct)
            .filter(|sig| sig.created().is_some() && hash_accepted(sig, SignatureUse::OwnKey))
            .collect()
    }

    /// Whether a subkey was good for signing data at a moment, the primary
    /// key's own state aside.
    ///
    /// Inputs: the subkey and the moment. Returns true when the primary
    /// key has not revoked the subkey by then, the binding in force at the
    /// moment allows signing and carries a valid back signature from the
    /// subkey, and the moment lies in the subkey's lifetime.
    fn subkey_usable_at(&self, sub: &SignedPublicSubKey, at: Timestamp) -> bool {
        let primary = &self.key.primary_key;
        let by_primary = |sig: &&Signature| sig.verify_subkey_binding(primary, &sub.key).is_ok();
        let revocations =
            sub.signatures.iter().filter(|sig| sig.typ() == Some(SignatureType::SubkeyRevocation)).filter(by_primary);
        if revoked_at(revocations, at) {
            return false;
        }
        let bindings: Vec<&Signature> = sub
            .signatures
            .iter()
            .filter(|sig| sig.typ() == Some(SignatureType::SubkeyBinding) && sig.created().is_some())
            .filter(|sig| hash_accepted(sig, SignatureUse::OwnKey))
            .filter(by_primary)
            .collect();
        let Some(binding) = in_force_at(bindings, at) else { return false };
        let back_signed = binding.embedded_signature().is_some_and(|back| {
            hash_accepted(back, SignatureUse::OwnKey) && back.verify_primary_key_binding(&sub.key, primary).is_ok()
        });
        let expiry = binding.key_expiration_time().and_then(|duration| duration.as_secs());
        binding.key_flags().sign() && back_signed && in_lifetime(sub.key.created_at(), expiry, at)
    }
}

/// The signature that was in force at a moment.
///
/// Inputs: signatures of one kind over one thing (a key's self-signatures,
/// or the bindings of one subkey), each with a creation time, and the
/// moment. A newer signature replaces an older one from its creation time
/// on. Returns the newest one made at or before the moment; when all were
/// made later (keys are often published with their older signatures
/// stripped), the newest of all; `None` for an empty list.
fn in_force_at(signatures: Vec<&Signature>, at: Timestamp) -> Option<&Signature> {
    let by_then = signatures.iter().filter(|sig| sig.created().is_some_and(|created| created <= at));
    by_then.max_by_key(|sig| sig.created()).or_else(|| signatures.iter().max_by_key(|sig| sig.created())).copied()
}

/// Whether revocations end a key for a signature made at a moment.
///
/// Inputs: revocations that verify against the primary key, and the
/// moment. A revocation that says the key was superseded or retired counts
/// from its own creation time on: what the key signed before stays good.
/// Any other (compromised, no reason given, a reason this build does not
/// know, or no creation time) counts for all time, since a stolen key can
/// sign with any date. Returns true when one of them counts at the moment.
fn revoked_at<'a>(revocations: impl Iterator<Item = &'a Signature>, at: Timestamp) -> bool {
    revocations.into_iter().any(|revocation| {
        let soft = match revocation.revocation_reason_code() {
            Some(RevocationCode::KeySuperseded | RevocationCode::KeyRetired) => true,
            Some(
                RevocationCode::NoReason
                | RevocationCode::KeyCompromised
                | RevocationCode::CertUserIdInvalid
                | RevocationCode::Private100
                | RevocationCode::Private101
                | RevocationCode::Private102
                | RevocationCode::Private103
                | RevocationCode::Private104
                | RevocationCode::Private105
                | RevocationCode::Private106
                | RevocationCode::Private107
                | RevocationCode::Private108
                | RevocationCode::Private109
                | RevocationCode::Private110
                | RevocationCode::Other(_),
            )
            | None => false,
        };
        !soft || revocation.created().is_none_or(|created| created <= at)
    })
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
