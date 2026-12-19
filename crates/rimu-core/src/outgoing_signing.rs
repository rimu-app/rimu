//! Signing outgoing mail with the sender's S/MIME certificate or OpenPGP
//! key.
//!
//! Each account chooses once ("Sign outgoing mail": off, S/MIME or PGP).
//! A message is signed when its account says so and the address it is
//! sent from has a certificate or key of that kind; mail from an address
//! without one goes unsigned, as before. The way is fixed when the
//! message is queued and the signature is made when the message is handed
//! to the server ([`Core::sign_for_sending`]), so the private key is used
//! once, for mail that really goes, and a queued message can still be
//! edited. A message that cannot be signed then is not sent.

use rimu_crypto::{certificate_info, sign_pgp, PgpSignError, PGP_MICALG};
use rimu_mime::{signable_entity, signed_multipart, SignatureKind};
use rimu_store::{AccountId, OutboxId, OutgoingSigning};

use crate::error::Result;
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
    /// The private key did not sign: it is gone from the Keychain, or
    /// the user did not let Rimu use it.
    KeychainRefused,
    /// No OpenPGP key of the user's names the sending address any more.
    NoKey,
    /// The OpenPGP key may not sign now (expired, revoked or limited to
    /// other uses), or signing with it failed.
    KeyCannotSign,
}

impl SigningFailure {
    /// Every reason, for iteration in tests.
    pub const ALL: [SigningFailure; 5] = [
        SigningFailure::NoCertificate,
        SigningFailure::CertificateExpired,
        SigningFailure::KeychainRefused,
        SigningFailure::NoKey,
        SigningFailure::KeyCannotSign,
    ];

    /// The reason in a few words, as the Outbox shows it.
    pub fn reason(self) -> &'static str {
        match self {
            SigningFailure::NoCertificate => "S/MIME certificate missing",
            SigningFailure::CertificateExpired => "S/MIME certificate expired",
            SigningFailure::KeychainRefused => "Keychain did not sign",
            SigningFailure::NoKey => "PGP key missing",
            SigningFailure::KeyCannotSign => "PGP key cannot sign",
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
    /// the mark next to `From` shows.
    ///
    /// Inputs: the account and the chosen sending address (`None` for the
    /// account's default). Returns the account's way when the address has
    /// a certificate (even an expired one, which stops the message when it
    /// is sent rather than letting it go unsigned unnoticed) or key of
    /// that kind; `None` when the account signs nothing or the address
    /// has none.
    pub fn signs_from(&self, account: AccountId, from: Option<&str>) -> Result<Option<OutgoingSigning>> {
        let Some(way) = self.store().sign_outgoing(account)? else {
            return Ok(None);
        };
        let sender = self.store().sender_for(account, from)?.email.trim().to_lowercase();
        let has = match way {
            OutgoingSigning::Smime => self
                .smime_identities()
                .iter()
                .filter_map(|identity| certificate_info(identity.certificate()))
                .any(|info| info.emails.contains(&sender)),
            OutgoingSigning::Pgp => self.pgp_key_naming(&sender).is_some(),
        };
        Ok(has.then_some(way))
    }

    /// Sign a claimed message for the moment it is handed to the server.
    ///
    /// Inputs: the outbox id, the message's bytes (dated already, see
    /// [`Core::date_for_sending`]), its envelope sender and the current
    /// time, Unix seconds. A message queued to be signed gets its body
    /// wrapped in `multipart/signed` with a signature by the sender's
    /// certificate (the one valid longest among those not expired) or
    /// key; the signed bytes replace the stored ones, so the copy in Sent
    /// is the message that went out, and the entry waits for no signature
    /// after that. Returns what became of it; a store failure is an error
    /// and leaves the message unsigned and still waiting.
    pub fn sign_for_sending(&self, id: OutboxId, raw: &[u8], mail_from: &str, now: i64) -> Result<SignedForSending> {
        let Some(way) = self.store().outgoing_signing(id)? else {
            return Ok(SignedForSending::AsItIs);
        };
        let sender = mail_from.trim().to_lowercase();
        let entity = signable_entity(raw);
        let signed = match way {
            OutgoingSigning::Smime => self
                .smime_signature(&sender, &entity, now)
                .map(|cms| signed_multipart(raw, &entity, SignatureKind::Smime, SMIME_MICALG, &cms)),
            OutgoingSigning::Pgp => self
                .pgp_signature(&sender, &entity, now)
                .map(|armored| signed_multipart(raw, &entity, SignatureKind::Pgp, PGP_MICALG, armored.as_bytes())),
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
    /// Inputs: the sending address, lower-cased, the entity and the
    /// current time, Unix seconds. Returns the CMS object, or why not.
    fn smime_signature(&self, sender: &str, entity: &[u8], now: i64) -> std::result::Result<Vec<u8>, SigningFailure> {
        let identities = self.smime_identities();
        let named: Vec<_> = identities
            .iter()
            .filter_map(|identity| certificate_info(identity.certificate()).map(|info| (identity, info)))
            .filter(|(_, info)| info.emails.iter().any(|email| email == sender))
            .collect();
        if named.is_empty() {
            return Err(SigningFailure::NoCertificate);
        }
        let (identity, _) = named
            .iter()
            .filter(|(_, info)| info.not_after > now)
            .max_by_key(|(_, info)| info.not_after)
            .ok_or(SigningFailure::CertificateExpired)?;
        identity.sign_detached(entity).ok_or(SigningFailure::KeychainRefused)
    }

    /// Make the OpenPGP signature of an entity.
    ///
    /// Inputs: the sending address, lower-cased, the entity and the
    /// current time, Unix seconds. Returns the armored signature, or why
    /// not.
    fn pgp_signature(&self, sender: &str, entity: &[u8], now: i64) -> std::result::Result<String, SigningFailure> {
        let key = self.pgp_key_naming(sender).ok_or(SigningFailure::NoKey)?;
        let now = u32::try_from(now).map_err(|_| SigningFailure::KeyCannotSign)?;
        sign_pgp(&key, entity, now).map_err(|error| match error {
            PgpSignError::NoSigningKey | PgpSignError::Failed => SigningFailure::KeyCannotSign,
        })
    }
}
