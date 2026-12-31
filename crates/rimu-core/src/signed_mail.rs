//! Signed mail: who signed a message and whether the signature holds, the
//! keys learned from mail, and reading S/MIME mail whose text is wrapped
//! inside its signature.
//!
//! A signature proves that the holder of a key wrote these bytes. The mark
//! the reader shows says more: that the *sender* signed. So a signature
//! counts as good only when the key or certificate names the one `From`
//! address, and only a signature over the whole body is looked at.
//!
//! OpenPGP keys are learned from `Autocrypt` headers, and only from mail
//! whose sender the account's provider vouches for (see `sender_trust.rs`):
//! the header sits outside the signature, so for a forged `From` it would
//! carry the forger's key and the forgery would check out against itself.
//! The user's own keys need no learning (see `signer_keys.rs`).

use rimu_crypto::{
    autocrypt_key, pgp_signature_issuers, smime_content, verify_pgp, verify_smime, PgpKey, PgpOutcome, PgpSigner,
    PgpUnchecked, SmimeOutcome, SmimeSigner,
};
use rimu_mime::{
    autocrypt_headers, is_opaque_signed, no_extract, parse_message, signed_message, with_body_entity, SignatureKind,
    SignedMessage,
};
use rimu_model::{same_mailbox, DocId};
use rimu_store::{MergedPgpKey, NewPgpKey, PgpKeySource, StoredCertificate};

use crate::actions::unix_now;
use crate::error::Result;
use crate::file_messages::is_file_id;
use crate::read::SenderTrust;
use crate::sender_trust::from_field_count;
use crate::signer_keys::{SignerKey, SignerKeyOwner};
use crate::Core;

/// Where the OpenPGP key that checked a signature came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PgpKeyOrigin {
    /// An `Autocrypt` header of the sender's own mail: nothing but that
    /// mail, and the provider's word that it came from the sender's
    /// domain, vouches for the key.
    SenderMail,
    /// A key file the user added for the sender
    /// ([`Core::add_sender_key`]): nothing but that choice vouches for
    /// the key.
    File,
    /// The user's own key, held for one of their accounts.
    OwnKey,
}

/// What became of a key file added for a sender.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SenderKeyImport {
    /// Signatures of the sender's mail are checked with the key now.
    Added,
    /// The file is not an OpenPGP public key that names anybody.
    NotAKey,
    /// The key does not name the sender's address; nothing was kept.
    OtherAddress,
}

/// Why an OpenPGP signature was not relied on, when a missing key is not
/// the reason.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SigningUnchecked {
    /// The signature part holds nothing that can be read as a signature.
    Unreadable,
    /// The signature is made with a hash too weak to rely on (MD5, SHA-1,
    /// RIPEMD-160).
    WeakHash,
    /// The signature is dated more than a day ahead of this Mac's clock.
    FutureDate,
    /// The signature carries its own expiry, which has passed.
    Expired,
    /// The signature fits the sender's key, and the copy of the key Rimu
    /// has holds nothing as old as the message that says what the key was
    /// allowed to do then.
    NoKeyHistory,
    /// The signature fits the sender's key, and the key was not good when
    /// the message was signed: expired, revoked, not made yet or not for
    /// signing.
    KeyNotGood,
}

/// What the signature on a message says.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SigningStatus {
    /// S/MIME: the signature holds, and the certificate names the sender
    /// and chains to a root this Mac trusts.
    SmimeValid {
        /// The sender's address, which the certificate names.
        signer: String,
        /// Who issued the certificate (organisation, or common name).
        issuer: String,
        /// The end of the certificate's validity, Unix seconds.
        valid_until: i64,
    },
    /// OpenPGP: the signature holds and the key names the sender.
    PgpValid {
        /// The sender's address, which the key names.
        signer: String,
        /// The key's key id: 16 upper-case hex characters.
        key_id: String,
        /// Where Rimu got the key.
        key_from: PgpKeyOrigin,
    },
    /// The message was changed after it was signed.
    Invalid,
    /// The signature holds, by a key or certificate that does not name the
    /// sender.
    OtherAddress {
        /// Who signed: the first address the key or certificate names, or
        /// the certificate's name when it has no address.
        signer: String,
        /// The message's `From` address.
        from: String,
    },
    /// S/MIME: the signature holds, by a certificate this Mac does not
    /// trust (unknown issuer, or not a certificate for mail).
    Untrusted {
        /// Who issued the certificate.
        issuer: String,
    },
    /// S/MIME: the signature holds, by a certificate that has expired.
    Expired {
        /// When it expired, Unix seconds.
        expired: i64,
    },
    /// OpenPGP: Rimu has no key of the sender that made the signature, so
    /// nothing was checked.
    NoKey {
        /// The message's `From` address.
        from: String,
    },
    /// OpenPGP: the signature was not relied on for another reason than a
    /// missing key.
    NotChecked {
        /// The reason.
        reason: SigningUnchecked,
    },
}

/// The form of a message to read: for S/MIME mail whose body is wrapped in
/// its signature ("opaque" signing), the message with the body unwrapped.
///
/// Input: the raw message. Returns the same header over the content from
/// inside the signature; any other message, and one whose wrapping cannot
/// be opened, comes back unchanged. The signature is not checked here.
pub(crate) fn readable(raw: Vec<u8>) -> Vec<u8> {
    if !is_opaque_signed(&raw) {
        return raw;
    }
    let content = match signed_message(&raw) {
        Some(SignedMessage::Opaque { cms }) => smime_content(&cms),
        Some(SignedMessage::Detached { .. }) | None => None,
    };
    match content {
        Some(entity) => with_body_entity(&raw, &entity),
        None => raw,
    }
}

/// The one address a message is from.
///
/// Input: the raw message. Returns the `From` address (`rimu_model::mailbox_as_kept`), or
/// `None` when the message has none or several, or has more than one
/// `From` field (readers disagree about which one counts, so no signature
/// is tied to either): a signature is tied to one sender.
fn single_from(raw: &[u8]) -> Option<String> {
    if from_field_count(raw) != 1 {
        return None;
    }
    let parsed = parse_message(raw, &no_extract)?;
    let [address] = parsed.from.as_slice() else { return None };
    address.email.as_deref().map(rimu_model::mailbox_as_kept).filter(|email| !email.is_empty())
}

/// The addresses a key that made a signature is taken to belong to.
///
/// Inputs: the keys the signature was checked with, and the key that made
/// it. The user's own key belongs to every address it names. An address
/// owns a learned key when the key names it in a user id and the address
/// itself announced the key (the store keeps who did, see
/// [`rimu_store::StoredPgpKey::addresses`]): a user id alone is the key
/// holder's own claim and proves nothing about the address, and an
/// announcement of a key that does not name the announcer is not a claim
/// the key backs. The user adding a key file for a sender counts as the
/// announcement. Returns the owners, for a learned key in the order they
/// announced it, each with where the key came from for it; no owners when
/// there are none.
fn key_owners(keys: &[SignerKey], signer: &PgpSigner) -> Vec<(String, PgpKeyOrigin)> {
    let made_it = keys.iter().find(|key| key.key.fingerprint() == signer.fingerprint);
    match made_it.map(|key| &key.owner) {
        Some(SignerKeyOwner::User) => signer.emails.iter().map(|email| (email.clone(), PgpKeyOrigin::OwnKey)).collect(),
        Some(SignerKeyOwner::Announced(addresses)) => addresses
            .iter()
            .filter(|address| signer.emails.iter().any(|named| same_mailbox(named, &address.email)))
            .map(|address| {
                let origin = match address.source {
                    PgpKeySource::Autocrypt => PgpKeyOrigin::SenderMail,
                    PgpKeySource::File => PgpKeyOrigin::File,
                };
                (address.email.clone(), origin)
            })
            .collect(),
        None => Vec::new(),
    }
}

/// Turn an S/MIME check into what the reader is told.
///
/// Inputs: the outcome and the message's `From` address. Returns the
/// status; a good signature by a certificate that does not name the sender
/// is [`SigningStatus::OtherAddress`].
fn smime_status(outcome: SmimeOutcome, from: &str) -> SigningStatus {
    match outcome {
        SmimeOutcome::Invalid => SigningStatus::Invalid,
        SmimeOutcome::Expired(signer) => SigningStatus::Expired { expired: signer.not_after },
        SmimeOutcome::Untrusted(signer) => SigningStatus::Untrusted { issuer: signer.issuer },
        SmimeOutcome::Valid(signer) => {
            if signer.emails.iter().any(|email| same_mailbox(email, from)) {
                SigningStatus::SmimeValid {
                    signer: from.to_string(),
                    issuer: signer.issuer,
                    valid_until: signer.not_after,
                }
            } else {
                let SmimeSigner { emails, name, .. } = signer;
                SigningStatus::OtherAddress {
                    signer: emails.into_iter().next().unwrap_or(name),
                    from: from.to_string(),
                }
            }
        }
    }
}

/// What an OpenPGP signature check means for a message from an address.
///
/// Inputs: the outcome of the check, the keys it was made with and
/// the message's `From` address. A good signature counts for the sender
/// only when the sender is an owner of the key (see [`key_owners`]).
/// Returns the status.
fn pgp_outcome_status(outcome: PgpOutcome, keys: &[SignerKey], from: &str) -> SigningStatus {
    match outcome {
        PgpOutcome::Invalid => SigningStatus::Invalid,
        PgpOutcome::NotChecked(why) => match why {
            PgpUnchecked::NoKey => SigningStatus::NoKey { from: from.to_string() },
            PgpUnchecked::Unreadable => SigningStatus::NotChecked { reason: SigningUnchecked::Unreadable },
            PgpUnchecked::WeakHash => SigningStatus::NotChecked { reason: SigningUnchecked::WeakHash },
            PgpUnchecked::FutureDate => SigningStatus::NotChecked { reason: SigningUnchecked::FutureDate },
            PgpUnchecked::Expired => SigningStatus::NotChecked { reason: SigningUnchecked::Expired },
            PgpUnchecked::NoKeyHistory => SigningStatus::NotChecked { reason: SigningUnchecked::NoKeyHistory },
            PgpUnchecked::KeyNotGood => SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood },
        },
        PgpOutcome::Valid(signer) => {
            let owners = key_owners(keys, &signer);
            if let Some((_, key_from)) = owners.iter().find(|(owner, _)| same_mailbox(owner, from)) {
                SigningStatus::PgpValid { signer: from.to_string(), key_id: signer.key_id, key_from: *key_from }
            } else {
                // Name an owner of the key; for a key nobody that it
                // names has announced, the first address it names
                // that is not the sender.
                let claimed = signer.emails.iter().find(|email| !same_mailbox(email, from)).or(signer.emails.first());
                SigningStatus::OtherAddress {
                    signer: owners.into_iter().next().map(|(owner, _)| owner).or(claimed.cloned()).unwrap_or_default(),
                    from: from.to_string(),
                }
            }
        }
    }
}

impl Core {
    /// The bytes of a message in the form it is read in.
    ///
    /// Input: the id of a stored or file message. Returns its raw bytes,
    /// except that S/MIME mail whose body is wrapped inside its signature
    /// comes back with the body unwrapped (see `readable`), and an
    /// encrypted message comes back decrypted under its own header, or
    /// with an empty text when it does not open (see `encrypted_mail`);
    /// the not-found error as [`Core::raw_message`]. "Show source" keeps using
    /// [`Core::raw_message`].
    pub fn readable_message(&self, doc_id: DocId) -> Result<Vec<u8>> {
        let raw = self.raw_message(doc_id)?;
        Ok(match self.opening(doc_id, &raw)? {
            Some(opening) => readable(opening.message.clone()),
            None => readable(raw),
        })
    }

    /// What the signature on a message says, by the roots this Mac trusts.
    ///
    /// Input: the id of a stored or file message. Returns `None` for
    /// unsigned mail (see [`Core::signing_status_trusting`] for the
    /// rest).
    pub fn signing_status(&self, doc_id: DocId) -> Result<Option<SigningStatus>> {
        self.signing_status_trusting(doc_id, &[])
    }

    /// What the signature on a message says.
    ///
    /// Inputs: the id of a stored or file message, and DER certificates to
    /// trust as S/MIME roots besides the ones this Mac trusts (tests pass
    /// their own root). Only a signature over the whole body counts, and
    /// only for a message with exactly one `From` address. S/MIME is
    /// checked with the certificate in the message; a certificate that
    /// checks out for the sender of a stored message is remembered. OpenPGP
    /// is checked with the user's own keys and the ones Rimu has learned for
    /// the signature's key id; the message's own `Autocrypt` key is learned
    /// first when the message's sender is vouched for (see
    /// `Core::learn_sender_key`).
    /// For encrypted mail the signature looked at is the one inside the
    /// encryption, and a message that does not open has none.
    /// Returns the status, or `None` for mail that is not signed, has no
    /// single sender, is stored with another sender than its `From`
    /// address (see `Core::listed_sender_is`), or is S/MIME on a system
    /// without an S/MIME backend.
    pub fn signing_status_trusting(&self, doc_id: DocId, extra_roots: &[Vec<u8>]) -> Result<Option<SigningStatus>> {
        let raw = self.raw_message(doc_id)?;
        let Some(from) = single_from(&raw) else { return Ok(None) };
        // The mark is shown beside the sender of the list row: none while
        // that row names another address (see `stored_sender_repair`).
        if !self.listed_sender_is(doc_id, &from)? {
            return Ok(None);
        }
        // For encrypted mail the signature is inside: either an OpenPGP
        // signature made together with the encryption, or a signed part
        // that the decrypted text is.
        let opening = self.opening(doc_id, &raw)?;
        let message = match &opening {
            Some(opening) => {
                if let Some((outcome, keys)) = &opening.inner_signature {
                    return Ok(Some(pgp_outcome_status(outcome.clone(), keys, &from)));
                }
                opening.message.as_slice()
            }
            None => raw.as_slice(),
        };
        let Some(signed) = signed_message(message) else { return Ok(None) };
        let outcome = match signed {
            SignedMessage::Opaque { cms } => verify_smime(&cms, None, extra_roots),
            SignedMessage::Detached { kind: SignatureKind::Smime, content, signature } => {
                verify_smime(&signature, Some(&content), extra_roots)
            }
            SignedMessage::Detached { kind: SignatureKind::Pgp, content, signature } => {
                return Ok(Some(self.pgp_status(doc_id, &raw, &from, &content, &signature)?));
            }
        };
        let Some(outcome) = outcome else { return Ok(None) };
        if let SmimeOutcome::Valid(signer) = &outcome {
            if !is_file_id(doc_id) && signer.emails.iter().any(|named| same_mailbox(named, &from)) {
                let stored = StoredCertificate {
                    certificate: signer.certificate.clone(),
                    intermediates: signer.intermediates.clone(),
                };
                self.store().save_smime_certificate(&from, &stored, signer.not_after, unix_now())?;
            }
        }
        Ok(Some(smime_status(outcome, &from)))
    }

    /// Check an OpenPGP signature with the keys Rimu knows: the user's own
    /// and the ones learned from mail (see [`Core::signer_keys`]).
    ///
    /// Inputs: the message, its raw bytes and `From` address, and the
    /// signed bytes and signature taken out of it. Returns the status.
    fn pgp_status(
        &self,
        doc_id: DocId,
        raw: &[u8],
        from: &str,
        content: &[u8],
        signature: &[u8],
    ) -> Result<SigningStatus> {
        self.learn_sender_key(doc_id, raw)?;
        let known = self.signer_keys(&pgp_signature_issuers(signature))?;
        let keys: Vec<PgpKey> = known.iter().map(|known| known.key.clone()).collect();
        Ok(pgp_outcome_status(verify_pgp(content, signature, &keys), &known, from))
    }

    /// Learn the sender's OpenPGP key from a stored message's `Autocrypt`
    /// header.
    ///
    /// Inputs: the message and its raw bytes. The key is remembered when
    /// the message has one well-formed `Autocrypt` header for its one
    /// `From` address and the sender is [`SenderTrust::Verified`]: the
    /// account's provider confirms the mail came from the `From` domain
    /// (or it is the user's own mail), and it is not in Junk. A message
    /// opened from a file teaches nothing. A key Rimu already has is
    /// brought up to date with what this copy adds (see
    /// [`PgpKey::merged_with`]) and gains the sender as one of its
    /// addresses. A copy that names nobody (its owner has revoked every
    /// address in it) is such news for a key Rimu has and nothing
    /// otherwise. Returns whether anything was learned.
    pub(crate) fn learn_sender_key(&self, doc_id: DocId, raw: &[u8]) -> Result<bool> {
        if is_file_id(doc_id) {
            return Ok(false);
        }
        let headers = autocrypt_headers(raw);
        if headers.is_empty() {
            return Ok(false);
        }
        let Some(from) = single_from(raw) else { return Ok(false) };
        match self.sender_rule(doc_id, raw)?.trust {
            SenderTrust::Verified => {}
            SenderTrust::NotVerified | SenderTrust::Junk | SenderTrust::NoSender => return Ok(false),
        }
        let Some(found) = autocrypt_key(&headers, &from) else { return Ok(false) };
        if found.key.emails().is_empty() {
            let fingerprint = found.key.fingerprint();
            let known = self.store().pgp_keys_with_ids(&found.key.key_ids())?;
            if !known.iter().any(|stored| stored.fingerprint == fingerprint) {
                return Ok(false);
            }
        }
        // The newest announcement counts when mail is encrypted to the sender.
        let date = parse_message(raw, &no_extract).and_then(|parsed| parsed.date).unwrap_or(0);
        self.remember_key(&found.key, &found.addr, PgpKeySource::Autocrypt, date)
    }

    /// Check a sender's signatures with a key from a file the user chose
    /// ("Add Key…" on a signed message there is no key for).
    ///
    /// Inputs: the file's bytes (one public key, binary or ASCII-armored)
    /// and the sender's address, as [`SigningStatus::NoKey`] gives it. The
    /// key is kept for that address alone, whatever others it names, and
    /// only when it names it. A key Rimu already has is brought up to date
    /// with what this copy adds. Returns what became of the file.
    pub fn add_sender_key(&self, bytes: &[u8], address: &str) -> Result<SenderKeyImport> {
        let Some(key) = PgpKey::from_bytes(bytes) else { return Ok(SenderKeyImport::NotAKey) };
        let address = rimu_model::mailbox_as_kept(address);
        if !key.emails().iter().any(|named| same_mailbox(named, &address)) {
            return Ok(SenderKeyImport::OtherAddress);
        }
        self.remember_key(&key, &address, PgpKeySource::File, unix_now())?;
        Ok(SenderKeyImport::Added)
    }

    /// Store a key for an address, merged into the copy Rimu has.
    ///
    /// Inputs: the key, the address it is for, how it came to be known and
    /// when: the date of the mail that announced it or of the choice of its
    /// file, Unix seconds. Returns whether anything changed.
    fn remember_key(&self, found: &PgpKey, address: &str, source: PgpKeySource, announced_at: i64) -> Result<bool> {
        let key = NewPgpKey {
            fingerprint: &found.fingerprint(),
            key_ids: &found.key_ids(),
            email: address,
            key: &found.to_bytes(),
            source,
            announced_at,
        };
        // A copy of a key Rimu already has may bring news of it: a
        // revocation, a new subkey, a later expiry.
        let merge = |stored: &[u8]| {
            let merged = PgpKey::from_bytes_unnamed(stored)?.merged_with(found);
            Some(MergedPgpKey { key: merged.to_bytes(), key_ids: merged.key_ids() })
        };
        let changed = self.store().save_pgp_key(&key, unix_now(), &merge)?;
        if changed {
            // What an opened message's signature said may no longer hold.
            self.encryption.keys_changed();
        }
        Ok(changed)
    }
}
