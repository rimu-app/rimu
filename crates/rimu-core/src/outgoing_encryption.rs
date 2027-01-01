//! Encrypting outgoing mail with OpenPGP or S/MIME.
//!
//! The writer closes a lock on one message. That it is to be encrypted,
//! and with which kind, is fixed when the message is queued; the
//! encryption is made when the message is handed to the server
//! ([`Core::encrypt_for_sending`]), with the keys known then, so a key that
//! was revoked or replaced while the message waited is not used. Everyone
//! the message goes to must have a key. When one is missing the message
//! stays in the Outbox with the reason: it never goes readable instead, and
//! never to a part of the people.
//!
//! Encrypted mail is always signed with the same kind, whatever the account
//! does with other mail, and always encrypted to the sender too, who could
//! not read the copy in Sent otherwise. A draft of such a message is kept on
//! the server encrypted to the user alone.

use rimu_crypto::{
    autocrypt_field, encrypt_pgp, encrypt_smime, PgpEncryptError, PgpKey, PgpSecretKey, SmimeEncryptError,
};
use rimu_mime::{
    encrypted_pgp_message, encrypted_smime_message, no_extract, parse_message, protected_entity, signed_multipart,
    with_header_field, without_draft_original, SignatureKind,
};
use rimu_model::{mailbox_key, Address};
use rimu_store::{AccountId, OutboxId, OutgoingEncryption};

use crate::actions::unix_now;
use crate::encrypted_mail::{CredentialLookup, EncryptionKind};
use crate::error::{CoreError, Result};
use crate::outgoing_signing::{SigningFailure, SMIME_MICALG};
use crate::recipient_keys::{pgp_time, RecipientKeyProblem};
use crate::Core;

/// The start of the error text of a message that was not sent because it
/// could not be encrypted; the reason follows after a space.
pub const COULD_NOT_ENCRYPT: &str = "Could not encrypt:";

/// Why a message could not be encrypted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EncryptionFailure {
    /// A person it goes to has no key that can be used.
    Recipient {
        /// The person's name as the message has it, or the address.
        name: String,
        /// What is wrong.
        problem: RecipientKeyProblem,
        /// The kind of key that was looked for.
        kind: EncryptionKind,
    },
    /// The sender's own key or certificate cannot be encrypted to.
    OwnKey {
        /// What is wrong.
        problem: RecipientKeyProblem,
        /// The kind of key.
        kind: EncryptionKind,
    },
    /// The sender's key did not sign the message.
    Signing(SigningFailure),
    /// Somebody is in Bcc. Whoever opens an encrypted message can see how
    /// many keys it is for and which, so nobody in it is hidden.
    HasBcc,
    /// The encryption itself failed.
    Failed,
}

impl EncryptionFailure {
    /// The reason in a few words, as the Outbox shows it.
    pub fn reason(&self) -> String {
        match self {
            EncryptionFailure::Recipient { name, problem, kind } => {
                let key = key_word(*kind);
                match problem {
                    RecipientKeyProblem::NoKey => format!("No {key} for {name}"),
                    RecipientKeyProblem::Expired => format!("{name}’s {key} has expired"),
                    RecipientKeyProblem::Unusable => format!("{name}’s {key} can’t be used"),
                    RecipientKeyProblem::NotTrusted => format!("{name}’s {key} is not trusted"),
                }
            }
            EncryptionFailure::OwnKey { problem, kind } => {
                let key = match kind {
                    EncryptionKind::Pgp => "PGP key",
                    EncryptionKind::Smime => "S/MIME certificate",
                };
                match problem {
                    RecipientKeyProblem::NoKey => format!("{key} missing"),
                    RecipientKeyProblem::Expired => format!("{key} expired"),
                    RecipientKeyProblem::Unusable => format!("{key} can’t encrypt"),
                    RecipientKeyProblem::NotTrusted => format!("{key} not trusted"),
                }
            }
            EncryptionFailure::Signing(failure) => failure.reason().to_string(),
            EncryptionFailure::HasBcc => "Encrypted mail can’t have Bcc".to_string(),
            EncryptionFailure::Failed => "Encryption failed".to_string(),
        }
    }

    /// Whether the message stops for good, until the user retries it.
    ///
    /// Returns false when the user's own keys or certificates were not
    /// read: nothing is known to be wrong with the message, so it stays
    /// queued for a later pass (see [`SigningFailure::is_final`]).
    pub fn is_final(&self) -> bool {
        match self {
            EncryptionFailure::Signing(failure) => failure.is_final(),
            EncryptionFailure::Recipient { .. }
            | EncryptionFailure::OwnKey { .. }
            | EncryptionFailure::HasBcc
            | EncryptionFailure::Failed => true,
        }
    }

    /// The error text an outbox entry gets: [`COULD_NOT_ENCRYPT`] and the
    /// reason.
    pub fn error_text(&self) -> String {
        format!("{COULD_NOT_ENCRYPT} {}", self.reason())
    }
}

/// What a person's key is called.
fn key_word(kind: EncryptionKind) -> &'static str {
    match kind {
        EncryptionKind::Pgp => "key",
        EncryptionKind::Smime => "certificate",
    }
}

/// What became of encrypting a message that is being sent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EncryptedForSending {
    /// The message was queued to go unencrypted.
    AsItIs,
    /// The message was encrypted.
    Encrypted {
        /// The bytes to send. The outbox still has the readable message.
        raw: Vec<u8>,
        /// The address and the key's fingerprint of each person an OpenPGP
        /// key was used for, for `Store::note_encrypted_to`.
        keys: Vec<(String, String)>,
    },
    /// The message could not be encrypted and must not be sent.
    Failed(EncryptionFailure),
}

/// A message encrypted, with the keys used as in
/// [`EncryptedForSending::Encrypted`], or why it was not.
type Encrypting = std::result::Result<(Vec<u8>, Vec<(String, String)>), EncryptionFailure>;

/// What a person is called in a message.
///
/// Inputs: the person's address and everybody the message names. Returns
/// the name beside the address, or the address.
fn name_in(address: &str, people: &[Address]) -> String {
    let mailbox = mailbox_key(address);
    people
        .iter()
        .filter(|person| person.email.as_deref().is_some_and(|email| mailbox_key(email) == mailbox))
        .find_map(|person| person.name.clone().filter(|name| !name.trim().is_empty()))
        .unwrap_or_else(|| address.to_string())
}

/// Encrypt a message with OpenPGP, signed.
///
/// Inputs: the raw message, the sender's key, the keys to encrypt to and
/// the current time, Unix seconds. Returns the message to send, or why not.
fn pgp_encrypted(
    raw: &[u8],
    signer: &PgpSecretKey,
    keys: &[PgpKey],
    now: i64,
) -> std::result::Result<Vec<u8>, EncryptionFailure> {
    match encrypt_pgp(signer, &protected_entity(raw), keys, pgp_time(now)) {
        Ok(armored) => Ok(encrypted_pgp_message(raw, &armored)),
        Err(PgpEncryptError::NoSigningKey) => Err(EncryptionFailure::Signing(SigningFailure::KeyCannotSign)),
        Err(PgpEncryptError::KeyNotUsable { .. } | PgpEncryptError::Failed) => Err(EncryptionFailure::Failed),
    }
}

/// Encrypt a MIME entity with S/MIME and put it under a message's header.
///
/// Inputs: the raw message, the entity and the certificates, DER. Returns
/// the message to send, or why not.
fn smime_encrypted(
    raw: &[u8],
    entity: &[u8],
    certificates: &[Vec<u8>],
) -> std::result::Result<Vec<u8>, EncryptionFailure> {
    match encrypt_smime(entity, certificates) {
        Ok(cms) => Ok(encrypted_smime_message(raw, &cms)),
        Err(SmimeEncryptError::CertificateNotUsable { .. } | SmimeEncryptError::NoCertificates) => {
            Err(EncryptionFailure::Failed)
        }
    }
}

impl Core {
    /// Decide how a message being queued is encrypted.
    ///
    /// Inputs: the account, the resolved sending address, everybody in To
    /// and Cc, whether somebody is in Bcc, whether the message was queued to
    /// be encrypted before (Undo of Cancel) and the current time, Unix
    /// seconds. Returns the kind, or [`CoreError::CannotEncrypt`] when it
    /// cannot go encrypted as things stand. One queued before is queued
    /// again whoever's key is missing by now, and stops in the Outbox with
    /// the reason.
    pub(crate) fn encryption_to_queue(
        &self,
        account: AccountId,
        sender: &str,
        people: &[Address],
        has_bcc: bool,
        queued_before: bool,
        now: i64,
    ) -> Result<OutgoingEncryption> {
        if has_bcc {
            return Err(CoreError::CannotEncrypt(EncryptionFailure::HasBcc));
        }
        let to: Vec<String> = people.iter().filter_map(|person| person.email.clone()).collect();
        let Some(check) = self.check_encryption_from(account, sender, &to, now)? else {
            // Neither kind has anything for the sender; the way back into
            // the queue is open while the keys were not read.
            let kind = EncryptionKind::Pgp;
            let failure = match (self.pgp_keys_lookup(), self.smime_identities_lookup()) {
                (CredentialLookup::Complete, CredentialLookup::Complete) => {
                    EncryptionFailure::OwnKey { problem: RecipientKeyProblem::NoKey, kind }
                }
                (CredentialLookup::Complete, CredentialLookup::NotDone | CredentialLookup::Failed) => {
                    EncryptionFailure::Signing(SigningFailure::CertificatesNotRead)
                }
                (CredentialLookup::NotDone | CredentialLookup::Failed, _) => {
                    EncryptionFailure::Signing(SigningFailure::KeysNotRead)
                }
            };
            return Err(CoreError::CannotEncrypt(failure));
        };
        let kind = check.kind;
        if !queued_before {
            if let Some(problem) = check.own_problem {
                return Err(CoreError::CannotEncrypt(EncryptionFailure::OwnKey { problem, kind }));
            }
            for person in &check.recipients {
                if let Err(problem) = person.key {
                    let name = name_in(&person.address, people);
                    return Err(CoreError::CannotEncrypt(EncryptionFailure::Recipient { name, problem, kind }));
                }
            }
        }
        Ok(match kind {
            EncryptionKind::Pgp => OutgoingEncryption::Pgp,
            EncryptionKind::Smime => OutgoingEncryption::Smime,
        })
    }

    /// Encrypt a claimed message for the moment it is handed to the server.
    ///
    /// Inputs: the outbox id, the message's bytes (dated already, see
    /// [`Core::date_for_sending`]), its envelope sender and the current
    /// time, Unix seconds. A message queued to be encrypted is signed and
    /// encrypted to the sender and to everybody in its envelope, each of
    /// whom its To or Cc must name, without what it says about its original.
    /// Nothing is stored: the outbox keeps the readable message until the
    /// server has accepted this one (`Store::mark_outgoing_sent_encrypted`),
    /// and a later attempt encrypts it anew. Returns what became of it; a
    /// store failure is an error, and the message must not be sent then either.
    pub fn encrypt_for_sending(
        &self,
        id: OutboxId,
        raw: &[u8],
        mail_from: &str,
        now: i64,
    ) -> Result<EncryptedForSending> {
        let Some(way) = self.store().outgoing_encryption(id)? else {
            return Ok(EncryptedForSending::AsItIs);
        };
        let Some(item) = self.store().outgoing(id)? else {
            return Ok(EncryptedForSending::Failed(EncryptionFailure::Failed));
        };
        let raw = without_draft_original(raw);
        let raw = raw.as_slice();
        let parsed = parse_message(raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let people: Vec<Address> = parsed.to.into_iter().chain(parsed.cc).collect();
        let named: Vec<String> = people.iter().filter_map(|p| p.email.as_deref()).map(mailbox_key).collect();
        if item.rcpt_to.iter().any(|recipient| !named.contains(&mailbox_key(recipient))) {
            return Ok(EncryptedForSending::Failed(EncryptionFailure::HasBcc));
        }
        let encrypted = match way {
            OutgoingEncryption::Pgp => {
                self.encrypt_with_pgp(item.account, raw, mail_from, &item.rcpt_to, &people, now)?
            }
            OutgoingEncryption::Smime => self.encrypt_with_smime(raw, mail_from, &item.rcpt_to, &people, now)?,
        };
        Ok(match encrypted {
            Ok((raw, keys)) => EncryptedForSending::Encrypted { raw, keys },
            Err(failure) => EncryptedForSending::Failed(failure),
        })
    }

    /// [`Core::encrypt_for_sending`] with OpenPGP.
    ///
    /// Inputs: the account, the message, its sender, its recipients, the
    /// people it names and the current time. Returns the message with the
    /// keys used, or why not; an error when the store cannot be read.
    fn encrypt_with_pgp(
        &self,
        account: AccountId,
        raw: &[u8],
        mail_from: &str,
        recipients: &[String],
        people: &[Address],
        now: i64,
    ) -> Result<Encrypting> {
        let kind = EncryptionKind::Pgp;
        let own = match self.own_pgp_key_for(Some(account), &mailbox_key(mail_from), now)? {
            Ok(own) => own,
            Err(RecipientKeyProblem::NoKey) if self.pgp_keys_lookup() != CredentialLookup::Complete => {
                return Ok(Err(EncryptionFailure::Signing(SigningFailure::KeysNotRead)));
            }
            Err(problem) => return Ok(Err(EncryptionFailure::OwnKey { problem, kind })),
        };
        let mut keys = vec![own.public];
        let mut used = Vec::with_capacity(recipients.len());
        for address in recipients {
            match self.pgp_key_for(address, now)? {
                Ok(chosen) => {
                    used.push((address.clone(), chosen.key.fingerprint()));
                    keys.push(chosen.key);
                }
                Err(problem) => {
                    let name = name_in(address, people);
                    return Ok(Err(EncryptionFailure::Recipient { name, problem, kind }));
                }
            }
        }
        Ok(pgp_encrypted(raw, &own.secret, &keys, now).map(|raw| (raw, used)))
    }

    /// [`Core::encrypt_for_sending`] with S/MIME: signed first, then
    /// encrypted with the signature inside.
    ///
    /// Inputs and result: as [`Core::encrypt_with_pgp`]. No OpenPGP key is
    /// used, so none is named.
    fn encrypt_with_smime(
        &self,
        raw: &[u8],
        mail_from: &str,
        recipients: &[String],
        people: &[Address],
        now: i64,
    ) -> Result<Encrypting> {
        let kind = EncryptionKind::Smime;
        let sender = mailbox_key(mail_from);
        let mut certificates = match self.own_certificate_for(&sender, now) {
            Ok(own) => vec![own],
            Err(RecipientKeyProblem::NoKey) if self.smime_identities_lookup() != CredentialLookup::Complete => {
                return Ok(Err(EncryptionFailure::Signing(SigningFailure::CertificatesNotRead)));
            }
            Err(problem) => return Ok(Err(EncryptionFailure::OwnKey { problem, kind })),
        };
        for address in recipients {
            match self.certificate_for(address, now)? {
                Ok(chosen) => certificates.push(chosen.certificate),
                Err(problem) => {
                    let name = name_in(address, people);
                    return Ok(Err(EncryptionFailure::Recipient { name, problem, kind }));
                }
            }
        }
        let entity = protected_entity(raw);
        let signature = match self.smime_signature(&sender, &entity, now) {
            Ok(signature) => signature,
            Err(failure) => return Ok(Err(EncryptionFailure::Signing(failure))),
        };
        let signed = signed_multipart(b"", &entity, SignatureKind::Smime, SMIME_MICALG, &signature);
        Ok(smime_encrypted(raw, &signed, &certificates).map(|raw| (raw, Vec::new())))
    }

    /// Encrypt a draft for the server's Drafts mailbox, to the user alone.
    ///
    /// Inputs: the account, the address the draft is from and the raw draft.
    /// The user's OpenPGP key is used, or else the S/MIME certificate; that
    /// one without a signature, since the Keychain may ask the user each
    /// time its key signs. Returns the message to upload, or `None` when
    /// neither can be used now: the draft must stay on this Mac then.
    pub(crate) fn encrypted_draft(&self, account: AccountId, from: &str, raw: &[u8]) -> Result<Option<Vec<u8>>> {
        let now = unix_now();
        let mailbox = mailbox_key(from);
        if let Ok(own) = self.own_pgp_key_for(Some(account), &mailbox, now)? {
            return Ok(pgp_encrypted(raw, &own.secret, &[own.public], now).ok());
        }
        Ok(match self.own_certificate_for(&mailbox, now) {
            Ok(certificate) => smime_encrypted(raw, &protected_entity(raw), &[certificate]).ok(),
            Err(_) => None,
        })
    }

    /// Put the sender's public key in a message's `Autocrypt` field, so that
    /// whoever gets it can write back encrypted.
    ///
    /// Inputs: the account, the sending address, the raw message and the
    /// current time, Unix seconds. Returns the message, unchanged when no
    /// OpenPGP key of the user's can be encrypted to for that address.
    pub(crate) fn with_own_key(&self, account: AccountId, sender: &str, raw: Vec<u8>, now: i64) -> Result<Vec<u8>> {
        let Ok(own) = self.own_pgp_key_for(Some(account), &mailbox_key(sender), now)? else { return Ok(raw) };
        Ok(match autocrypt_field(&own.public, sender, pgp_time(now)) {
            Some(field) => with_header_field(&raw, &field),
            None => raw,
        })
    }
}
