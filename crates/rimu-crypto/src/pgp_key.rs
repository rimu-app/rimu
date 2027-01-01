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

use pgp::composed::{Deserializable, Message, SignedKeyDetails, SignedPublicKey, SignedPublicSubKey};
use pgp::crypto::sym::SymmetricKeyAlgorithm;
use pgp::packet::{RevocationCode, Signature, SignatureType};
use pgp::ser::Serialize;
use pgp::types::{Fingerprint, KeyDetails, SignedUser, Tag, Timestamp};

use crate::pgp_policy::{hash_accepted, signature_expired};
use crate::user_id::{email_of, mailbox_of};

/// The largest key accepted, in bytes. Keys with thousands of third-party
/// signatures exist; nothing in mail needs one over a megabyte.
const MAX_KEY_BYTES: usize = 1024 * 1024;

/// How far over [`MAX_KEY_BYTES`] a stored key may grow by taking in
/// later copies, in bytes. A revocation or a new binding is a few hundred
/// bytes, so a key at the limit still has room for years of news.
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
    /// The same user ids as mailboxes ([`rimu_model::mailbox_key`]: a
    /// local part outside ASCII as the user id has it), each with the
    /// stretches of time its certifications cover: what decides whether
    /// the key may sign mail from a sending address.
    mailboxes: Vec<(String, Vec<Span>)>,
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
        let mut mailboxes: Vec<(String, Vec<Span>)> = Vec::new();
        for user in &key.details.users {
            let by_primary =
                |sig: &&Signature| sig.verify_certification(&key.primary_key, Tag::UserId, &user.id).is_ok();
            let revoked = user
                .signatures
                .iter()
                .filter(|sig| sig.typ() == Some(SignatureType::CertRevocation))
                .any(|sig| by_primary(&sig));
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
            let Some(text) = user.id.as_str() else { continue };
            let (Some(email), Some(mailbox)) = (email_of(text), mailbox_of(text)) else { continue };
            match mailboxes.iter_mut().find(|(known, _)| *known == mailbox) {
                Some((_, known)) => known.extend(spans.iter().copied()),
                None => mailboxes.push((mailbox, spans.clone())),
            }
            match named.iter_mut().find(|(known, _)| *known == email) {
                Some((_, known)) => known.extend(spans),
                None => named.push((email, spans)),
            }
        }
        let emails = named.iter().map(|(email, _)| email.clone()).collect();
        Self { key, named, emails, mailboxes }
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
    /// Nothing is left out for want of room either. Any self-signature
    /// may be the one in force at the time of some message, and one that
    /// allows less than the one before it (no signing, a shorter life)
    /// takes a permission away for exactly the time until the next: left
    /// out, the older, wider one would speak for that time. So the merged
    /// key is whole whatever its size. A key is read back up to a
    /// megabyte and `REVOCATION_ROOM_BYTES`; a merged key over that is
    /// stored all the same and cannot be read back, so it signs for
    /// nobody from then on: a key whose history does not fit is not
    /// believed in part.
    /// Returns the merged key; this key unchanged when the other has a
    /// different fingerprint or adds nothing.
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
            let verified =
                theirs.signatures.iter().filter(|sig| sig.verify_subkey_binding(primary, &theirs.key).is_ok());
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
    /// Returns them (`rimu_model::mailbox_as_kept`) in the key's order; empty only for a key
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
    /// signatures for. Returns the addresses in the key's
    /// order.
    pub(crate) fn emails_at(&self, at: Timestamp) -> Vec<String> {
        let covers = |span: &Span| span.from <= at && span.until.is_none_or(|until| u64::from(at.as_secs()) < until);
        self.named.iter().filter(|(_, spans)| spans.iter().any(covers)).map(|(email, _)| email.clone()).collect()
    }

    /// Whether the key names an address at a moment: what a reader of a
    /// signature made then will hold it to (see `PgpKey::emails_at`).
    ///
    /// Inputs: the address (`rimu_model::mailbox_as_kept`) and the moment as Unix seconds.
    /// Returns false for an address the key never named, and for one
    /// whose user id had run out, was revoked or was not signed yet.
    pub fn names_at(&self, email: &str, at: u32) -> bool {
        self.emails_at(Timestamp::from_secs(at)).iter().any(|named| named == email)
    }

    /// Whether the key has ever named a mailbox: one of its user ids,
    /// signed by the primary key and not revoked, is that mailbox.
    ///
    /// Input: the mailbox in the form mailboxes are compared by
    /// ([`rimu_model::mailbox_key`]). A local part outside ASCII is
    /// compared exactly, so a key for `rémi@` does not name `Rémi@`.
    pub fn names_mailbox(&self, mailbox: &str) -> bool {
        self.mailboxes.iter().any(|(named, _)| named == mailbox)
    }

    /// Whether the key names a mailbox at a moment: as
    /// [`PgpKey::names_at`], for a sending address compared as a mailbox.
    ///
    /// Inputs: the mailbox ([`rimu_model::mailbox_key`]) and the moment
    /// as Unix seconds. Returns false for a mailbox the key never named,
    /// and for one whose user id had run out, was revoked or was not
    /// signed yet.
    pub fn names_mailbox_at(&self, mailbox: &str, at: u32) -> bool {
        let at = Timestamp::from_secs(at);
        let covers = |span: &Span| span.from <= at && span.until.is_none_or(|until| u64::from(at.as_secs()) < until);
        self.mailboxes.iter().any(|(named, spans)| named == mailbox && spans.iter().any(covers))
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

    /// Find a subkey of this certificate by its fingerprint.
    ///
    /// Input: the subkey's fingerprint. Returns the subkey as a
    /// [`Signer`] (its position among this certificate's subkeys, which
    /// is not its position in a secret key's lists), or `None` when no
    /// subkey has that fingerprint.
    pub(crate) fn subkey_with(&self, fingerprint: &Fingerprint) -> Option<Signer> {
        self.key.public_subkeys.iter().position(|sub| sub.key.fingerprint() == *fingerprint).map(Signer::Subkey)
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
        let self_signature = match self.primary_signature_at(at) {
            Ok(signature) => signature,
            Err(standing) => return standing,
        };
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

    /// The self-signature that says what the certificate was worth at a
    /// moment, when it was good at all.
    ///
    /// Input: the moment. Returns the newest self-signature made by then
    /// that had not run out, for a certificate that names somebody, was
    /// not revoked, had been made and had not expired by then; otherwise
    /// how it stood ([`Standing::NotGood`] or [`Standing::Unknown`]). What
    /// the primary key itself may be used for is in the signature's flags
    /// and is not judged here.
    fn primary_signature_at(&self, at: Timestamp) -> Result<&Signature, Standing> {
        if self.emails.is_empty() {
            return Err(Standing::NotGood);
        }
        let primary = &self.key.primary_key;
        let revocations = self
            .key
            .details
            .revocation_signatures
            .iter()
            .filter(|sig| sig.typ() == Some(SignatureType::KeyRevocation) && sig.verify_key(primary).is_ok());
        if revoked_at(revocations, at) || at < primary.created_at() {
            return Err(Standing::NotGood);
        }
        let self_signature = match in_force_at(self.self_signatures(), at) {
            InForce::Found(signature) => signature,
            InForce::RunOut => return Err(Standing::NotGood),
            InForce::OnlyLater | InForce::Nothing => return Err(Standing::Unknown),
        };
        let expiry = self_signature.key_expiration_time().and_then(|duration| duration.as_secs());
        if in_lifetime(primary.created_at(), expiry, at) {
            Ok(self_signature)
        } else {
            Err(Standing::NotGood)
        }
    }

    /// The key of this certificate that mail to its owner is encrypted to
    /// at a moment.
    ///
    /// Input: the moment, the current time. The certificate must be good
    /// then (as for a signature: naming somebody, not revoked, not
    /// expired). A subkey counts when its binding in force allows
    /// encrypting mail or files, it is not revoked or expired and its
    /// algorithm encrypts; of several, the one made last. Without such a
    /// subkey the primary key counts, when its own self-signature allows
    /// encrypting and its algorithm does. A key whose flags say nothing
    /// about encrypting is not used for it. Returns which key, or `None`
    /// when mail cannot be encrypted to this certificate then.
    pub(crate) fn encryption_key_at(&self, at: Timestamp) -> Option<Signer> {
        let self_signature = self.primary_signature_at(at).ok()?;
        let encrypts = |signature: &Signature| {
            let flags = signature.key_flags();
            flags.encrypt_comms() || flags.encrypt_storage()
        };
        let subkeys = self.key.public_subkeys.iter().enumerate();
        let newest = subkeys
            .filter(|(_, sub)| sub.key.algorithm().can_encrypt())
            .filter(|(_, sub)| self.binding_at(sub, at).is_ok_and(encrypts))
            .max_by_key(|(_, sub)| sub.key.created_at());
        if let Some((index, _)) = newest {
            return Some(Signer::Subkey(index));
        }
        (self.key.primary_key.algorithm().can_encrypt() && encrypts(self_signature)).then_some(Signer::Primary)
    }

    /// Whether mail can be encrypted to this key's owner at a moment.
    ///
    /// Input: the moment as Unix seconds. Returns true when the key is not
    /// revoked or expired then and holds a key that is made for
    /// encrypting.
    pub fn can_encrypt_at(&self, at: u32) -> bool {
        self.encryption_key_at(Timestamp::from_secs(at)).is_some()
    }

    /// Whether mail could be encrypted to this key once and no longer can
    /// only because its time ran out.
    ///
    /// Input: the moment as Unix seconds. Returns true when the primary key
    /// or the subkey for encrypting had expired by then and was good right
    /// before that; false for a key mail can be encrypted to, a revoked one
    /// and one that was never made for encrypting.
    pub fn encryption_expired_at(&self, at: u32) -> bool {
        if self.can_encrypt_at(at) {
            return false;
        }
        let primary = &self.key.primary_key;
        let is_revoked = self
            .key
            .details
            .revocation_signatures
            .iter()
            .any(|sig| sig.typ() == Some(SignatureType::KeyRevocation) && sig.verify_key(primary).is_ok());
        if is_revoked {
            return false;
        }
        let end = |created: Timestamp, signature: &Signature| {
            let lifetime = signature.key_expiration_time().and_then(|duration| duration.as_secs())?;
            created.as_secs().checked_add(lifetime).filter(|_| lifetime > 0)
        };
        let of_primary = self.self_signatures().into_iter().filter_map(|sig| end(primary.created_at(), sig));
        let of_subkeys = self.key.public_subkeys.iter().flat_map(|sub| {
            let bindings = sub.signatures.iter().filter(|sig| sig.typ() == Some(SignatureType::SubkeyBinding));
            bindings.filter_map(move |sig| end(sub.key.created_at(), sig))
        });
        of_primary.chain(of_subkeys).filter(|end| *end <= at).any(|end| self.can_encrypt_at(end - 1))
    }

    /// Whether the key's owner reads AES-256 by its own account.
    ///
    /// Input: the moment. Returns whether the self-signature in force
    /// lists AES-256 among the ciphers the owner prefers.
    pub(crate) fn prefers_aes256_at(&self, at: Timestamp) -> bool {
        self.primary_signature_at(at)
            .is_ok_and(|signature| signature.preferred_symmetric_algs().contains(&SymmetricKeyAlgorithm::AES256))
    }

    /// The key as parsed, for the code that encrypts to it.
    pub(crate) fn certificate(&self) -> &SignedPublicKey {
        &self.key
    }

    /// The key cut down to what a correspondent needs: the `keydata` of an
    /// `Autocrypt` header, which is exactly five packets (Autocrypt Level 1,
    /// "OpenPGP Based key data").
    ///
    /// Inputs: the mailbox the key is sent for ([`rimu_model::mailbox_key`])
    /// and the moment as Unix seconds. The packets are the primary key, the
    /// user id of that mailbox with its newest self-signature, and the
    /// subkey mail is encrypted to with its binding. Other user ids and
    /// other people's signatures are nobody's business; a separate subkey
    /// for signing has no place either, so its signatures cannot be checked
    /// with this form. Returns the key in binary form, or `None` when the
    /// key does not name the mailbox then or cannot be put this way: its
    /// primary key may not sign, mail is not encrypted to a subkey of it, or
    /// it would seem to expire at another time.
    pub fn minimal_for(&self, mailbox: &str, at: u32) -> Option<Vec<u8>> {
        if !self.names_mailbox_at(mailbox, at) {
            return None;
        }
        let at = Timestamp::from_secs(at);
        if self.standing_at(Signer::Primary, at) != Standing::Good {
            return None;
        }
        let Signer::Subkey(index) = self.encryption_key_at(at)? else { return None };
        let sub = self.key.public_subkeys.get(index)?;
        let binding = self.binding_at(sub, at).ok()?;
        let primary = &self.key.primary_key;
        let user = self
            .key
            .details
            .users
            .iter()
            .filter(|user| user.id.as_str().and_then(mailbox_of).is_some_and(|named| named == mailbox))
            .find_map(|user| {
                let revoked = user.signatures.iter().any(|sig| {
                    sig.typ() == Some(SignatureType::CertRevocation)
                        && sig.verify_certification(primary, Tag::UserId, &user.id).is_ok()
                });
                let own = user.signatures.iter().filter(|sig| {
                    sig.is_certification()
                        && sig.created().is_some()
                        && hash_accepted(sig)
                        && sig.verify_certification(primary, Tag::UserId, &user.id).is_ok()
                });
                let InForce::Found(newest) = in_force_at(own.collect(), at) else { return None };
                (!revoked).then(|| SignedUser::new(user.id.clone(), vec![newest.clone()]))
            })?;
        let details = SignedKeyDetails::new(Vec::new(), Vec::new(), vec![user], Vec::new());
        let subkey = SignedPublicSubKey::new(sub.key.clone(), vec![binding.clone()]);
        let bytes = SignedPublicKey::new(primary.clone(), details, vec![subkey]).to_bytes().ok()?;
        // Left alone, the one self-signature may say less than the key's others did.
        let sent = PgpKey::from_bytes(&bytes)?;
        let expiry = |key: &PgpKey| key.primary_signature_at(at).map(|signature| signature.key_expiration_time()).ok();
        (sent.standing_at(Signer::Primary, at) == Standing::Good
            && sent.encryption_key_at(at).is_some()
            && expiry(&sent) == expiry(self))
        .then_some(bytes)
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
        on_users.chain(direct).filter(|sig| sig.created().is_some() && hash_accepted(sig)).collect()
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
        let binding = match self.binding_at(sub, at) {
            Ok(binding) => binding,
            Err(standing) => return standing,
        };
        let primary = &self.key.primary_key;
        let back_signed = binding.embedded_signature().is_some_and(|back| {
            hash_accepted(back)
                && back.created().is_some_and(|created| created <= at)
                && !signature_expired(back, u64::from(at.as_secs()))
                && back.verify_primary_key_binding(&sub.key, primary).is_ok()
        });
        if binding.key_flags().sign() && back_signed {
            Standing::Good
        } else {
            Standing::NotGood
        }
    }

    /// The binding that says what a subkey was worth at a moment, the
    /// primary key's own state aside.
    ///
    /// Inputs: the subkey and the moment. Returns the newest binding the
    /// primary key made by then that had not run out, for a subkey that
    /// was not revoked, had been made and had not expired by then;
    /// otherwise how the subkey stood: [`Standing::Unknown`] when this
    /// copy holds only later bindings, [`Standing::NotGood`] for the rest.
    /// What the binding allows is not judged here.
    fn binding_at<'a>(&self, sub: &'a SignedPublicSubKey, at: Timestamp) -> Result<&'a Signature, Standing> {
        let primary = &self.key.primary_key;
        let by_primary = |sig: &&Signature| sig.verify_subkey_binding(primary, &sub.key).is_ok();
        let revocations =
            sub.signatures.iter().filter(|sig| sig.typ() == Some(SignatureType::SubkeyRevocation)).filter(by_primary);
        if revoked_at(revocations, at) || at < sub.key.created_at() {
            return Err(Standing::NotGood);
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
            InForce::OnlyLater => return Err(Standing::Unknown),
            InForce::RunOut | InForce::Nothing => return Err(Standing::NotGood),
        };
        let expiry = binding.key_expiration_time().and_then(|duration| duration.as_secs());
        if in_lifetime(sub.key.created_at(), expiry, at) {
            Ok(binding)
        } else {
            Err(Standing::NotGood)
        }
    }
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
    fn a_key_names_an_address_only_from_when_its_user_id_was_signed() {
        // Made on 1 Jan 2020.
        let key = PgpKey::from_bytes(EXPIRED).unwrap();
        let address = key.emails()[0].clone();
        let day = |y: u32, days: u32| (y - 1970) * 31_557_600 + days * 86_400;
        assert!(!key.names_at(&address, day(2019, 300)), "before the user id was signed");
        assert!(key.names_at(&address, day(2020, 60)));
        assert!(!key.names_at("someone@else.example", day(2020, 60)), "an address it never named");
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
