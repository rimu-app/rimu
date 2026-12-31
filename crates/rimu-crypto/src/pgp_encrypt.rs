//! Encrypting outgoing mail with OpenPGP: signed and encrypted in one go
//! (RFC 3156, section 6.2), as one ASCII-armored message.
//!
//! The format is the one every OpenPGP program reads: encrypted data with
//! a modification detection code (SEIPD version 1), not the newer
//! authenticated formats, which some recipients' programs cannot open and
//! whose keys do not always say so. The cipher is AES-256 when every
//! recipient's key lists it and AES-128 otherwise, which every program
//! that follows RFC 9580 must have.
//!
//! The text is not compressed. How far text shrinks says something about
//! it, and the pictures and documents mail carries are compressed already.
//!
//! The signature names the keys the message was meant for (RFC 9580,
//! section 5.2.3.36). Without that a recipient could encrypt the signed
//! text again to somebody else, who would take it as written to them.

use pgp::composed::{ArmorOptions, MessageBuilder, SubpacketConfig};
use pgp::crypto::sym::SymmetricKeyAlgorithm;
use pgp::packet::{Subpacket, SubpacketData};
use pgp::types::{KeyDetails, KeyVersion, Password, SigningKey, Timestamp};

use crate::pgp_key::{PgpKey, Signer};
use crate::pgp_secret::PgpSecretKey;
use crate::pgp_sign::{signing_keys_at, Digest};

/// Why a message could not be encrypted with OpenPGP.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PgpEncryptError {
    /// Mail cannot be encrypted to one of the keys at the moment: it is
    /// expired, revoked or not made for encrypting.
    KeyNotUsable {
        /// The key's fingerprint ([`PgpKey::fingerprint`]).
        fingerprint: String,
    },
    /// No key of the sender may sign at the moment: each is expired,
    /// revoked or limited to other uses.
    NoSigningKey,
    /// The message could not be made for another reason, such as a key
    /// with an algorithm that is not supported, or no keys to encrypt to.
    Failed,
}

/// Sign content with one of the user's own keys and encrypt it.
///
/// Inputs: the key that signs; the content (for PGP/MIME a MIME entity
/// with its own header, every line ending in CRLF); the keys to encrypt
/// to, which must include the sender's own if the sender is to read the
/// message later; and the current time in Unix seconds. Each key is used
/// through the part of it made for encrypting (see
/// [`PgpKey::can_encrypt_at`]); the signature is made as
/// [`crate::sign_pgp`] makes one. Every recipient can see the key ids of
/// all of them. Returns the encrypted message, ASCII-armored. On an error
/// nothing is handed out: a message is never encrypted to some of the
/// keys only, and never left unsigned.
pub fn encrypt_pgp(
    signer: &PgpSecretKey,
    content: &[u8],
    recipients: &[PgpKey],
    now: u32,
) -> Result<String, PgpEncryptError> {
    let at = Timestamp::from_secs(now);
    if recipients.is_empty() {
        return Err(PgpEncryptError::Failed);
    }
    let targets: Vec<(&PgpKey, Signer)> = recipients
        .iter()
        .map(|key| {
            let target = key.encryption_key_at(at);
            target
                .map(|target| (key, target))
                .ok_or_else(|| PgpEncryptError::KeyNotUsable { fingerprint: key.fingerprint() })
        })
        .collect::<Result<_, _>>()?;
    let signing_keys = signing_keys_at(signer, at);
    if signing_keys.is_empty() {
        return Err(PgpEncryptError::NoSigningKey);
    }
    let armored = signing_keys.into_iter().find_map(|signing_key| encrypt_with(signing_key, content, &targets, at));
    armored.ok_or(PgpEncryptError::Failed)
}

/// Make the message with one signing key.
///
/// Inputs: the key that signs (unlocked), the content, the keys to encrypt
/// to with the part of each to use, and the time the signature states.
/// Returns the armored message, or `None` when this key cannot sign or one
/// of the others cannot be encrypted to.
fn encrypt_with(
    signing_key: &dyn SigningKey,
    content: &[u8],
    targets: &[(&PgpKey, Signer)],
    at: Timestamp,
) -> Option<String> {
    let digest = Digest::for_key(signing_key.public_params())?;
    let cipher = if targets.iter().all(|(key, _)| key.prefers_aes256_at(at)) {
        SymmetricKeyAlgorithm::AES256
    } else {
        SymmetricKeyAlgorithm::AES128
    };
    let mut rng = rand::rng();
    let mut builder = MessageBuilder::from_bytes("", content.to_vec()).seipd_v1(&mut rng, cipher);
    builder.sign_with_subpackets(
        signing_key,
        Password::empty(),
        digest.hash(),
        signature_subpackets(signing_key, targets, at)?,
    );
    for (key, target) in targets {
        let certificate = key.certificate();
        match target {
            Signer::Primary => builder.encrypt_to_key(&mut rng, &certificate.primary_key).ok()?,
            Signer::Subkey(index) => {
                builder.encrypt_to_key(&mut rng, &certificate.public_subkeys.get(*index)?.key).ok()?
            }
        };
    }
    builder.to_armored_string(&mut rng, ArmorOptions::default()).ok()
}

/// What the signature inside says about itself.
///
/// Inputs: the key that signs, the keys the message is encrypted to and
/// the signature's creation time. The signature names its maker as
/// [`crate::sign_pgp`]'s does, and each key it is meant for by the primary
/// key's fingerprint, where that key has the signature's own version (the
/// two cannot be mixed). Returns the subpackets, or `None` for a signing
/// key of a version that makes no signatures here.
fn signature_subpackets(
    signing_key: &dyn SigningKey,
    targets: &[(&PgpKey, Signer)],
    at: Timestamp,
) -> Option<SubpacketConfig> {
    let version = signing_key.version();
    let mut hashed = vec![
        Subpacket::regular(SubpacketData::SignatureCreationTime(at)).ok()?,
        Subpacket::regular(SubpacketData::IssuerFingerprint(signing_key.fingerprint())).ok()?,
    ];
    for (key, _) in targets {
        let primary = &key.certificate().primary_key;
        if primary.version() == version {
            let recipient = SubpacketData::IntendedRecipientFingerprint(primary.fingerprint());
            hashed.push(Subpacket::regular(recipient).ok()?);
        }
    }
    let unhashed = match version {
        KeyVersion::V4 => vec![Subpacket::regular(SubpacketData::IssuerKeyId(signing_key.legacy_key_id())).ok()?],
        KeyVersion::V6 => Vec::new(),
        KeyVersion::V2 | KeyVersion::V3 | KeyVersion::V5 | KeyVersion::Other(_) => return None,
    };
    Some(SubpacketConfig::UserDefined { hashed, unhashed })
}
