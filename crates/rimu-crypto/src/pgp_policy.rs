//! Which OpenPGP signatures are strong enough to count.
//!
//! rPGP 0.22 checks a signature with whatever hash it names, MD5 and SHA-1
//! included. RFC 9580 (section 9.5) forbids relying on MD5, SHA-1 and
//! RIPEMD-160 for new signatures: with a hash that collides, a signature
//! made over one text also fits another. None of the three counts here,
//! on a message or on a key's own signatures (over its user ids and its
//! subkeys).
//!
//! The date a signature carries is its maker's claim and decides nothing
//! about its hash: a forger writes any date. The Sequoia library accepted
//! SHA-1 on a key's own signatures until February 2023, measured by the
//! clock of the program that checks, and that day has passed. A key that
//! has only SHA-1 self-signatures names nobody until its owner signs it
//! again.
//!
//! A revocation is honoured whatever its hash: ignoring one is the unsafe
//! direction.

use pgp::crypto::hash::HashAlgorithm;
use pgp::packet::Signature;

/// Whether a signature's hash is strong enough to rely on.
///
/// Input: the signature, over a message or over a part of a key. Returns
/// true for the SHA-2 and SHA-3 family; false for SHA-1, MD5, RIPEMD-160,
/// a hash this build does not know, and a signature that names no hash.
pub(crate) fn hash_accepted(signature: &Signature) -> bool {
    let Some(hash) = signature.hash_alg() else { return false };
    match hash {
        HashAlgorithm::Sha224
        | HashAlgorithm::Sha256
        | HashAlgorithm::Sha384
        | HashAlgorithm::Sha512
        | HashAlgorithm::Sha3_256
        | HashAlgorithm::Sha3_512 => true,
        HashAlgorithm::None
        | HashAlgorithm::Md5
        | HashAlgorithm::Sha1
        | HashAlgorithm::Ripemd160
        | HashAlgorithm::Private10 => false,
        // A hash number this build has no name for: not relied on.
        HashAlgorithm::Other(_) => false,
        // rPGP marks the list as one it may add to; a hash it adds later
        // is not relied on until it is listed above.
        _ => false,
    }
}

/// Whether a signature has run out at a moment.
///
/// Inputs: the signature (over a message, a user id or a subkey) and the
/// moment in Unix seconds: the current time for a message's signature,
/// the message's signing time for a key's own signatures. A signature may
/// say how long after its creation it stays valid (RFC 9580, section
/// 5.2.3.18). Returns true when it says so and that time has passed by
/// the moment; false when it never expires.
pub(crate) fn signature_expired(signature: &Signature, now: u64) -> bool {
    let Some(lifetime) = signature.signature_expiration_time().and_then(|duration| duration.as_secs()) else {
        return false;
    };
    let Some(created) = signature.created() else { return true };
    now >= u64::from(created.as_secs()) + u64::from(lifetime)
}
