//! The user's own OpenPGP keys: making one, reading one from a file, and
//! the forms it is kept in.
//!
//! A [`PgpSecretKey`] is always unlocked: a key file protected by a
//! passphrase is unlocked once, on import, and the caller stores the
//! unlocked bytes somewhere that is itself protected (on the Mac, the
//! Keychain). Rimu never asks for a passphrase again after that, and never
//! writes a secret key to a place of its own choosing.

use std::io::Cursor;

use pgp::composed::{
    ArmorOptions, Deserializable, EncryptionCaps, KeyType, SecretKeyParamsBuilder, SignedPublicKey, SignedSecretKey,
    SubkeyParamsBuilder,
};
use pgp::crypto::ecc_curve::ECCCurve;
use pgp::crypto::hash::HashAlgorithm;
use pgp::crypto::sym::SymmetricKeyAlgorithm;
use pgp::packet::SignatureType;
use pgp::ser::Serialize;
use pgp::types::{CompressionAlgorithm, KeyDetails, Password, SecretParams, Tag};
use smallvec::smallvec;
use zeroize::Zeroizing;

use crate::pgp_key::PgpKey;

/// The largest key file read, in bytes.
const MAX_KEY_BYTES: usize = 1024 * 1024;

/// Why a key file could not be taken in.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PgpImportError {
    /// The bytes are not an OpenPGP secret key, or the key names no
    /// address, or it has no key to decrypt with and none to sign with.
    NotAKey,
    /// The key is locked and no passphrase was given.
    NeedsPassphrase,
    /// The key is locked and the passphrase given does not open it.
    WrongPassphrase,
}

/// One of the user's own OpenPGP keys, with its secret half, unlocked.
#[derive(Debug, Clone)]
pub struct PgpSecretKey {
    /// The key as parsed; no part of it is passphrase-protected.
    pub(crate) key: SignedSecretKey,
    /// Its public half, with the addresses it names.
    public: PgpKey,
}

impl PgpSecretKey {
    /// Make a new key for a person.
    ///
    /// Inputs: the name and address to put in the key's user id (`Name
    /// <address>`, or the address alone for an empty name). The key is a
    /// version 4 key every OpenPGP program of the last decade reads: an
    /// Ed25519 primary key that certifies and signs, and a Curve25519
    /// subkey that decrypts. It never expires and has no passphrase.
    /// Returns the key, or `None` when the address is empty or the key
    /// cannot be made.
    pub fn generate(name: &str, email: &str) -> Option<Self> {
        let (name, email) = (name.trim(), email.trim());
        if email.is_empty() || email.contains(['<', '>', '\r', '\n']) || name.contains(['<', '>', '\r', '\n']) {
            return None;
        }
        let user_id = if name.is_empty() { format!("<{email}>") } else { format!("{name} <{email}>") };
        let subkey = SubkeyParamsBuilder::default()
            .key_type(KeyType::ECDH(ECCCurve::Curve25519Legacy))
            .can_encrypt(EncryptionCaps::All)
            .build()
            .ok()?;
        let params = SecretKeyParamsBuilder::default()
            .key_type(KeyType::Ed25519Legacy)
            .can_certify(true)
            .can_sign(true)
            .primary_user_id(user_id)
            .preferred_symmetric_algorithms(smallvec![SymmetricKeyAlgorithm::AES256, SymmetricKeyAlgorithm::AES128])
            .preferred_hash_algorithms(smallvec![HashAlgorithm::Sha512, HashAlgorithm::Sha256])
            .preferred_compression_algorithms(smallvec![CompressionAlgorithm::ZLIB, CompressionAlgorithm::ZIP])
            .subkey(subkey)
            .build()
            .ok()?;
        let key = params.generate(rand::thread_rng()).ok()?;
        Self::from_unlocked(key)
    }

    /// Read a key from a key file.
    ///
    /// Inputs: the file's bytes, binary or ASCII-armored (when several
    /// keys follow each other only the first is read), and the passphrase
    /// if the user gave one. A locked key is unlocked with the passphrase.
    /// Returns the unlocked key, or why not (see [`PgpImportError`]).
    pub fn import(bytes: &[u8], passphrase: Option<&str>) -> Result<Self, PgpImportError> {
        if bytes.len() > MAX_KEY_BYTES {
            return Err(PgpImportError::NotAKey);
        }
        let (mut key, _) =
            SignedSecretKey::from_reader_single(Cursor::new(bytes)).map_err(|_| PgpImportError::NotAKey)?;
        let locked = is_locked(key.primary_key.secret_params())
            || key.secret_subkeys.iter().any(|sub| is_locked(sub.key.secret_params()));
        if locked {
            let passphrase = Password::from(passphrase.ok_or(PgpImportError::NeedsPassphrase)?);
            if is_locked(key.primary_key.secret_params()) {
                key.primary_key.remove_password(&passphrase).map_err(|_| PgpImportError::WrongPassphrase)?;
            }
            for sub in &mut key.secret_subkeys {
                if is_locked(sub.key.secret_params()) {
                    sub.key.remove_password(&passphrase).map_err(|_| PgpImportError::WrongPassphrase)?;
                }
            }
        }
        Self::from_unlocked(key).ok_or(PgpImportError::NotAKey)
    }

    /// Read a key from the bytes [`PgpSecretKey::to_bytes`] wrote.
    ///
    /// Input: the stored bytes. Returns the key, or `None` when they are
    /// not an unlocked secret key that names an address.
    pub fn from_bytes(bytes: &[u8]) -> Option<Self> {
        Self::import(bytes, None).ok()
    }

    /// Wrap a parsed, unlocked key.
    ///
    /// Input: the key. A key is taken when it can do one of the two jobs
    /// Rimu has for it: decrypt (the primary key or a subkey whose secret
    /// half is here has an encryption algorithm) or sign (see
    /// [`can_sign`]). Whether it may sign at a given moment is judged
    /// again when it signs. Returns it with its public half, or `None`
    /// when the public half names no address the primary key signed (see
    /// [`PgpKey`]) or the key can neither decrypt nor sign.
    fn from_unlocked(key: SignedSecretKey) -> Option<Self> {
        let certificate = key.to_public_key();
        let decrypts = key.primary_key.algorithm().can_encrypt()
            || key.secret_subkeys.iter().any(|sub| sub.key.algorithm().can_encrypt());
        let signs = can_sign(&key, &certificate);
        let public = Some(PgpKey::from_key(certificate)).filter(|public| !public.emails().is_empty())?;
        (decrypts || signs).then_some(Self { key, public })
    }

    /// The key with its secret half, in binary form, for the caller to
    /// keep somewhere protected.
    ///
    /// Returns the bytes, which are wiped when dropped; empty if the key
    /// cannot be written (which a key that was parsed does not do).
    pub fn to_bytes(&self) -> Zeroizing<Vec<u8>> {
        Zeroizing::new(self.key.to_bytes().unwrap_or_default())
    }

    /// The public half: what the key names and what is safe to hand out.
    pub fn public_key(&self) -> &PgpKey {
        &self.public
    }

    /// The public half as an ASCII-armored text file, the form people
    /// send each other.
    ///
    /// Returns the text (`-----BEGIN PGP PUBLIC KEY BLOCK-----` …); empty
    /// if it cannot be written.
    pub fn public_armored(&self) -> String {
        self.key.to_public_key().to_armored_string(ArmorOptions::default()).unwrap_or_default()
    }
}

/// Whether a key has a key that can sign data, its dates aside.
///
/// Inputs: the key and its public half. The primary key can when its
/// algorithm signs and one of its self-signatures (a certification of a
/// user id, or a direct key signature, made by the primary key itself)
/// allows signing or limits it to no use at all, the rule a signature is
/// judged by (see [`PgpKey`]). A subkey can when its secret half is here,
/// its algorithm signs, and a binding the primary key made allows
/// signing. Returns true when one of them can.
fn can_sign(key: &SignedSecretKey, certificate: &SignedPublicKey) -> bool {
    let primary = &certificate.primary_key;
    let on_users = certificate.details.users.iter().flat_map(|user| {
        user.signatures.iter().filter(move |sig| {
            sig.is_certification() && sig.verify_certification(primary, Tag::UserId, &user.id).is_ok()
        })
    });
    let direct = certificate.details.direct_signatures.iter().filter(|sig| sig.verify_key(primary).is_ok());
    let primary_signs = primary.algorithm().can_sign()
        && on_users.chain(direct).any(|sig| {
            let flags = sig.key_flags();
            let limited = flags.certify() || flags.encrypt_comms() || flags.encrypt_storage() || flags.authentication();
            flags.sign() || !limited
        });
    primary_signs
        || key.secret_subkeys.iter().any(|sub| {
            sub.key.algorithm().can_sign()
                && sub.signatures.iter().any(|sig| {
                    sig.typ() == Some(SignatureType::SubkeyBinding)
                        && sig.key_flags().sign()
                        && sig.verify_subkey_binding(primary, sub.key.public_key()).is_ok()
                })
        })
}

/// Whether secret key material is protected by a passphrase.
fn is_locked(params: &SecretParams) -> bool {
    match params {
        SecretParams::Plain(_) => false,
        SecretParams::Encrypted(_) => true,
    }
}

#[cfg(test)]
mod tests {
    use pgp::composed::SubkeyParams;

    use super::*;

    const READER: &[u8] = include_bytes!("../tests/fixtures/pgp-reader.secret.key");
    const READER_PUBLIC: &[u8] = include_bytes!("../tests/fixtures/pgp-reader.key");
    const LOCKED: &[u8] = include_bytes!("../tests/fixtures/pgp-locked.secret.asc");

    #[test]
    fn a_new_key_names_its_owner_and_survives_storing() {
        let key = PgpSecretKey::generate("Gleb V.", "Gleb@Work.Example").unwrap();
        assert_eq!(key.public_key().emails(), ["gleb@work.example".to_string()]);
        assert_eq!(key.public_key().key_ids().len(), 2, "a primary key and a subkey");
        let again = PgpSecretKey::from_bytes(&key.to_bytes()).unwrap();
        assert_eq!(again.public_key().fingerprint(), key.public_key().fingerprint());
        let armored = key.public_armored();
        assert!(armored.starts_with("-----BEGIN PGP PUBLIC KEY BLOCK-----"), "{armored}");
        let public = PgpKey::from_bytes(armored.as_bytes()).unwrap();
        assert_eq!(public.fingerprint(), key.public_key().fingerprint());
        assert!(PgpSecretKey::from_bytes(armored.as_bytes()).is_none(), "the public half is not a secret key");
    }

    #[test]
    fn a_key_needs_an_address() {
        assert!(PgpSecretKey::generate("Gleb", "").is_none());
        assert!(PgpSecretKey::generate("Gleb", "a@b.example>\r\n<x@y.example").is_none());
        assert_eq!(
            PgpSecretKey::generate("", "a@b.example").unwrap().public_key().emails(),
            ["a@b.example".to_string()]
        );
    }

    #[test]
    fn a_key_file_is_read_with_or_without_a_passphrase() {
        let reader = PgpSecretKey::import(READER, None).unwrap();
        assert_eq!(reader.public_key().emails(), ["reader@rimu.example".to_string()]);
        assert_eq!(reader.public_key().fingerprint(), PgpKey::from_bytes(READER_PUBLIC).unwrap().fingerprint());
        // A passphrase nobody needed does no harm.
        assert!(PgpSecretKey::import(READER, Some("anything")).is_ok());

        assert_eq!(PgpSecretKey::import(LOCKED, None).unwrap_err(), PgpImportError::NeedsPassphrase);
        assert_eq!(PgpSecretKey::import(LOCKED, Some("wrong")).unwrap_err(), PgpImportError::WrongPassphrase);
        let locked = PgpSecretKey::import(LOCKED, Some("correct horse")).unwrap();
        assert_eq!(locked.public_key().emails(), ["locked@rimu.example".to_string()]);
        // What is stored afterwards opens without the passphrase.
        assert!(PgpSecretKey::from_bytes(&locked.to_bytes()).is_some());
    }

    /// Make a version 4 key that names `a@b.example`.
    ///
    /// Inputs: the primary key's algorithm, whether it may sign (it always
    /// certifies) and the subkeys. Returns the key file's bytes.
    fn key_file(key_type: KeyType, sign: bool, subkeys: Vec<SubkeyParams>) -> Vec<u8> {
        let mut builder = SecretKeyParamsBuilder::default();
        builder.key_type(key_type).can_certify(true).can_sign(sign).primary_user_id("<a@b.example>".into());
        for params in subkeys {
            builder.subkey(params);
        }
        builder.build().unwrap().generate(rand::thread_rng()).unwrap().to_bytes().unwrap()
    }

    #[test]
    fn a_key_that_only_signs_is_taken_in() {
        let bytes = key_file(KeyType::Ed25519Legacy, true, Vec::new());
        let key = PgpSecretKey::import(&bytes, None).unwrap();
        assert_eq!(key.public_key().emails(), ["a@b.example".to_string()]);
        assert!(PgpSecretKey::from_bytes(&key.to_bytes()).is_some());
    }

    #[test]
    fn a_key_that_can_neither_sign_nor_decrypt_is_not_a_key() {
        // The primary key only certifies; its one subkey only authenticates.
        let authenticates =
            SubkeyParamsBuilder::default().key_type(KeyType::Ed25519Legacy).can_authenticate(true).build().unwrap();
        let bytes = key_file(KeyType::Ed25519Legacy, false, vec![authenticates]);
        assert_eq!(PgpSecretKey::import(&bytes, None).unwrap_err(), PgpImportError::NotAKey);
        assert_eq!(
            PgpSecretKey::import(&key_file(KeyType::Ed25519Legacy, false, Vec::new()), None).unwrap_err(),
            PgpImportError::NotAKey
        );
    }

    #[test]
    fn a_key_with_a_signing_subkey_alone_is_taken_in() {
        let signs = SubkeyParamsBuilder::default().key_type(KeyType::Ed25519Legacy).can_sign(true).build().unwrap();
        assert!(PgpSecretKey::import(&key_file(KeyType::Ed25519Legacy, false, vec![signs]), None).is_ok());
    }

    #[test]
    fn other_bytes_are_not_a_key() {
        assert_eq!(PgpSecretKey::import(b"", None).unwrap_err(), PgpImportError::NotAKey);
        assert_eq!(PgpSecretKey::import(b"hello", Some("x")).unwrap_err(), PgpImportError::NotAKey);
        assert_eq!(PgpSecretKey::import(READER_PUBLIC, None).unwrap_err(), PgpImportError::NotAKey);
        assert_eq!(PgpSecretKey::import(&vec![0x95; MAX_KEY_BYTES + 1], None).unwrap_err(), PgpImportError::NotAKey);
    }
}
