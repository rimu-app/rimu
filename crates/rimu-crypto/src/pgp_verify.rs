//! Checking a detached OpenPGP signature (PGP/MIME, RFC 3156).

use std::io::Cursor;
use std::time::{SystemTime, UNIX_EPOCH};

use pgp::composed::{Deserializable, DetachedSignature};
use pgp::packet::Signature;

use crate::pgp_key::{PgpKey, Signer};
use crate::pgp_policy::{hash_accepted, signature_expired, SignatureUse};

/// The largest signature part read, in bytes. A signature is a few hundred
/// bytes; this bounds the work on a hostile part.
const MAX_SIGNATURE_BYTES: usize = 64 * 1024;

/// How far ahead of this Mac's clock a signature's date may be, in seconds:
/// a day covers clocks that are set wrong.
const MAX_CLOCK_SKEW_SECONDS: u64 = 24 * 60 * 60;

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
    let parsed = signatures(signature);
    issuers(parsed.iter().map(|parsed| &parsed.signature))
}

/// The key ids some signatures name as their makers.
///
/// Input: the signatures. Returns the ids as [`pgp_signature_issuers`]
/// does, each once.
pub(crate) fn issuers<'a>(signatures: impl Iterator<Item = &'a Signature>) -> Vec<String> {
    let mut ids: Vec<String> = Vec::new();
    for signature in signatures {
        let by_id = signature.issuer_key_id().into_iter().map(|id| id.to_string());
        let by_fingerprint = signature.issuer_fingerprint().into_iter().filter_map(|fingerprint| {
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

/// Check a detached OpenPGP signature, as of now.
///
/// Inputs and result as [`verify_pgp_at`], with the system clock as the
/// current time.
pub fn verify_pgp(content: &[u8], signature: &[u8], keys: &[PgpKey]) -> PgpOutcome {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |since| since.as_secs());
    verify_pgp_at(content, signature, keys, now)
}

/// Check a detached OpenPGP signature.
///
/// Inputs: the signed bytes exactly as signed (for PGP/MIME, the first
/// part of the `multipart/signed` with CRLF line ends), the signature
/// part's bytes (armored or binary), the keys that might have made it, and
/// the current time in Unix seconds. Every signature in the part is tried
/// against every key it names, except a signature made with a hash too
/// weak to rely on (MD5, SHA-1, RIPEMD-160), one that has run out (a
/// signature can carry its own expiry), and one dated more than a day
/// ahead of the current time: those are passed over as if they were not
/// there. One that fits, from a key that was good at the signature's own
/// creation time, makes the result [`PgpOutcome::Valid`]; failing that,
/// one that names a given key and does not fit makes it
/// [`PgpOutcome::Invalid`]; otherwise [`PgpOutcome::NoKey`]. Whether the
/// key belongs to the sender is the caller's question: compare
/// [`PgpSigner::emails`] with `From`.
pub fn verify_pgp_at(content: &[u8], signature: &[u8], keys: &[PgpKey], now: u64) -> PgpOutcome {
    let parsed = signatures(signature);
    let signatures: Vec<&Signature> = parsed.iter().map(|parsed| &parsed.signature).collect();
    judge(&signatures, keys, now, &|index, key, signer| key.verifies(signer, signatures[index], content))
}

/// Decide what a set of signatures over one text says.
///
/// Inputs: the signatures, the keys that might have made them, the current
/// time in Unix seconds, and a function that says whether the signature at
/// a position is a given key's signature over the text (the caller knows
/// how the text is hashed: a detached signature and one inside an
/// encrypted message differ there). The rules are those of
/// [`verify_pgp_at`]. Returns the outcome.
pub(crate) fn judge(
    signatures: &[&Signature],
    keys: &[PgpKey],
    now: u64,
    fits: &dyn Fn(usize, &PgpKey, Signer) -> bool,
) -> PgpOutcome {
    let mut outcome = PgpOutcome::NoKey;
    for (index, signature) in signatures.iter().enumerate().take(MAX_SIGNATURES) {
        let from_the_future =
            signature.created().is_some_and(|created| u64::from(created.as_secs()) > now + MAX_CLOCK_SKEW_SECONDS);
        if !hash_accepted(signature, SignatureUse::Message) || signature_expired(signature, now) || from_the_future {
            continue;
        }
        for key in keys {
            let Some(signer) = key.signer_of(signature) else { continue };
            if !fits(index, key, signer) {
                outcome = PgpOutcome::Invalid;
                continue;
            }
            if let Some(at) = signature.created().filter(|at| key.usable_at(signer, *at)) {
                return PgpOutcome::Valid(PgpSigner {
                    emails: key.emails_at(at),
                    key_id: key.key_id(),
                    fingerprint: key.fingerprint(),
                });
            }
        }
    }
    outcome
}
