//! Signed and encrypted mail: checking signatures, opening mail encrypted
//! to the user, and signing and encrypting what the user sends, with OpenPGP (RFC 9580,
//! with rPGP) and S/MIME (RFC 8551, with the macOS Security framework).
//!
//! The crate works on bytes that `rimu-mime` took out of a message: the
//! signed content, the signature and candidate keys. It never reads the
//! mail store or the network; a private key is used only through a
//! [`PgpSecretKey`] or [`SmimeIdentity`] the caller hands it (a Keychain
//! key never leaves the Keychain). Checking a signature leaves
//! the question "is this the sender's key?" to the caller, which knows the
//! `From` address: each check reports the addresses the signing key or
//! certificate names.
//!
//! S/MIME is only checked on macOS for now; elsewhere [`verify_smime`] and
//! [`smime_content`] return `None`, as for mail that is not signed.

mod autocrypt;
mod ber;
mod certificate;
mod der_writer;
mod pgp_decrypt;
mod pgp_encrypt;
mod pgp_key;
mod pgp_policy;
mod pgp_secret;
mod pgp_sign;
mod pgp_verify;
mod smime;
mod smime_decrypt;
mod smime_encrypt;
mod smime_identity;
mod smime_recipient;
#[cfg(target_os = "macos")]
mod smime_trust;
mod user_id;

pub use autocrypt::{autocrypt_field, autocrypt_key, AutocryptKey};
pub use certificate::{certificate_info, CertificateInfo};
pub use pgp_decrypt::{decrypt_pgp, PgpDecryption, PgpOpened};
pub use pgp_encrypt::{encrypt_pgp, PgpEncryptError};
pub use pgp_key::PgpKey;
pub use pgp_secret::{PgpImportError, PgpSecretKey};
pub use pgp_sign::{sign_pgp, PgpSignError, PgpSignature};
pub use pgp_verify::{pgp_signature_issuers, verify_pgp, verify_pgp_at, PgpOutcome, PgpSigner, PgpUnchecked};
pub use smime::{smime_content, verify_smime, SmimeOutcome, SmimeSigner};
pub use smime_decrypt::{decrypt_smime, is_smime_encrypted, KeyWrap, SmimeDecryption, SmimeIdentity, SmimeOpened};
pub use smime_encrypt::{encrypt_smime, SmimeEncryptError};
pub use smime_identity::{keychain_identities, KeychainIdentity, KeychainSearch, KeychainUnread};
pub use smime_recipient::{check_smime_recipient, opens_smime, SmimeUnusable};
