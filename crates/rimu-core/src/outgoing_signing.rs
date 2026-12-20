//! Signing outgoing mail with the sender's S/MIME certificate or OpenPGP
//! key.
//!
//! Each account chooses once ("Sign outgoing mail": off, S/MIME or PGP).
//! A message is signed when its account says so and the address it is
//! sent from has a certificate or key of that kind; mail from an address
//! without one goes unsigned, as before, but only when the certificates
//! or keys were really read: after a lookup that failed or never ran,
//! "none found" proves nothing, and the message is not queued (or, if it
//! is queued already, waits). The way is fixed when the
//! message is queued and the signature is made when the message is handed
//! to the server ([`Core::sign_for_sending`]), so the private key is used
//! once, for mail that really goes, and a queued message can still be
//! edited. A message that cannot be signed then is not sent.

use rimu_crypto::{certificate_info, sign_pgp, PgpSignature};
use rimu_mime::{signable_entity, signed_multipart, SignatureKind};
use rimu_store::{AccountId, OutboxId, OutgoingSigning};

use crate::encrypted_mail::CredentialLookup;
use crate::error::{CoreError, Result};
use crate::Core;

/// The start of the error text of a message that was not sent because it
/// could not be signed; the reason follows after a space.
pub const COULD_NOT_SIGN: &str = "Could not sign:";

/// The `micalg` parameter of mail signed with S/MIME here (SHA-256).
const SMIME_MICALG: &str = "sha-256";

/// Why a message could not be signed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SigningFailure {
    /// No S/MIME certificate with its private key names the sending
    /// address any more.
    NoCertificate,
    /// The sending address's S/MIME certificates have all expired.
    CertificateExpired,
    /// The sending address has S/MIME certificates that have not
    /// expired, but none may sign mail now: not valid yet, or made for
    /// something else (encrypting only, a web server).
    CertificateCannotSign,
    /// The private key did not sign: it is gone from the Keychain, or
    /// the user did not let Rimu use it.
    KeychainRefused,
    /// The S/MIME certificates were not read in this run, or reading them
    /// failed, and none the core holds names the sending address: there
    /// may be one. The message waits.
    CertificatesNotRead,
    /// No OpenPGP key of the user's names the sending address any more.
    NoKey,
    /// The OpenPGP key may not sign now (expired, revoked or limited to
    /// other uses), it no longer names the sending address, or signing
    /// with it failed.
    KeyCannotSign,
    /// The OpenPGP keys were not read in this run, or reading them
    /// failed, and none the core holds names the sending address: there
    /// may be one. The message waits.
    KeysNotRead,
}

impl SigningFailure {
    /// Every reason, for iteration in tests.
    pub const ALL: [SigningFailure; 8] = [
        SigningFailure::NoCertificate,
        SigningFailure::CertificateExpired,
        SigningFailure::CertificateCannotSign,
        SigningFailure::KeychainRefused,
        SigningFailure::CertificatesNotRead,
        SigningFailure::NoKey,
        SigningFailure::KeyCannotSign,
        SigningFailure::KeysNotRead,
    ];

    /// The reason in a few words, as the Outbox shows it.
    pub fn reason(self) -> &'static str {
        match self {
            SigningFailure::NoCertificate => "S/MIME certificate missing",
            SigningFailure::CertificateExpired => "S/MIME certificate expired",
            SigningFailure::CertificateCannotSign => "S/MIME certificate cannot sign",
            SigningFailure::KeychainRefused => "Keychain did not sign",
            SigningFailure::CertificatesNotRead => "S/MIME certificates not read",
            SigningFailure::NoKey => "PGP key missing",
            SigningFailure::KeyCannotSign => "PGP key cannot sign",
            SigningFailure::KeysNotRead => "PGP keys not read",
        }
    }

    /// Whether the message stops for good, until the user retries it.
    ///
    /// Returns false for the two reasons that say the keys or
    /// certificates were not read: nothing is known to be wrong with the
    /// message, so it stays queued and is tried again by a later pass
    /// (of the app, when a command-line run met it).
    pub fn is_final(self) -> bool {
        match self {
            SigningFailure::NoCertificate
            | SigningFailure::CertificateExpired
            | SigningFailure::CertificateCannotSign
            | SigningFailure::KeychainRefused
            | SigningFailure::NoKey
            | SigningFailure::KeyCannotSign => true,
            SigningFailure::CertificatesNotRead | SigningFailure::KeysNotRead => false,
        }
    }

    /// The error text an outbox entry gets: [`COULD_NOT_SIGN`] and the
    /// reason.
    pub fn error_text(self) -> String {
        format!("{COULD_NOT_SIGN} {}", self.reason())
    }
}

/// What became of signing a message that is being sent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SignedForSending {
    /// The message goes as it is: it was queued unsigned, or it is signed
    /// already (an earlier attempt to send it got that far).
    AsItIs,
    /// The message was signed; these are the bytes to send, stored in the
    /// outbox in place of the unsigned ones.
    Signed(Vec<u8>),
    /// The message could not be signed and must not be sent.
    Failed(SigningFailure),
}

impl Core {
    /// How an account signs the mail it sends.
    ///
    /// Input: the account. Returns its choice; `None` for off.
    pub fn sign_outgoing(&self, account: AccountId) -> Result<Option<OutgoingSigning>> {
        Ok(self.store().sign_outgoing(account)?)
    }

    /// Choose how an account signs the mail it sends.
    ///
    /// Inputs: the account and the way, `None` for off. Mail already
    /// queued keeps what it was queued with.
    pub fn set_sign_outgoing(&self, account: AccountId, signing: Option<OutgoingSigning>) -> Result<()> {
        Ok(self.store().set_sign_outgoing(account, signing)?)
    }

    /// How a message from an address of an account will be signed: what
    /// the mark next to `From` shows, and what a message is queued with.
    ///
    /// Inputs: the account and the chosen sending address (`None` for the
    /// account's default). Returns the account's way when the address has
    /// a certificate or key of that kind, even one that cannot sign now
    /// (expired, not valid yet): such a message stops when it is sent
    /// rather than going unsigned unnoticed. Returns `None` when the
    /// account signs nothing, or when the user's certificates or keys
    /// were read and none names the address: that mail goes unsigned.
    /// When none names the address and they were not read, or reading
    /// them failed, there may be one, so the answer is
    /// [`CoreError::SigningUnavailable`] and nothing is queued.
    pub fn signs_from(&self, account: AccountId, from: Option<&str>) -> Result<Option<OutgoingSigning>> {
        let sender = self.store().sender_for(account, from)?.email;
        self.signs_address(account, &sender)
    }

    /// As [`Core::signs_from`], for a sending address that is resolved
    /// already.
    ///
    /// Inputs: the account and the address mail goes out from (what
    /// `Store::sender_for` gave). Queueing resolves the sender once and
    /// asks with it, so the `From` field, the envelope sender and this
    /// decision are about the same address.
    pub(crate) fn signs_address(&self, account: AccountId, sender: &str) -> Result<Option<OutgoingSigning>> {
        let Some(way) = self.store().sign_outgoing(account)? else {
            return Ok(None);
        };
        // An S/MIME certificate's mailbox is compared as RFC 9598 has it
        // (exact local part outside ASCII, domain as A-labels); a PGP
        // user id by its lower-cased address, as incoming mail is.
        let mailbox = rimu_model::mailbox_key(sender);
        let sender = sender.trim().to_lowercase();
        // The list and the outcome of its lookup are read together: a
        // list emptied by a refresh that failed is never judged by the
        // "complete" of the lookup before it.
        let (has, lookup) = match way {
            OutgoingSigning::Smime => {
                let held = self.smime_credentials();
                // The identity says whom it is for: its list can hold an
                // address only the system could read from the certificate.
                let has = held.items.iter().any(|identity| identity.mail_addresses().contains(&mailbox));
                (has, held.lookup)
            }
            OutgoingSigning::Pgp => {
                let held = self.pgp_credentials();
                let has = held.items.iter().any(|(_, key)| key.public_key().emails().contains(&sender));
                (has, held.lookup)
            }
        };
        if has {
            return Ok(Some(way));
        }
        match lookup {
            CredentialLookup::Complete => Ok(None),
            CredentialLookup::NotDone | CredentialLookup::Failed => Err(CoreError::SigningUnavailable(way)),
        }
    }

    /// Sign a claimed message for the moment it is handed to the server.
    ///
    /// Inputs: the outbox id, the message's bytes (dated already, see
    /// [`Core::date_for_sending`]), its envelope sender and the current
    /// time, Unix seconds. A message queued to be signed gets its body
    /// wrapped in `multipart/signed` with a signature by the sender's
    /// certificate or key (chosen by [`Core::smime_signature`] and
    /// [`Core::pgp_signature`]); the signed bytes replace the stored
    /// ones, so the copy in Sent is the message that went out, and the
    /// entry waits for no signature after that. Returns what became of
    /// it; a store failure is an error and leaves the message unsigned
    /// and still waiting.
    pub fn sign_for_sending(&self, id: OutboxId, raw: &[u8], mail_from: &str, now: i64) -> Result<SignedForSending> {
        let Some(way) = self.store().outgoing_signing(id)? else {
            return Ok(SignedForSending::AsItIs);
        };
        let sender = mail_from.trim().to_lowercase();
        let entity = signable_entity(raw);
        let signed = match way {
            OutgoingSigning::Smime => self
                .smime_signature(&rimu_model::mailbox_key(mail_from), &entity, now)
                .map(|cms| signed_multipart(raw, &entity, SignatureKind::Smime, SMIME_MICALG, &cms)),
            OutgoingSigning::Pgp => {
                let owner = match self.store().outgoing(id)? {
                    Some(item) => self.store().account(item.account)?.email.trim().to_lowercase(),
                    None => String::new(),
                };
                self.pgp_signature(&owner, &sender, &entity, now)
                    .map(|signature| {
                        let armored = signature.armored.as_bytes();
                        signed_multipart(raw, &entity, SignatureKind::Pgp, signature.micalg, armored)
                    })
            }
        };
        match signed {
            Ok(signed) => {
                self.store().replace_outgoing_signed(id, &signed)?;
                Ok(SignedForSending::Signed(signed))
            }
            Err(failure) => Ok(SignedForSending::Failed(failure)),
        }
    }

    /// Make the S/MIME signature of an entity.
    ///
    /// Inputs: the sending address in the form mailboxes are compared by
    /// ([`rimu_model::mailbox_key`]), the entity and the
    /// current time, Unix seconds. Whether an identity is for the sender
    /// is what the identity says ([`rimu_crypto::SmimeIdentity::mail_addresses`]);
    /// its validity and usages are read from its certificate. Only a
    /// certificate that names the
    /// sender, is inside its validity now and may sign mail by the rule
    /// incoming signatures are judged by
    /// ([`rimu_crypto::CertificateInfo::can_sign_mail_at`]) is used; of
    /// several, the one valid longest. A certificate that lasts longer
    /// but is not valid yet, or is for encrypting or for a web server,
    /// never displaces one that can sign. Returns the CMS object, or why
    /// not.
    fn smime_signature(&self, sender: &str, entity: &[u8], now: i64) -> std::result::Result<Vec<u8>, SigningFailure> {
        let held = self.smime_credentials();
        let named: Vec<_> = held
            .items
            .iter()
            .filter(|identity| identity.mail_addresses().iter().any(|email| email == sender))
            .filter_map(|identity| certificate_info(identity.certificate()).map(|info| (identity, info)))
            .collect();
        if named.is_empty() {
            return Err(match held.lookup {
                CredentialLookup::Complete => SigningFailure::NoCertificate,
                CredentialLookup::NotDone | CredentialLookup::Failed => SigningFailure::CertificatesNotRead,
            });
        }
        let Some((identity, _)) =
            named.iter().filter(|(_, info)| info.can_sign_mail_at(now)).max_by_key(|(_, info)| info.not_after)
        else {
            let all_expired = named.iter().all(|(_, info)| info.not_after <= now);
            return Err(if all_expired {
                SigningFailure::CertificateExpired
            } else {
                SigningFailure::CertificateCannotSign
            });
        };
        identity.sign_detached(entity).ok_or(SigningFailure::KeychainRefused)
    }

    /// Make the OpenPGP signature of an entity.
    ///
    /// Inputs: the lower-cased address of the sending account (empty when
    /// unknown), the sending address, lower-cased, the entity and the
    /// current time, Unix seconds. A key is a candidate when it names the
    /// sending address at that time (a user id that ran out or was
    /// revoked does not count, as it would not for a reader). The sending
    /// account's own key is tried first; the keys of the user's other
    /// accounts follow in the order they were handed over, so an alias
    /// that only another account's key names is still signed, by that
    /// key. The first candidate that can sign now signs. Returns the
    /// armored signature with the `micalg` of the digest it was made with
    /// (the key decides it: SHA-384 or SHA-512 for keys that require a
    /// longer digest, SHA-256 otherwise), or why not.
    fn pgp_signature(
        &self,
        owner: &str,
        sender: &str,
        entity: &[u8],
        now: i64,
    ) -> std::result::Result<PgpSignature, SigningFailure> {
        let held = self.pgp_credentials();
        let keys = &held.items;
        let ever_named = keys.iter().any(|(_, key)| key.public_key().emails().iter().any(|named| named == sender));
        if !ever_named {
            return Err(match held.lookup {
                CredentialLookup::Complete => SigningFailure::NoKey,
                CredentialLookup::NotDone | CredentialLookup::Failed => SigningFailure::KeysNotRead,
            });
        }
        let now = u32::try_from(now).map_err(|_| SigningFailure::KeyCannotSign)?;
        let own = keys.iter().filter(|(account, _)| account == owner);
        let others = keys.iter().filter(|(account, _)| account != owner);
        own.chain(others)
            .filter(|(_, key)| key.public_key().names_at(sender, now))
            .find_map(|(_, key)| sign_pgp(key, entity, now).ok())
            .ok_or(SigningFailure::KeyCannotSign)
    }
}
