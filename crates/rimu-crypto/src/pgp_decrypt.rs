//! Opening an encrypted OpenPGP message (the second part of a PGP/MIME
//! `multipart/encrypted`, RFC 3156) with one of the user's keys.
//!
//! What comes out is released only after the message's integrity check has
//! passed. rPGP reads a message in the standard format (SEIPD) to its end
//! and checks its modification detection code before it hands out a byte;
//! GnuPG's OCB format authenticates every chunk. The 1990s format without
//! any integrity check is refused: an attacker can rewrite such a message
//! so that the decrypted text carries its own content to them (EFAIL).

use std::io::{Cursor, Read};

use pgp::composed::{DecryptionOptions, Esk, InnerRingResult, Message, TheRing};
use pgp::packet::Signature;
use pgp::types::{KeyDetails, Password};

use crate::pgp_key::{runs_out_at, PgpKey};
use crate::pgp_secret::PgpSecretKey;
use crate::pgp_verify::{issuers, judge, PgpOutcome, PgpUnchecked};

/// The largest encrypted part read, in bytes.
const MAX_ENCRYPTED_BYTES: usize = 64 * 1024 * 1024;

/// The most decrypted (and decompressed) text accepted, in bytes. A
/// message can be compressed inside its encryption; this bounds what a
/// small hostile message can expand to.
const MAX_PLAIN_BYTES: u64 = 256 * 1024 * 1024;

/// An encrypted message, opened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PgpOpened {
    /// The text inside: for PGP/MIME a MIME entity with its own header.
    pub content: Vec<u8>,
    /// The key id of the user's key that opened it (its primary key's):
    /// 16 upper-case hex characters.
    pub key_id: String,
    /// What the signature inside the encryption says, when the message was
    /// signed and encrypted in one go; `None` when there is no signature
    /// there (the text may still be a signed part of its own).
    pub signature: Option<PgpOutcome>,
    /// The Unix second the first of the signatures inside runs out at,
    /// for a caller that keeps the outcome for a while; `None` when none
    /// of them carries an expiry (or there is no signature).
    pub signature_expires: Option<u64>,
}

/// What opening an encrypted OpenPGP message came to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PgpDecryption {
    /// One of the keys opened it and its integrity check passed.
    Opened(PgpOpened),
    /// It is not encrypted to any of the keys given.
    NoKey,
    /// It is encrypted to one of the keys and does not open, fails its
    /// integrity check, has none, or is not an encrypted OpenPGP message
    /// at all. Nothing of it is handed out.
    Damaged,
}

/// Parse an OpenPGP message.
///
/// Input: the bytes, ASCII-armored or binary. Returns the message, or
/// `None` when they are neither.
fn parse(data: &[u8]) -> Option<Message<'_>> {
    let armored = data.trim_ascii_start().starts_with(b"-----BEGIN PGP");
    if armored {
        Message::from_armor(Cursor::new(data)).ok().map(|(message, _)| message)
    } else {
        Message::from_bytes(Cursor::new(data)).ok()
    }
}

/// Whether a message is encrypted to a key.
///
/// Inputs: the message's session key packets and one of the user's keys. A
/// packet names its recipient by key id or fingerprint, or hides it (a
/// "wildcard"); a hidden recipient may be anyone, so it counts. Returns
/// true when a packet names the primary key or a subkey, or hides whom it
/// is for.
fn addressed_to(esk: &[Esk], key: &PgpSecretKey) -> bool {
    let ids: Vec<_> = std::iter::once(key.key.primary_key.legacy_key_id())
        .chain(key.key.secret_subkeys.iter().map(|sub| sub.key.legacy_key_id()))
        .collect();
    let fingerprints: Vec<_> = std::iter::once(key.key.primary_key.fingerprint())
        .chain(key.key.secret_subkeys.iter().map(|sub| sub.key.fingerprint()))
        .collect();
    esk.iter().any(|packet| match packet {
        Esk::PublicKeyEncryptedSessionKey(packet) => {
            let by_id = packet.id().is_ok_and(|id| id.is_wildcard() || ids.contains(id));
            let by_fingerprint =
                packet.fingerprint().ok().flatten().is_some_and(|fingerprint| fingerprints.contains(fingerprint));
            by_id || by_fingerprint
        }
        // A passphrase-encrypted session key is for whoever knows the passphrase.
        Esk::SymKeyEncryptedSessionKey(_) => false,
    })
}

/// Open an encrypted OpenPGP message.
///
/// Inputs: the encrypted bytes (armored or binary), the user's keys, a
/// function that finds the public keys with given key ids (as
/// [`crate::pgp_signature_issuers`] returns them; asked only when the
/// message carries a signature inside), and the current time in Unix
/// seconds. Returns [`PgpDecryption::NoKey`] when the message is not
/// encrypted to any of the keys, [`PgpDecryption::Damaged`] when it should
/// open and does not, and otherwise the text with what the signature
/// inside says (see [`crate::verify_pgp_at`] for the rules).
pub fn decrypt_pgp(
    data: &[u8],
    keys: &[PgpSecretKey],
    signer_keys: &dyn Fn(&[String]) -> Vec<PgpKey>,
    now: u64,
) -> PgpDecryption {
    if data.len() > MAX_ENCRYPTED_BYTES {
        return PgpDecryption::Damaged;
    }
    let Some(message) = parse(data) else { return PgpDecryption::Damaged };
    let Message::Encrypted { esk, .. } = &message else { return PgpDecryption::Damaged };
    let Some(position) = keys.iter().position(|key| addressed_to(esk, key)) else {
        return PgpDecryption::NoKey;
    };
    let no_passphrase = Password::empty();
    let ring = TheRing {
        secret_keys: keys.iter().map(|key| &key.key).collect(),
        key_passwords: keys.iter().map(|_| &no_passphrase).collect(),
        decrypt_options: DecryptionOptions::new().enable_gnupg_aead(),
        ..Default::default()
    };
    let Ok((decrypted, result)) = message.decrypt_the_ring(ring, true) else { return PgpDecryption::Damaged };
    let opener = result
        .secret_keys
        .iter()
        .position(|outcome| match outcome {
            InnerRingResult::Ok => true,
            InnerRingResult::Unchecked
            | InnerRingResult::NoMatch
            | InnerRingResult::InvalidPassword
            | InnerRingResult::InconsistentSessionKey
            | InnerRingResult::Invalid => false,
        })
        .unwrap_or(position);
    let mut inner = decrypted;
    if inner.is_compressed() {
        let Ok(decompressed) = inner.decompress() else { return PgpDecryption::Damaged };
        inner = decompressed;
    }
    if inner.is_encrypted() || inner.is_compressed() {
        // Encryption inside encryption, or compression inside compression:
        // nothing a mail program writes.
        return PgpDecryption::Damaged;
    }
    let mut content = Vec::new();
    match (&mut inner).take(MAX_PLAIN_BYTES + 1).read_to_end(&mut content) {
        Ok(read) if read as u64 <= MAX_PLAIN_BYTES => {}
        Ok(_) | Err(_) => return PgpDecryption::Damaged,
    }
    let (signature, signature_expires) = inner_signature(&inner, signer_keys, now);
    PgpDecryption::Opened(PgpOpened {
        content,
        key_id: keys[opener].public_key().key_id(),
        signature,
        signature_expires,
    })
}

/// What the signatures inside a decrypted message say.
///
/// Inputs: the message, read to its end; the key lookup and the time, as
/// [`decrypt_pgp`] takes them. Returns `None` for a message that is not
/// signed, otherwise the outcome; and with it the Unix second the first
/// of the signatures runs out at, if any of them does.
fn inner_signature(
    message: &Message<'_>,
    signer_keys: &dyn Fn(&[String]) -> Vec<PgpKey>,
    now: u64,
) -> (Option<PgpOutcome>, Option<u64>) {
    let Message::Signed { reader, .. } = message else { return (None, None) };
    let Ok(count) = reader.num_signatures() else { return (None, None) };
    let signatures: Vec<&Signature> = (0..count).filter_map(|index| reader.signature(index).ok().flatten()).collect();
    if signatures.len() != count {
        // A signature that cannot be read is no signature to report on.
        return (Some(PgpOutcome::NotChecked(PgpUnchecked::Unreadable)), None);
    }
    let expires = signatures.iter().filter_map(|signature| runs_out_at(signature)).min();
    let keys = signer_keys(&issuers(signatures.iter().copied()));
    let outcome = judge(&signatures, &keys, now, &|index, key, signer| key.verifies_inside(signer, message, index));
    (Some(outcome), expires)
}
