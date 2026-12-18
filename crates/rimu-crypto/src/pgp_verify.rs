//! Checking a detached OpenPGP signature (PGP/MIME, RFC 3156).

use std::io::Cursor;

use pgp::composed::{Deserializable, DetachedSignature};

use crate::pgp_key::PgpKey;

/// The largest signature part read, in bytes. A signature is a few hundred
/// bytes; this bounds the work on a hostile part.
const MAX_SIGNATURE_BYTES: usize = 64 * 1024;

/// The most signatures looked at in one signature part.
const MAX_SIGNATURES: usize = 8;

/// The key that made a signature that holds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PgpSigner {
    /// The addresses the key names, lower-cased, never empty.
    pub emails: Vec<String>,
    /// The key's key id: 16 upper-case hex characters.
    pub key_id: String,
    /// The key's fingerprint, upper-case hex.
    pub fingerprint: String,
}

/// What checking an OpenPGP signature found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PgpOutcome {
    /// The signature is this key's signature over the content, and the key
    /// was good when it was made.
    Valid(PgpSigner),
    /// A known key is named as the maker, and the signature does not fit
    /// the content: one of the two was changed.
    Invalid,
    /// Nothing could be checked: none of the keys given made the signature,
    /// the key that did was not good at the time (expired, revoked, not for
    /// signing), or the part holds no signature that can be read.
    NoKey,
}

/// Read the signatures in a signature part.
///
/// Input: the part's bytes, armored or binary. Returns up to
/// [`MAX_SIGNATURES`] signatures that parse; empty for anything else.
fn signatures(bytes: &[u8]) -> Vec<DetachedSignature> {
    if bytes.len() > MAX_SIGNATURE_BYTES {
        return Vec::new();
    }
    let Ok((parsed, _)) = DetachedSignature::from_reader_many(Cursor::new(bytes)) else {
        return Vec::new();
    };
    parsed.take(MAX_SIGNATURES).filter_map(Result::ok).collect()
}

/// The key ids a signature part names as its makers, for looking the keys
/// up.
///
/// Input: the signature part's bytes. Returns each id as 16 upper-case hex
/// characters; a maker named only by fingerprint is listed by the key id
/// inside that fingerprint (its last eight bytes for version 4, its first
/// eight for version 6). Empty when no signature can be read.
pub fn pgp_signature_issuers(signature: &[u8]) -> Vec<String> {
    let mut ids: Vec<String> = Vec::new();
    for parsed in signatures(signature) {
        let by_id = parsed.signature.issuer_key_id().into_iter().map(|id| id.to_string());
        let by_fingerprint = parsed.signature.issuer_fingerprint().into_iter().filter_map(|fingerprint| {
            let bytes = fingerprint.as_bytes();
            let id = match bytes.len() {
                20 => bytes.get(12..20),
                32 => bytes.get(0..8),
                // Version 2 and 3 fingerprints do not contain the key id.
                _ => None,
            }?;
            Some(id.iter().map(|byte| format!("{byte:02x}")).collect::<String>())
        });
        for id in by_id.chain(by_fingerprint) {
            let id = id.to_uppercase();
            if !ids.contains(&id) {
                ids.push(id);
            }
        }
    }
    ids
}

/// Check a detached OpenPGP signature.
///
/// Inputs: the signed bytes exactly as signed (for PGP/MIME, the first
/// part of the `multipart/signed` with CRLF line ends), the signature
/// part's bytes (armored or binary), and the keys that might have made it.
/// Every signature in the part is tried against every key it names. One
/// that fits, from a key that was good at the signature's own creation
/// time, makes the result [`PgpOutcome::Valid`]; failing that, one that
/// names a given key and does not fit makes it [`PgpOutcome::Invalid`];
/// otherwise [`PgpOutcome::NoKey`]. Whether the key belongs to the sender
/// is the caller's question: compare [`PgpSigner::emails`] with `From`.
pub fn verify_pgp(content: &[u8], signature: &[u8], keys: &[PgpKey]) -> PgpOutcome {
    let mut outcome = PgpOutcome::NoKey;
    for parsed in signatures(signature) {
        let signature = &parsed.signature;
        for key in keys {
            let Some(signer) = key.signer_of(signature) else { continue };
            if !key.verifies(signer, signature, content) {
                outcome = PgpOutcome::Invalid;
                continue;
            }
            if signature.created().is_some_and(|at| key.usable_at(signer, at)) {
                return PgpOutcome::Valid(PgpSigner {
                    emails: key.emails().to_vec(),
                    key_id: key.key_id(),
                    fingerprint: key.fingerprint(),
                });
            }
        }
    }
    outcome
}
