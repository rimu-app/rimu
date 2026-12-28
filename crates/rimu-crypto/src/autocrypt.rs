//! Reading the key out of an `Autocrypt` header field (Autocrypt Level 1).
//!
//! A sender's mail program puts the sender's public key into every message
//! it sends. Nothing proves the key belongs to the sender: the field is
//! outside any signature. The caller decides what a key learned this way is
//! worth and tells the reader where it came from.

use base64::Engine;

use crate::pgp_key::PgpKey;

/// The largest `keydata` accepted, in base64 characters. Real keys are a
/// few kilobytes; this bounds the work on a hostile header.
const MAX_KEYDATA_CHARS: usize = 256 * 1024;

/// A key announced in an `Autocrypt` header field.
#[derive(Debug, Clone)]
pub struct AutocryptKey {
    /// The address the field says the key is for (`rimu_model::mailbox_as_kept`).
    pub addr: String,
    /// The key.
    pub key: PgpKey,
}

/// Read a message's `Autocrypt` header.
///
/// Inputs: the unfolded values of the message's `Autocrypt` fields and the
/// message's `From` address. As the specification asks, the header counts
/// only when there is exactly one field, its `addr` is the `From` address
/// (compared as mailboxes), it has no attribute Rimu does not know other
/// than ones starting with `_`, and its `keydata` is a public key (see
/// [`PgpKey::from_bytes_unnamed`]). The key may name nobody, when its owner
/// has revoked every address in it: that is news of a key already known,
/// and the caller must not learn such a key afresh. Returns the key, or
/// `None`.
pub fn autocrypt_key(values: &[String], from: &str) -> Option<AutocryptKey> {
    let [value] = values else { return None };
    let mut addr: Option<String> = None;
    let mut keydata: Option<&str> = None;
    for attribute in value.split(';') {
        let attribute = attribute.trim();
        if attribute.is_empty() {
            continue;
        }
        let (name, content) = attribute.split_once('=')?;
        let name = name.trim().to_ascii_lowercase();
        match name.as_str() {
            "addr" => addr = Some(rimu_model::mailbox_as_kept(content)),
            "keydata" => keydata = Some(content),
            "prefer-encrypt" => {}
            // An attribute Rimu does not know: ignorable when its name
            // starts with an underscore, otherwise the header is void.
            other if other.starts_with('_') => {}
            _ => return None,
        }
    }
    let addr = addr?;
    if !rimu_model::same_mailbox(&addr, from) {
        return None;
    }
    let keydata = keydata?;
    if keydata.len() > MAX_KEYDATA_CHARS {
        return None;
    }
    let compact: String = keydata.chars().filter(|c| !c.is_ascii_whitespace()).collect();
    let bytes = base64::engine::general_purpose::STANDARD.decode(compact).ok()?;
    Some(AutocryptKey { addr, key: PgpKey::from_bytes_unnamed(&bytes)? })
}
