//! Signing outgoing mail with one of the user's own OpenPGP keys.
//!
//! The signature is a detached one over the bytes given (RFC 3156: the
//! MIME entity that becomes the first part of a `multipart/signed`
//! message, with CRLF line ends), made with SHA-256.

use pgp::composed::{ArmorOptions, DetachedSignature};
use pgp::crypto::hash::HashAlgorithm;
use pgp::packet::{SignatureConfig, SignatureType, Subpacket, SubpacketData};
use pgp::types::{KeyDetails, KeyVersion, Password, SigningKey, Timestamp};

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
/// judged by, so what is made here is what a reader will accept). Only
/// subkeys whose secret half is at hand are tried, each judged as the
/// subkey of the certificate with the same fingerprint: a key file may
/// hold some subkeys as public halves only, so positions in the two lists
/// differ. Returns the detached signature, ASCII-armored, or why there is
/// none.
pub fn sign_pgp(key: &PgpSecretKey, content: &[u8], now: u32) -> Result<String, PgpSignError> {
    let at = Timestamp::from_secs(now);
    let public = key.public_key();
    let subkey = key.key.secret_subkeys.iter().find(|sub| {
        public
            .subkey_with(&sub.key.fingerprint())
            .is_some_and(|signer| public.standing_at(signer, at) == Standing::Good)
    });
    let signature = match subkey {
        Some(sub) => sign_with(&sub.key, content, at),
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
/// time. The signature's version follows the key's (RFC 9580 §5.2.3): a
/// version 4 key makes a version 4 signature that names its maker by
/// fingerprint (hashed) and by key id (unhashed); a version 6 key makes a
/// salted version 6 signature that names its maker by fingerprint alone,
/// as that version requires. Returns the signature packet, or
/// [`PgpSignError::Failed`] (also for a key of a version that cannot
/// make data signatures here: 2, 3, 5 or unknown).
fn sign_with<K>(signer: &K, content: &[u8], at: Timestamp) -> Result<pgp::packet::Signature, PgpSignError>
where
    K: SigningKey + KeyDetails,
{
    let failed = |_| PgpSignError::Failed;
    let (typ, algorithm, hash) = (SignatureType::Binary, signer.algorithm(), HashAlgorithm::Sha256);
    let created = Subpacket::regular(SubpacketData::SignatureCreationTime(at)).map_err(failed)?;
    let fingerprint = Subpacket::regular(SubpacketData::IssuerFingerprint(signer.fingerprint())).map_err(failed)?;
    let config = match signer.version() {
        KeyVersion::V4 => {
            let mut config = SignatureConfig::v4(typ, algorithm, hash);
            config.hashed_subpackets = vec![created, fingerprint];
            config.unhashed_subpackets =
                vec![Subpacket::regular(SubpacketData::IssuerKeyId(signer.legacy_key_id())).map_err(failed)?];
            config
        }
        KeyVersion::V6 => {
            let mut config = SignatureConfig::v6(rand::thread_rng(), typ, algorithm, hash).map_err(failed)?;
            config.hashed_subpackets = vec![created, fingerprint];
            config
        }
        KeyVersion::V2 | KeyVersion::V3 | KeyVersion::V5 | KeyVersion::Other(_) => return Err(PgpSignError::Failed),
    };
    config.sign(signer, &Password::empty(), content).map_err(failed)
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;
    use std::time::{SystemTime, UNIX_EPOCH};

    use pgp::composed::{
        Deserializable, EncryptionCaps, KeyType, SecretKeyParamsBuilder, SignedSecretKey, SubkeyParams,
        SubkeyParamsBuilder,
    };
    use pgp::crypto::ecc_curve::ECCCurve;
    use pgp::ser::Serialize;

    use super::*;
    use crate::pgp_verify::{verify_pgp_at, PgpOutcome};

    const CONTENT: &[u8] = b"Content-Type: text/plain\r\n\r\nThe contract is ready to sign.\r\n";

    /// The address every test key names.
    const ADDRESS: &str = "gleb@work.example";

    /// The current time in Unix seconds, read from the system clock.
    ///
    /// Returns it as the signing functions take it. Read after a key is
    /// made, it is never before the key's creation time.
    fn now() -> u32 {
        let seconds = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs();
        u32::try_from(seconds).unwrap()
    }

    /// Parameters for one subkey of a test key.
    ///
    /// Inputs: the key's version, its algorithm, whether its binding
    /// allows signing, whether it allows encryption, and whether it allows
    /// authentication. Returns the parameters.
    fn subkey(version: KeyVersion, key_type: KeyType, sign: bool, encrypt: bool, authenticate: bool) -> SubkeyParams {
        SubkeyParamsBuilder::default()
            .version(version)
            .key_type(key_type)
            .can_sign(sign)
            .can_encrypt(if encrypt { EncryptionCaps::All } else { EncryptionCaps::None })
            .can_authenticate(authenticate)
            .build()
            .unwrap()
    }

    /// Make a test key that names [`ADDRESS`].
    ///
    /// Inputs: the key's version, the primary key's algorithm, whether the
    /// primary key may sign (it always certifies) and the subkeys. Returns
    /// the generated key with every secret half.
    fn make_key(version: KeyVersion, key_type: KeyType, sign: bool, subkeys: Vec<SubkeyParams>) -> SignedSecretKey {
        let mut builder = SecretKeyParamsBuilder::default();
        builder
            .version(version)
            .key_type(key_type)
            .can_certify(true)
            .can_sign(sign)
            .primary_user_id(format!("<{ADDRESS}>"));
        for params in subkeys {
            builder.subkey(params);
        }
        builder.build().unwrap().generate(rand::thread_rng()).unwrap()
    }

    /// Keep only the public half of one secret subkey, as a key file does
    /// when a subkey's secret lives elsewhere (a smartcard, another
    /// machine).
    ///
    /// Inputs: the key and the position of the subkey among its secret
    /// subkeys. Returns the key with that subkey moved to the public-only
    /// subkeys.
    fn keep_public_half(mut key: SignedSecretKey, index: usize) -> SignedSecretKey {
        let subkey = key.secret_subkeys.remove(index);
        key.public_subkeys.push(subkey.signed_public_key());
        key
    }

    /// Take a key in as the user would: import its file, store it and read
    /// it back.
    ///
    /// Input: the key. Returns the key as read back from storage.
    fn import_and_reload(key: &SignedSecretKey) -> PgpSecretKey {
        let imported = PgpSecretKey::import(&key.to_bytes().unwrap(), None).unwrap();
        PgpSecretKey::from_bytes(&imported.to_bytes()).unwrap()
    }

    /// The fingerprints a signature names its maker by.
    ///
    /// Input: an armored detached signature. Returns the fingerprints.
    fn issuer_fingerprints(armored: &str) -> Vec<pgp::types::Fingerprint> {
        let (parsed, _) = DetachedSignature::from_armor_single(Cursor::new(armored.as_bytes())).unwrap();
        parsed.signature.issuer_fingerprint().into_iter().cloned().collect()
    }

    /// Sign [`CONTENT`] now and check the result as incoming mail would be.
    ///
    /// Input: the key. Returns the armored signature after asserting that
    /// the check finds it valid and made by a key that names [`ADDRESS`].
    fn sign_and_check(key: &PgpSecretKey) -> String {
        let at = now();
        let armored = sign_pgp(key, CONTENT, at).unwrap();
        let keys = [key.public_key().clone()];
        match verify_pgp_at(CONTENT, armored.as_bytes(), &keys, u64::from(at) + 60) {
            PgpOutcome::Valid(signer) => assert_eq!(signer.emails, [ADDRESS.to_string()]),
            other => panic!("not valid: {other:?}"),
        }
        armored
    }

    #[test]
    fn a_signing_subkey_next_to_a_public_only_subkey_signs() {
        let key = make_key(
            KeyVersion::V4,
            KeyType::Ed25519Legacy,
            false,
            vec![
                subkey(KeyVersion::V4, KeyType::ECDH(ECCCurve::Curve25519Legacy), false, true, false),
                subkey(KeyVersion::V4, KeyType::Ed25519Legacy, true, false, false),
            ],
        );
        let signing = key.secret_subkeys[1].key.fingerprint();
        let key = import_and_reload(&keep_public_half(key, 0));
        let armored = sign_and_check(&key);
        assert_eq!(issuer_fingerprints(&armored), [signing]);
    }

    #[test]
    fn a_secret_subkey_does_not_borrow_another_subkeys_right_to_sign() {
        // The subkey that may sign is public only; the secret ones may
        // authenticate and decrypt, never sign.
        let key = make_key(
            KeyVersion::V4,
            KeyType::Ed25519Legacy,
            false,
            vec![
                subkey(KeyVersion::V4, KeyType::Ed25519Legacy, true, false, false),
                subkey(KeyVersion::V4, KeyType::Ed25519Legacy, false, false, true),
                subkey(KeyVersion::V4, KeyType::ECDH(ECCCurve::Curve25519Legacy), false, true, false),
            ],
        );
        let key = import_and_reload(&keep_public_half(key, 0));
        assert_eq!(sign_pgp(&key, CONTENT, now()).unwrap_err(), PgpSignError::NoSigningKey);
    }

    #[test]
    fn a_signing_only_primary_key_without_subkeys_signs() {
        let key = import_and_reload(&make_key(KeyVersion::V4, KeyType::Ed25519Legacy, true, Vec::new()));
        let armored = sign_and_check(&key);
        assert_eq!(issuer_fingerprints(&armored), [key.key.primary_key.fingerprint()]);
    }

    #[test]
    fn a_version_6_key_signs() {
        let key = make_key(
            KeyVersion::V6,
            KeyType::Ed25519,
            true,
            vec![subkey(KeyVersion::V6, KeyType::X25519, false, true, false)],
        );
        let key = import_and_reload(&key);
        let armored = sign_and_check(&key);
        let (parsed, _) = DetachedSignature::from_armor_single(Cursor::new(armored.as_bytes())).unwrap();
        assert!(parsed.signature.issuer_key_id().is_empty(), "a version 6 signature names its maker by fingerprint");
        assert_eq!(issuer_fingerprints(&armored), [key.key.primary_key.fingerprint()]);
    }

    #[test]
    fn a_signature_made_here_is_accepted_by_the_check_for_incoming_mail() {
        let key = PgpSecretKey::generate("Gleb V.", "gleb@work.example").unwrap();
        // Read after the key was made, so the key is never newer than the
        // signature whatever the date.
        let now = now();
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
