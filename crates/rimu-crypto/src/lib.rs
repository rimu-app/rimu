//! Checking the signatures on signed mail: OpenPGP (RFC 9580, with rPGP)
//! and S/MIME (RFC 8551, with the macOS Security framework).
//!
//! The crate works on bytes that `rimu-mime` took out of a message: the
//! signed content, the signature and candidate keys. It never reads the
//! mail store, the Keychain's private keys or the network, and it leaves
//! the question "is this the sender's key?" to the caller, which knows the
//! `From` address: each check reports the addresses the signing key or
//! certificate names.
//!
//! S/MIME is only checked on macOS for now; elsewhere [`verify_smime`] and
//! [`smime_content`] return `None`, as for mail that is not signed.

mod autocrypt;
mod pgp_key;
mod pgp_verify;
mod smime;
mod user_id;

pub use autocrypt::{autocrypt_key, AutocryptKey};
pub use pgp_key::PgpKey;
pub use pgp_verify::{pgp_signature_issuers, verify_pgp, PgpOutcome, PgpSigner};
pub use smime::{smime_content, verify_smime, SmimeOutcome, SmimeSigner};
