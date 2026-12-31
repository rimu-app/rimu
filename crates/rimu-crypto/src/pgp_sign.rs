//! Signing outgoing mail with one of the user's own OpenPGP keys.
//!
//! The signature is a detached one over the bytes given (RFC 3156: the
//! MIME entity that becomes the first part of a `multipart/signed`
//! message, with CRLF line ends). It is made with SHA-256 wherever the
//! signing key allows it, and with the shortest longer SHA-2 digest the
//! key requires otherwise (RFC 9580 §5.2.3.2 and §5.2.3.5: SHA-384 for
//! ECDSA over P-384, SHA-512 for P-521 and Ed448). The caller learns
//! which one, for the message's `micalg`.

use pgp::composed::{ArmorOptions, DetachedSignature};
use pgp::crypto::ecc_curve::ECCCurve;
use pgp::crypto::hash::HashAlgorithm;
use pgp::packet::{SignatureConfig, SignatureType, SignatureVersion, Subpacket, SubpacketData};
use pgp::types::{EcdsaPublicParams, KeyDetails, KeyVersion, Password, PublicParams, SigningKey, Timestamp};

use crate::pgp_key::{Signer, Standing};
use crate::pgp_secret::PgpSecretKey;

/// A detached signature made by [`sign_pgp`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PgpSignature {
    /// The signature, ASCII-armored.
    pub armored: String,
    /// The `micalg` parameter of the `multipart/signed` message that
    /// carries it (RFC 3156 §5): `pgp-sha256`, `pgp-sha384` or
    /// `pgp-sha512`, after the digest the signature was made with.
    pub micalg: &'static str,
}

/// Why a message could not be signed with an OpenPGP key.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PgpSignError {
    /// No key of the certificate may sign at the moment: each is expired,
    /// revoked or limited to other uses.
    NoSigningKey,
    /// The keys that may sign could not make the signature.
    Failed,
}

/// The digests a signature is made with here.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Digest {
    /// SHA-256: every key that allows it.
    Sha256,
    /// SHA-384: ECDSA over a 384-bit curve.
    Sha384,
    /// SHA-512: ECDSA over P-521 or a 512-bit curve, and Ed448.
    Sha512,
}

impl Digest {
    /// The digest a key signs with.
    ///
    /// Input: the public parameters of the key that signs. RFC 9580
    /// requires a digest at least as long as an ECDSA key's curve
    /// (§5.2.3.2; 512 bits for P-521) and SHA-512 or longer for Ed448
    /// (§5.2.3.5), and rPGP refuses to sign with less; every other
    /// signing algorithm takes SHA-256. Returns the shortest of SHA-256,
    /// SHA-384 and SHA-512 the key allows, or `None` for a key that makes
    /// no signature here: one whose algorithm does not sign (encryption
    /// only, or unknown) and a DSA key, which RFC 9580 §12.5 forbids
    /// signing with.
    pub(crate) fn for_key(params: &PublicParams) -> Option<Self> {
        match params {
            PublicParams::RSA(_) | PublicParams::EdDSALegacy(_) | PublicParams::Ed25519(_) => Some(Self::Sha256),
            // RFC 9580 §12.5: an implementation must not make DSA
            // signatures. A DSA key is passed over like one that cannot
            // sign, so another key of the user's can.
            PublicParams::DSA(_) => None,
            PublicParams::ECDSA(ecdsa) => Some(match ecdsa {
                EcdsaPublicParams::P256 { .. }
                | EcdsaPublicParams::Secp256k1 { .. }
                | EcdsaPublicParams::BrainpoolP256 { .. } => Self::Sha256,
                EcdsaPublicParams::P384 { .. } | EcdsaPublicParams::BrainpoolP384 { .. } => Self::Sha384,
                EcdsaPublicParams::P521 { .. } => Self::Sha512,
                // rPGP cannot sign over these curves; the digest is
                // still the one the curve requires.
                EcdsaPublicParams::Unsupported { curve, .. } => Self::for_curve(curve),
            }),
            PublicParams::Ed448(_) => Some(Self::Sha512),
            PublicParams::ECDH(_)
            | PublicParams::Elgamal(_)
            | PublicParams::X25519(_)
            | PublicParams::X448(_)
            | PublicParams::Unknown { .. } => None,
        }
    }

    /// The digest an ECDSA key over a curve signs with.
    ///
    /// Input: the curve. Returns SHA-384 for 384-bit curves, SHA-512 for
    /// P-521 and 512-bit curves, and SHA-256 for the rest, including a
    /// curve this build has no name for (an open-ended set; rPGP cannot
    /// sign over it whatever the digest).
    fn for_curve(curve: &ECCCurve) -> Self {
        match curve {
            ECCCurve::P384 | ECCCurve::BrainpoolP384r1 => Self::Sha384,
            ECCCurve::P521 | ECCCurve::BrainpoolP512r1 => Self::Sha512,
            ECCCurve::P256
            | ECCCurve::BrainpoolP256r1
            | ECCCurve::Secp256k1
            | ECCCurve::Curve25519Legacy
            | ECCCurve::Ed25519Legacy => Self::Sha256,
            ECCCurve::Unknown(_) => Self::Sha256,
        }
    }

    /// The hash algorithm rPGP signs with for this digest.
    ///
    /// Returns it.
    pub(crate) fn hash(self) -> HashAlgorithm {
        match self {
            Self::Sha256 => HashAlgorithm::Sha256,
            Self::Sha384 => HashAlgorithm::Sha384,
            Self::Sha512 => HashAlgorithm::Sha512,
        }
    }

    /// The `micalg` that names this digest in a `multipart/signed`
    /// message (RFC 3156 §5).
    ///
    /// Returns it.
    fn micalg(self) -> &'static str {
        match self {
            Self::Sha256 => "pgp-sha256",
            Self::Sha384 => "pgp-sha384",
            Self::Sha512 => "pgp-sha512",
        }
    }
}

/// Sign content with one of the user's own keys.
///
/// Inputs: the key, the bytes to sign and the current time in Unix
/// seconds (the signature's creation time). The keys that may sign data
/// at that time are tried in turn, the subkeys first and then the
/// primary key (the rules are the ones a signature on incoming mail is
/// judged by, so what is made here is what a reader will accept); the
/// first that makes a signature signs, so one that cannot (a secret half
/// still locked, an algorithm rPGP cannot sign with) does not stop the
/// others. Only subkeys whose secret half is at hand are tried, each
/// judged as the subkey of the certificate with the same fingerprint: a
/// key file may hold some subkeys as public halves only, so positions in
/// the two lists differ. A DSA key is never one of them (RFC 9580 §12.5
/// forbids making DSA signatures). The armor of a version 6 signature has
/// no CRC24 line (§6.1). Returns the detached signature, ASCII-armored,
/// with the `micalg` of the digest it was made with; or
/// [`PgpSignError::NoSigningKey`] when no key may sign then, and
/// [`PgpSignError::Failed`] when none of those that may could.
pub fn sign_pgp(key: &PgpSecretKey, content: &[u8], now: u32) -> Result<PgpSignature, PgpSignError> {
    let at = Timestamp::from_secs(now);
    let signing_keys = signing_keys_at(key, at);
    if signing_keys.is_empty() {
        return Err(PgpSignError::NoSigningKey);
    }
    let made = signing_keys.into_iter().find_map(|signing_key| sign_with(signing_key, content, at).ok());
    let (signature, digest) = made.ok_or(PgpSignError::Failed)?;
    // RFC 9580 §6.1: the armor of a version 6 signature carries no CRC24
    // line; that of a version 4 signature keeps it, for old readers.
    let armor = match signature.version() {
        SignatureVersion::V6 => ArmorOptions { include_checksum: false, ..ArmorOptions::default() },
        SignatureVersion::V2 | SignatureVersion::V3 | SignatureVersion::V4 | SignatureVersion::V5 => {
            ArmorOptions::default()
        }
        SignatureVersion::Other(_) => ArmorOptions::default(),
    };
    let armored = DetachedSignature::new(signature).to_armored_string(armor).map_err(|_| PgpSignError::Failed)?;
    Ok(PgpSignature { armored, micalg: digest.micalg() })
}

/// The parts of a key that may sign data at a moment, in the order they
/// are tried.
///
/// Inputs: the key and the moment. Returns the subkeys whose secret half
/// is at hand and that were good for signing then, followed by the primary
/// key if it was; empty when nothing of the key may sign then.
pub(crate) fn signing_keys_at(key: &PgpSecretKey, at: Timestamp) -> Vec<&dyn SigningKey> {
    let public = key.public_key();
    let good = |signer: Signer| public.standing_at(signer, at) == Standing::Good;
    let subkeys =
        key.key.secret_subkeys.iter().filter(|sub| public.subkey_with(&sub.key.fingerprint()).is_some_and(good));
    let mut keys: Vec<&dyn SigningKey> = subkeys.map(|sub| &sub.key as &dyn SigningKey).collect();
    if good(Signer::Primary) {
        keys.push(&key.key.primary_key);
    }
    keys
}

/// Make one binary signature.
///
/// Inputs: the key that signs (unlocked), the bytes and the creation
/// time. The digest is the one the key allows (see [`Digest::for_key`]).
/// The signature's version follows the key's (RFC 9580 §5.2.3): a
/// version 4 key makes a version 4 signature that names its maker by
/// fingerprint (hashed) and by key id (unhashed); a version 6 key makes a
/// salted version 6 signature that names its maker by fingerprint alone,
/// as that version requires. Returns the signature packet with the digest
/// it was made with, or [`PgpSignError::Failed`] (also for a key whose
/// algorithm does not sign, and for a key of a version that cannot make
/// data signatures here: 2, 3, 5 or unknown).
fn sign_with(
    signer: &dyn SigningKey,
    content: &[u8],
    at: Timestamp,
) -> Result<(pgp::packet::Signature, Digest), PgpSignError> {
    let failed = |_| PgpSignError::Failed;
    let digest = Digest::for_key(signer.public_params()).ok_or(PgpSignError::Failed)?;
    let (typ, algorithm, hash) = (SignatureType::Binary, signer.algorithm(), digest.hash());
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
            let mut config = SignatureConfig::v6(&mut rand::rng(), typ, algorithm, hash).map_err(failed)?;
            config.hashed_subpackets = vec![created, fingerprint];
            config
        }
        KeyVersion::V2 | KeyVersion::V3 | KeyVersion::V5 | KeyVersion::Other(_) => return Err(PgpSignError::Failed),
    };
    let signature = config.sign(&Box::new(signer), &Password::empty(), content).map_err(failed)?;
    Ok((signature, digest))
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;
    use std::time::{SystemTime, UNIX_EPOCH};

    use pgp::composed::{
        Deserializable, DsaKeySize, EncryptionCaps, KeyType, SecretKeyParamsBuilder, SignedSecretKey, SubkeyParams,
        SubkeyParamsBuilder,
    };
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
        builder.build().unwrap().generate(&mut rand::rng()).unwrap()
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
    /// Input: the key. Returns the signature after asserting that the
    /// check finds it valid and made by a key that names [`ADDRESS`].
    fn sign_and_check(key: &PgpSecretKey) -> PgpSignature {
        let at = now();
        let signature = sign_pgp(key, CONTENT, at).unwrap();
        let keys = [key.public_key().clone()];
        match verify_pgp_at(CONTENT, signature.armored.as_bytes(), &keys, u64::from(at) + 60) {
            PgpOutcome::Valid(signer) => assert_eq!(signer.emails, [ADDRESS.to_string()]),
            other => panic!("not valid: {other:?}"),
        }
        signature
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
        let armored = sign_and_check(&key).armored;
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
        let armored = sign_and_check(&key).armored;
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
        let armored = sign_and_check(&key).armored;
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
        let armored = sign_pgp(&key, CONTENT, now).unwrap().armored;
        assert!(armored.starts_with("-----BEGIN PGP SIGNATURE-----"), "{armored}");
        let keys = [key.public_key().clone()];
        match verify_pgp_at(CONTENT, armored.as_bytes(), &keys, u64::from(now) + 60) {
            PgpOutcome::Valid(signer) => assert_eq!(signer.emails, ["gleb@work.example".to_string()]),
            other => panic!("not valid: {other:?}"),
        }
        let changed = b"Content-Type: text/plain\r\n\r\nThe contract is ready to burn.\r\n";
        assert!(matches!(verify_pgp_at(changed, armored.as_bytes(), &keys, u64::from(now) + 60), PgpOutcome::Invalid));
    }

    /// The hash a signature was made with, as its packet names it.
    ///
    /// Input: an armored detached signature. Returns the hash algorithm.
    fn signed_hash(armored: &str) -> HashAlgorithm {
        let (parsed, _) = DetachedSignature::from_armor_single(Cursor::new(armored.as_bytes())).unwrap();
        parsed.signature.hash_alg().unwrap()
    }

    /// Make a key whose primary key alone signs, sign with it and check
    /// the digest.
    ///
    /// Inputs: the key's version, its algorithm, the hash the signature
    /// must be made with and the `micalg` that must be reported for it.
    /// Asserts that the key signs, that the check for incoming mail finds
    /// the signature valid, and that the packet and the reported `micalg`
    /// both name that hash.
    fn assert_signs_with(version: KeyVersion, key_type: KeyType, hash: HashAlgorithm, micalg: &str) {
        let key = import_and_reload(&make_key(version, key_type.clone(), true, Vec::new()));
        let signature = sign_and_check(&key);
        assert_eq!(signed_hash(&signature.armored), hash, "{version:?} {key_type:?}");
        assert_eq!(signature.micalg, micalg, "{version:?} {key_type:?}");
    }

    #[test]
    fn an_ecdsa_p256_key_signs_with_sha256() {
        assert_signs_with(KeyVersion::V4, KeyType::ECDSA(ECCCurve::P256), HashAlgorithm::Sha256, "pgp-sha256");
    }

    #[test]
    fn an_ecdsa_p384_key_signs_with_sha384() {
        assert_signs_with(KeyVersion::V4, KeyType::ECDSA(ECCCurve::P384), HashAlgorithm::Sha384, "pgp-sha384");
    }

    #[test]
    fn a_brainpool_key_signs_with_a_digest_as_long_as_its_curve() {
        for (curve, hash, micalg) in [
            (ECCCurve::BrainpoolP256r1, HashAlgorithm::Sha256, "pgp-sha256"),
            (ECCCurve::BrainpoolP384r1, HashAlgorithm::Sha384, "pgp-sha384"),
        ] {
            assert_signs_with(KeyVersion::V4, KeyType::ECDSA(curve), hash, micalg);
        }
    }

    #[test]
    fn an_ecdsa_p521_key_signs_with_sha512() {
        assert_signs_with(KeyVersion::V4, KeyType::ECDSA(ECCCurve::P521), HashAlgorithm::Sha512, "pgp-sha512");
    }

    #[test]
    fn a_legacy_ed25519_key_signs_with_sha256() {
        assert_signs_with(KeyVersion::V4, KeyType::Ed25519Legacy, HashAlgorithm::Sha256, "pgp-sha256");
    }

    #[test]
    fn an_ed25519_key_signs_with_sha256() {
        assert_signs_with(KeyVersion::V4, KeyType::Ed25519, HashAlgorithm::Sha256, "pgp-sha256");
        assert_signs_with(KeyVersion::V6, KeyType::Ed25519, HashAlgorithm::Sha256, "pgp-sha256");
    }

    #[test]
    fn an_ed448_key_signs_with_sha512() {
        assert_signs_with(KeyVersion::V4, KeyType::Ed448, HashAlgorithm::Sha512, "pgp-sha512");
        assert_signs_with(KeyVersion::V6, KeyType::Ed448, HashAlgorithm::Sha512, "pgp-sha512");
    }

    #[test]
    fn a_signing_subkey_that_needs_a_longer_digest_signs() {
        let key = make_key(
            KeyVersion::V4,
            KeyType::Ed25519Legacy,
            false,
            vec![subkey(KeyVersion::V4, KeyType::ECDSA(ECCCurve::P384), true, false, false)],
        );
        let signing = key.secret_subkeys[0].key.fingerprint();
        let key = import_and_reload(&key);
        let signature = sign_and_check(&key);
        assert_eq!(issuer_fingerprints(&signature.armored), [signing]);
        assert_eq!(signed_hash(&signature.armored), HashAlgorithm::Sha384);
        assert_eq!(signature.micalg, "pgp-sha384");
    }

    #[test]
    fn a_signing_subkey_that_cannot_sign_is_passed_over_for_the_next() {
        let key = make_key(
            KeyVersion::V4,
            KeyType::Ed25519Legacy,
            false,
            vec![
                subkey(KeyVersion::V4, KeyType::Ed25519Legacy, true, false, false),
                subkey(KeyVersion::V4, KeyType::Ed25519Legacy, true, false, false),
            ],
        );
        let second = key.secret_subkeys[1].key.fingerprint();
        let mut key = import_and_reload(&key);
        // The first subkey may sign by its binding, but its secret half
        // is locked again, so it cannot make a signature.
        key.key.secret_subkeys[0].key.set_password(&mut rand::rng(), &Password::from("locked")).unwrap();
        let signature = sign_and_check(&key);
        assert_eq!(issuer_fingerprints(&signature.armored), [second]);
    }

    /// Whether an armored block ends with a CRC24 line (`=` and four
    /// Base64 characters before the last line).
    ///
    /// Input: the armor. Returns whether it has one.
    fn has_checksum_line(armored: &str) -> bool {
        armored.lines().any(|line| line.len() == 5 && line.starts_with('='))
    }

    #[test]
    fn the_armor_of_a_version_6_signature_has_no_checksum_line() {
        for key_type in [KeyType::Ed25519, KeyType::Ed448] {
            let key = import_and_reload(&make_key(KeyVersion::V6, key_type, true, Vec::new()));
            // Checked as valid by the reader, and without the line.
            let signature = sign_and_check(&key);
            assert!(!has_checksum_line(&signature.armored), "{}", signature.armored);
            assert!(signature.armored.trim_end().ends_with("-----END PGP SIGNATURE-----"));
        }
        // A version 4 signature keeps it.
        let key = import_and_reload(&make_key(KeyVersion::V4, KeyType::Ed25519Legacy, true, Vec::new()));
        assert!(has_checksum_line(&sign_and_check(&key).armored));
    }

    #[test]
    fn a_dsa_key_makes_no_signature() {
        // A key whose only signer is DSA: it may sign by its flags, and
        // no signature is made with it.
        let dsa = KeyType::Dsa(DsaKeySize::B1024);
        let key = import_and_reload(&make_key(KeyVersion::V4, dsa.clone(), true, Vec::new()));
        assert_eq!(sign_pgp(&key, CONTENT, now()).unwrap_err(), PgpSignError::Failed);

        // Beside a signer that is allowed, the DSA key is passed over.
        let key = make_key(
            KeyVersion::V4,
            dsa,
            true,
            vec![subkey(KeyVersion::V4, KeyType::Ed25519Legacy, true, false, false)],
        );
        let subkey_fingerprint = key.secret_subkeys[0].key.fingerprint();
        let signature = sign_and_check(&import_and_reload(&key));
        assert_eq!(issuer_fingerprints(&signature.armored), [subkey_fingerprint]);

        // A DSA subkey first, then the primary key that is allowed.
        let key = make_key(
            KeyVersion::V4,
            KeyType::Ed25519Legacy,
            true,
            vec![subkey(KeyVersion::V4, KeyType::Dsa(DsaKeySize::B1024), true, false, false)],
        );
        let primary = key.primary_key.fingerprint();
        let signature = sign_and_check(&import_and_reload(&key));
        assert_eq!(issuer_fingerprints(&signature.armored), [primary]);
    }

    #[test]
    fn a_key_made_after_the_signing_time_signs_nothing() {
        let key = PgpSecretKey::generate("", "gleb@work.example").unwrap();
        // The key was made now; a clock set to 2001 is before it existed.
        assert_eq!(sign_pgp(&key, CONTENT, 1_000_000_000).unwrap_err(), PgpSignError::NoSigningKey);
    }
}
