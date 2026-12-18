//! Which OpenPGP signatures are strong enough to count.
//!
//! rPGP 0.22 checks a signature with whatever hash it names, MD5 and SHA-1
//! included. RFC 9580 (section 9.5) forbids relying on MD5, SHA-1 and
//! RIPEMD-160 for new signatures: with a hash that collides, a signature
//! made over one text also fits another. The rules here are the ones the
//! Sequoia library applies by default, in short:
//!
//! - MD5 and RIPEMD-160 never count.
//! - SHA-1 never counts on a signature over a message.
//! - SHA-1 counts on a key's own signatures (over its user ids and its
//!   subkeys) made before February 2023: keys from the 2000s still carry
//!   them, and forging one needs more than a collision.
//!
//! A revocation is honoured whatever its hash: ignoring one is the unsafe
//! direction.

use pgp::crypto::hash::HashAlgorithm;
use pgp::packet::Signature;

/// The moment SHA-1 stops counting on a key's own signatures: 1 February
/// 2023, 00:00 UTC, as Unix seconds.
const SHA1_SELF_SIGNATURE_END: u32 = 1_675_209_600;

/// What a signature is made over, which decides how strong its hash must be.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SignatureUse {
    /// A message.
    Message,
    /// The key's own user id, direct key data or subkey (a certification,
    /// a direct key signature, a subkey binding or its back signature).
    OwnKey,
}

/// Whether a signature's hash is strong enough for what it signs.
///
/// Inputs: the signature and what it is made over. Returns true for the
/// SHA-2 and SHA-3 family; for SHA-1 only on a key's own signature made
/// before February 2023; false for MD5, RIPEMD-160, a hash this build does
/// not know, and a signature that names no hash or (for SHA-1) no creation
/// time.
pub(crate) fn hash_accepted(signature: &Signature, signed: SignatureUse) -> bool {
    let Some(hash) = signature.hash_alg() else { return false };
    match hash {
        HashAlgorithm::Sha224
        | HashAlgorithm::Sha256
        | HashAlgorithm::Sha384
        | HashAlgorithm::Sha512
        | HashAlgorithm::Sha3_256
        | HashAlgorithm::Sha3_512 => true,
        HashAlgorithm::Sha1 => match signed {
            SignatureUse::Message => false,
            SignatureUse::OwnKey => {
                signature.created().is_some_and(|created| created.as_secs() < SHA1_SELF_SIGNATURE_END)
            }
        },
        HashAlgorithm::None | HashAlgorithm::Md5 | HashAlgorithm::Ripemd160 | HashAlgorithm::Private10 => false,
        // A hash number this build has no name for: not relied on.
        HashAlgorithm::Other(_) => false,
        // rPGP marks the list as one it may add to; a hash it adds later
        // is not relied on until it is listed above.
        _ => false,
    }
}

/// Whether a signature over a message has run out.
///
/// Inputs: the signature and the current time in Unix seconds. A signature
/// may say how long after its creation it stays valid. Returns true when it
/// says so and that time has passed; false when it never expires.
pub(crate) fn signature_expired(signature: &Signature, now: u64) -> bool {
    let Some(lifetime) = signature.signature_expiration_time().and_then(|duration| duration.as_secs()) else {
        return false;
    };
    let Some(created) = signature.created() else { return true };
    now >= u64::from(created.as_secs()) + u64::from(lifetime)
}
