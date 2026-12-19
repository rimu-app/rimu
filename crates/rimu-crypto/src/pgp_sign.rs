//! Signing outgoing mail with one of the user's own OpenPGP keys.
//!
//! The signature is a detached one over the bytes given (RFC 3156: the
//! MIME entity that becomes the first part of a `multipart/signed`
//! message, with CRLF line ends), made with SHA-256.

use pgp::composed::{ArmorOptions, DetachedSignature};
use pgp::crypto::hash::HashAlgorithm;
use pgp::packet::{SignatureConfig, SignatureType, Subpacket, SubpacketData};
use pgp::types::{KeyDetails, Password, SigningKey, Timestamp};

use crate::pgp_key::{Signer, Standing};
use crate::pgp_secret::PgpSecretKey;

/// The `micalg` parameter of a `multipart/signed` message that carries a
/// signature made by [`sign_pgp`].
pub const PGP_MICALG: &str = "pgp-sha256";

/// Why a message could not be signed with an OpenPGP key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PgpSignError {
    /// No key of the certificate may sign at the moment: each is expired,
    /// revoked or limited to other uses.
    NoSigningKey,
    /// The key that may sign could not make the signature.
    Failed,
}

/// Sign content with one of the user's own keys.
///
/// Inputs: the key, the bytes to sign and the current time in Unix
/// seconds (the signature's creation time). The signature is made by the
/// first subkey that may sign data at that time, or else by the primary
/// key if it may (the rules are the ones a signature on incoming mail is
/// judged by, so what is made here is what a reader will accept). Returns
/// the detached signature, ASCII-armored, or why there is none.
pub fn sign_pgp(key: &PgpSecretKey, content: &[u8], now: u32) -> Result<String, PgpSignError> {
    let at = Timestamp::from_secs(now);
    let public = key.public_key();
    let subkey = (0..key.key.secret_subkeys.len())
        .find(|index| public.standing_at(Signer::Subkey(*index), at) == Standing::Good);
    let signature = match subkey {
        Some(index) => sign_with(&key.key.secret_subkeys[index].key, content, at),
        None if public.standing_at(Signer::Primary, at) == Standing::Good => {
            sign_with(&key.key.primary_key, content, at)
        }
        None => return Err(PgpSignError::NoSigningKey),
    }?;
    DetachedSignature::new(signature).to_armored_string(ArmorOptions::default()).map_err(|_| PgpSignError::Failed)
}

/// Make one binary signature.
///
/// Inputs: the key that signs (unlocked), the bytes and the creation
/// time. The signature names its maker by fingerprint and by key id.
/// Returns the signature packet, or [`PgpSignError::Failed`].
fn sign_with<K>(signer: &K, content: &[u8], at: Timestamp) -> Result<pgp::packet::Signature, PgpSignError>
where
    K: SigningKey + KeyDetails,
{
    let mut config = SignatureConfig::v4(SignatureType::Binary, signer.algorithm(), HashAlgorithm::Sha256);
    config.hashed_subpackets = vec![
        Subpacket::regular(SubpacketData::SignatureCreationTime(at)).map_err(|_| PgpSignError::Failed)?,
        Subpacket::regular(SubpacketData::IssuerFingerprint(signer.fingerprint())).map_err(|_| PgpSignError::Failed)?,
    ];
    config.unhashed_subpackets =
        vec![Subpacket::regular(SubpacketData::IssuerKeyId(signer.legacy_key_id())).map_err(|_| PgpSignError::Failed)?];
    config.sign(signer, &Password::empty(), content).map_err(|_| PgpSignError::Failed)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::pgp_verify::{verify_pgp_at, PgpOutcome};

    const CONTENT: &[u8] = b"Content-Type: text/plain\r\n\r\nThe contract is ready to sign.\r\n";

    #[test]
    fn a_signature_made_here_is_accepted_by_the_check_for_incoming_mail() {
        let key = PgpSecretKey::generate("Gleb V.", "gleb@work.example").unwrap();
        let now = 1_800_000_000;
        let armored = sign_pgp(&key, CONTENT, now).unwrap();
        assert!(armored.starts_with("-----BEGIN PGP SIGNATURE-----"), "{armored}");
        let keys = [key.public_key().clone()];
        match verify_pgp_at(CONTENT, armored.as_bytes(), &keys, u64::from(now) + 60) {
            PgpOutcome::Valid(signer) => assert_eq!(signer.emails, ["gleb@work.example".to_string()]),
            other => panic!("not valid: {other:?}"),
        }
        let changed = b"Content-Type: text/plain\r\n\r\nThe contract is ready to burn.\r\n";
        assert!(matches!(
            verify_pgp_at(changed, armored.as_bytes(), &keys, u64::from(now) + 60),
            PgpOutcome::Invalid
        ));
    }

    #[test]
    fn a_key_made_after_the_signing_time_signs_nothing() {
        let key = PgpSecretKey::generate("", "gleb@work.example").unwrap();
        // The key was made now; a clock set to 2001 is before it existed.
        assert_eq!(sign_pgp(&key, CONTENT, 1_000_000_000).unwrap_err(), PgpSignError::NoSigningKey);
    }
}
