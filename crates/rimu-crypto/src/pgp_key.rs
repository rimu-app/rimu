//! An OpenPGP public key ("certificate") and the questions a signature
//! check asks of it: which addresses it names, which of its keys made a
//! signature, and whether that key was good at the time.
//!
//! rPGP parses keys and checks single signatures but leaves a key's
//! validity to the caller. The rules here are the usual ones. Only
//! signatures the primary key made itself, with a hash strong enough (see
//! [`crate::pgp_policy`]), are looked at. A user id counts when the primary
//! key signed it and has not revoked it, from the time of that signature
//! until the signature runs out, if it says it does. What a key may do
//! and when it expires is read from the self-signature that was the
//! newest when the message was signed, among those that had not run out.
//! A copy of a key that holds no self-signature as old as the message
//! (keys are often published with their older signatures stripped) cannot
//! say what the key was allowed to do then: its standing is unknown and
//! nothing it signed then is attributed. A subkey may sign data when
//! its binding says so and carries the subkey's own back signature. A
//! revocation the primary key made ends a key: for good, unless it says
//! the key was merely retired or superseded, in which case signatures made
//! before the revocation still count.

use std::io::Cursor;

use pgp::composed::{Deserializable, Message, SignedPublicKey, SignedPublicSubKey};
use pgp::composed::SignedKeyDetails;
use pgp::packet::{RevocationCode, Signature, SignatureType};
use pgp::ser::Serialize;
use pgp::types::{KeyDetails, Tag, Timestamp};

use crate::pgp_policy::{hash_accepted, signature_expired};
use crate::user_id::email_of;

/// The largest key accepted, in bytes. Keys with thousands of third-party
/// signatures exist; nothing in mail needs one over a megabyte.
const MAX_KEY_BYTES: usize = 1024 * 1024;

/// How far over [`MAX_KEY_BYTES`] a stored key may grow by taking in
/// revocations alone, in bytes. A revocation is a few hundred bytes, and
/// news that a key or one of its parts has ended is never dropped for
/// want of room.
const REVOCATION_ROOM_BYTES: usize = 64 * 1024;

/// How good a key was for signing data at a moment.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Standing {
    /// The key was allowed to sign then.
    Good,
    /// The key was not: revoked, expired, not made yet, not for signing,
    /// or its own signatures had run out.
    NotGood,
    /// This copy of the key holds no self-signature (or, for a subkey, no
    /// binding) as old as the moment, so it cannot say.
    Unknown,
}

/// The stretch of time a user id certification covers.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Span {
    /// When the certification was made.
    from: Timestamp,
    /// The Unix second it runs out at; `None` for never.
    until: Option<u64>,
}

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
    /// revoke, each with the stretches of time its certifications cover.
    named: Vec<(String, Vec<Span>)>,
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
    /// a megabyte plus the room a stored key has for revocations.
    pub fn from_bytes_unnamed(bytes: &[u8]) -> Option<Self> {
        if bytes.len() > MAX_KEY_BYTES + REVOCATION_ROOM_BYTES {
            return None;
        }
        let (key, _) = SignedPublicKey::from_reader_single(Cursor::new(bytes)).ok()?;
        Some(Self::from_key(key))
    }

    /// Wrap a parsed key.
    ///
    /// Input: the key. A user id counts when the primary key certified it
    /// (with a hash strong enough, in a signature that says when it was
    /// made) and did not revoke it; a revocation ends a user id for all
    /// time. Returns the key with the addresses of those user ids, which
    /// may be none.
    pub(crate) fn from_key(key: SignedPublicKey) -> Self {
        let mut named: Vec<(String, Vec<Span>)> = Vec::new();
        for user in &key.details.users {
            let by_primary =
                |sig: &&Signature| sig.verify_certification(&key.primary_key, Tag::UserId, &user.id).is_ok();
            let revoked =
                user.signatures.iter().filter(|sig| sig.typ() == Some(SignatureType::CertRevocation)).any(|sig| by_primary(&sig));
            let spans: Vec<Span> = user
                .signatures
                .iter()
                .filter(|sig| sig.is_certification() && hash_accepted(sig))
                .filter(by_primary)
                .filter_map(|sig| Some(Span { from: sig.created()?, until: runs_out_at(sig) }))
                .collect();
            if revoked || spans.is_empty() {
                continue;
            }
            let Some(email) = user.id.as_str().and_then(email_of) else { continue };
            match named.iter_mut().find(|(known, _)| *known == email) {
                Some((_, known)) => known.extend(spans),
                None => named.push((email, spans)),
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
    ///
    /// A merged key over a megabyte is not kept whole: this key then
    /// takes in only what can take a permission away, which may take it
    /// past the megabyte by [`REVOCATION_ROOM_BYTES`]. That is every
    /// revocation, also of a user id or subkey this copy has not seen
    /// (it comes in with its revocations, so that an older copy cannot
    /// bring it in without them), and for the key itself and each user
    /// id and subkey the other copy's newest self-signature when it is
    /// newer than all this copy holds, because the newest one is the one
    /// in force and may allow less (no signing, a shorter life). Should
    /// even those not fit, they are taken all the same and the result is
    /// too large to be read back, so the key signs for nobody from then
    /// on: a key that cannot be checked safely is not believed.
    /// Returns the merged key; this key unchanged when the other has a
    /// different fingerprint or adds nothing.
    pub fn merged_with(&self, other: &PgpKey) -> PgpKey {
        if other.key.primary_key.fingerprint() != self.key.primary_key.fingerprint() {
            return self.clone();
        }
        let merged = self.merged(other, false);
        if merged.to_bytes().len() <= MAX_KEY_BYTES {
            merged
        } else {
            self.merged(other, true)
        }
    }

    /// This key with what another copy of the same key adds.
    ///
    /// Inputs: the other copy (same fingerprint) and whether to take only
    /// what can take a permission away (see [`news`]). Only signatures
    /// that verify against the primary key are taken. Returns the merged
    /// key, whatever its size.
    fn merged(&self, other: &PgpKey, restrictions_only: bool) -> PgpKey {
        let primary = &self.key.primary_key;
        let mut key = self.key.clone();
        let SignedKeyDetails { revocation_signatures, direct_signatures, users, user_attributes: _ } = &mut key.details;
        let verified = other.key.details.revocation_signatures.iter().filter(|sig| sig.verify_key(primary).is_ok());
        for sig in news(revocation_signatures, verified.collect(), restrictions_only) {
            revocation_signatures.push(sig.clone());
        }
        let verified = other.key.details.direct_signatures.iter().filter(|sig| sig.verify_key(primary).is_ok());
        for sig in news(direct_signatures, verified.collect(), restrictions_only) {
            direct_signatures.push(sig.clone());
        }
        for theirs in &other.key.details.users {
            let verified: Vec<&Signature> = theirs
                .signatures
                .iter()
                .filter(|sig| sig.verify_certification(primary, Tag::UserId, &theirs.id).is_ok())
                .collect();
            match users.iter_mut().find(|ours| ours.id == theirs.id) {
                Some(ours) => {
                    for sig in news(&ours.signatures, verified, restrictions_only) {
                        ours.signatures.push(sig.clone());
                    }
                }
                None => {
                    let mut user = theirs.clone();
                    user.signatures = news(&[], verified, restrictions_only).into_iter().cloned().collect();
                    if !user.signatures.is_empty() {
                        users.push(user);
                    }
                }
            }
        }
        for theirs in &other.key.public_subkeys {
            let verified: Vec<&Signature> = theirs
                .signatures
                .iter()
                .filter(|sig| sig.verify_subkey_binding(primary, &theirs.key).is_ok())
                .collect();
            let known = key.public_subkeys.iter_mut().find(|ours| ours.key.fingerprint() == theirs.key.fingerprint());
            match known {
                Some(ours) => {
                    for sig in news(&ours.signatures, verified, restrictions_only) {
                        ours.signatures.push(sig.clone());
                    }
                }
                None => {
                    let mut subkey = theirs.clone();
                    subkey.signatures = news(&[], verified, restrictions_only).into_iter().cloned().collect();
                    if !subkey.signatures.is_empty() {
                        key.public_subkeys.push(subkey);
                    }
                }
            }
        }
        Self::from_key(key)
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
    /// while a signature the primary key put on its user id covers the
    /// moment: made by then and not run out by then. A revoked one never
    /// counts, and neither does one this copy of the key holds only later
    /// signatures for. Returns the addresses lower-cased, in the key's
    /// order.
    pub(crate) fn emails_at(&self, at: Timestamp) -> Vec<String> {
        let covers = |span: &Span| span.from <= at && span.until.is_none_or(|until| u64::from(at.as_secs()) < until);
        self.named.iter().filter(|(_, spans)| spans.iter().any(covers)).map(|(email, _)| email.clone()).collect()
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
    /// Inputs and rules as [`PgpKey::standing_at`]. Returns true only for
    /// [`Standing::Good`].
    #[cfg(test)]
    pub(crate) fn usable_at(&self, signer: Signer, at: Timestamp) -> bool {
        self.standing_at(signer, at) == Standing::Good
    }

    /// How good one key of this certificate was for signing data at a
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
    /// for nobody. Returns [`Standing::Good`] when all of it holds,
    /// [`Standing::Unknown`] when the key was not ended by then and this
    /// copy holds only later self-signatures or bindings, and
    /// [`Standing::NotGood`] otherwise.
    pub(crate) fn standing_at(&self, signer: Signer, at: Timestamp) -> Standing {
        if self.emails.is_empty() {
            return Standing::NotGood;
        }
        let primary = &self.key.primary_key;
        let revocations = self
            .key
            .details
            .revocation_signatures
            .iter()
            .filter(|sig| sig.typ() == Some(SignatureType::KeyRevocation) && sig.verify_key(primary).is_ok());
        if revoked_at(revocations, at) || at < primary.created_at() {
            return Standing::NotGood;
        }
        let self_signature = match in_force_at(self.self_signatures(), at) {
            InForce::Found(signature) => signature,
            InForce::RunOut => return Standing::NotGood,
            InForce::OnlyLater | InForce::Nothing => return Standing::Unknown,
        };
        let expiry = self_signature.key_expiration_time().and_then(|duration| duration.as_secs());
        if !in_lifetime(primary.created_at(), expiry, at) {
            return Standing::NotGood;
        }
        match signer {
            Signer::Primary => {
                let flags = self_signature.key_flags();
                let limited =
                    flags.certify() || flags.encrypt_comms() || flags.encrypt_storage() || flags.authentication();
                if flags.sign() || !limited {
                    Standing::Good
                } else {
                    Standing::NotGood
                }
            }
            Signer::Subkey(index) => match self.key.public_subkeys.get(index) {
                Some(sub) => self.subkey_standing_at(sub, at),
                None => Standing::NotGood,
            },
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
            .filter(|sig| sig.created().is_some() && hash_accepted(sig))
            .collect()
    }

    /// How good a subkey was for signing data at a moment, the primary
    /// key's own state aside.
    ///
    /// Inputs: the subkey and the moment. Returns [`Standing::Good`] when
    /// the primary key has not revoked the subkey by then, the binding in
    /// force at the moment allows signing and carries a valid back
    /// signature from the subkey that was itself made by the moment and
    /// had not run out (it can state a lifetime of its own), and the
    /// moment lies in the subkey's lifetime; [`Standing::Unknown`] when the subkey existed and was not
    /// revoked by then and this copy holds only later bindings;
    /// [`Standing::NotGood`] otherwise.
    fn subkey_standing_at(&self, sub: &SignedPublicSubKey, at: Timestamp) -> Standing {
        let primary = &self.key.primary_key;
        let by_primary = |sig: &&Signature| sig.verify_subkey_binding(primary, &sub.key).is_ok();
        let revocations =
            sub.signatures.iter().filter(|sig| sig.typ() == Some(SignatureType::SubkeyRevocation)).filter(by_primary);
        if revoked_at(revocations, at) || at < sub.key.created_at() {
            return Standing::NotGood;
        }
        let bindings: Vec<&Signature> = sub
            .signatures
            .iter()
            .filter(|sig| sig.typ() == Some(SignatureType::SubkeyBinding) && sig.created().is_some())
            .filter(|sig| hash_accepted(sig))
            .filter(by_primary)
            .collect();
        let binding = match in_force_at(bindings, at) {
            InForce::Found(binding) => binding,
            InForce::OnlyLater => return Standing::Unknown,
            InForce::RunOut | InForce::Nothing => return Standing::NotGood,
        };
        let back_signed = binding
            .embedded_signature()
            .is_some_and(|back| {
                hash_accepted(back)
                    && back.created().is_some_and(|created| created <= at)
                    && !signature_expired(back, u64::from(at.as_secs()))
                    && back.verify_primary_key_binding(&sub.key, primary).is_ok()
            });
        let expiry = binding.key_expiration_time().and_then(|duration| duration.as_secs());
        if binding.key_flags().sign() && back_signed && in_lifetime(sub.key.created_at(), expiry, at) {
            Standing::Good
        } else {
            Standing::NotGood
        }
    }
}

/// Whether a signature ends something: the key, a user id or a subkey.
///
/// Input: a signature. Returns true for the three kinds of revocation.
fn is_revocation(signature: &Signature) -> bool {
    matches!(
        signature.typ(),
        Some(SignatureType::KeyRevocation | SignatureType::CertRevocation | SignatureType::SubkeyRevocation)
    )
}

/// The signatures another copy of a key adds to one part of it.
///
/// Inputs: the signatures this copy holds on the part (the key itself, a
/// user id or a subkey; empty for a part it has not seen), the other
/// copy's signatures on the same part that verify against the primary
/// key, and whether to take only what can take a permission away.
/// Returns the ones to add, none of which this copy holds. Without the
/// limit that is all of them. With it: every revocation, and the other
/// copy's newest signature of any other kind when it is newer than every
/// such signature held here (or none is held), since the newest
/// self-signature is the one in force from its date on and may allow
/// less than the ones before it. Older ones are left out: they are
/// history, and history is what there is no room for.
fn news<'a>(ours: &[Signature], theirs: Vec<&'a Signature>, restrictions_only: bool) -> Vec<&'a Signature> {
    let new: Vec<&Signature> = theirs.into_iter().filter(|sig| !ours.contains(sig)).collect();
    if !restrictions_only {
        return new;
    }
    let newest_held = ours.iter().filter(|sig| !is_revocation(sig)).filter_map(Signature::created).max();
    let newest = new
        .iter()
        .copied()
        .filter(|sig| !is_revocation(sig) && sig.created().is_some())
        .max_by_key(|sig| sig.created())
        .filter(|sig| sig.created() > newest_held);
    new.iter().copied().filter(|sig| is_revocation(sig)).chain(newest).collect()
}

/// The Unix second a signature runs out at.
///
/// Input: a signature. Returns its creation time plus the lifetime it
/// states; `None` for one that never runs out. One that states a lifetime
/// and no creation time has run out from the start (second 0).
pub(crate) fn runs_out_at(signature: &Signature) -> Option<u64> {
    let lifetime = signature.signature_expiration_time().and_then(|duration| duration.as_secs())?;
    Some(signature.created().map_or(0, |created| u64::from(created.as_secs()) + u64::from(lifetime)))
}

/// What a set of self-signatures says about a moment.
#[derive(Debug, Clone, Copy)]
enum InForce<'a> {
    /// The signature in force at the moment.
    Found(&'a Signature),
    /// Signatures were made by the moment, and every one had run out.
    RunOut,
    /// Every signature was made after the moment.
    OnlyLater,
    /// There are no signatures.
    Nothing,
}

/// The signature that was in force at a moment.
///
/// Inputs: signatures of one kind over one thing (a key's self-signatures,
/// or the bindings of one subkey), each with a creation time, and the
/// moment. A newer signature replaces an older one from its creation time
/// on, and one that has run out by the moment is not in force. Returns
/// the newest one made at or before the moment that had not run out, or
/// why there is none. A signature made later never counts: what a key was
/// allowed afterwards says nothing about the moment.
fn in_force_at(signatures: Vec<&Signature>, at: Timestamp) -> InForce<'_> {
    if signatures.is_empty() {
        return InForce::Nothing;
    }
    let by_then: Vec<&Signature> =
        signatures.into_iter().filter(|sig| sig.created().is_some_and(|created| created <= at)).collect();
    if by_then.is_empty() {
        return InForce::OnlyLater;
    }
    let alive = by_then.into_iter().filter(|sig| !signature_expired(sig, u64::from(at.as_secs())));
    alive.max_by_key(|sig| sig.created()).map_or(InForce::RunOut, InForce::Found)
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
