//! Reading the key out of an `Autocrypt` header field (Autocrypt Level 1),
//! and writing that field for the user's own mail.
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

/// The most bytes a written field may have, its name and folding included:
/// readers ignore a longer one (Autocrypt Level 1).
const MAX_FIELD_BYTES: usize = 10 * 1024;

/// The longest line of base64 written, so no line passes 78 characters.
const KEYDATA_LINE_CHARS: usize = 76;

/// Write the `Autocrypt` header field that carries a key with a message.
///
/// Inputs: the user's key, the message's `From` address, and the moment as
/// Unix seconds. The key goes out in its smallest useful form, naming that
/// address alone (see [`PgpKey::minimal_for`]). The field states no wish
/// that others encrypt to the user unasked (`prefer-encrypt`). Returns the
/// whole field, folded, ending in CRLF; `None` when the key has no such
/// form for the address, the address is outside ASCII (a header field
/// cannot carry it everywhere) or could not be read back out of the field,
/// or the field would be longer than readers accept.
pub fn autocrypt_field(key: &PgpKey, from: &str, at: u32) -> Option<String> {
    let addr = from.trim();
    if !addr.is_ascii() || addr.contains(';') || addr.chars().any(|c| c.is_ascii_whitespace() || c.is_ascii_control()) {
        return None;
    }
    let minimal = key.minimal_for(&rimu_model::mailbox_key(addr), at)?;
    let keydata = base64::engine::general_purpose::STANDARD.encode(minimal);
    let mut field = format!("Autocrypt: addr={addr};\r\n keydata=");
    for line in keydata.as_bytes().chunks(KEYDATA_LINE_CHARS) {
        field.push_str("\r\n ");
        field.extend(line.iter().map(|&byte| char::from(byte)));
    }
    field.push_str("\r\n");
    (field.len() <= MAX_FIELD_BYTES).then_some(field)
}

#[cfg(test)]
mod tests {
    use std::time::{SystemTime, UNIX_EPOCH};

    use super::*;
    use crate::pgp_secret::PgpSecretKey;

    #[test]
    fn a_written_field_is_read_back() {
        let key = PgpSecretKey::generate("Gleb V.", "gleb@work.example").unwrap();
        let now = u32::try_from(SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()).unwrap();
        let field = autocrypt_field(key.public_key(), "Gleb@Work.Example", now).unwrap();
        assert!(field.lines().all(|line| line.len() <= 78), "{field}");
        assert!(field.ends_with("\r\n") && !field.contains("\r\n\r\n"));
        let value = field.strip_prefix("Autocrypt: ").unwrap().replace("\r\n", "");
        let read = autocrypt_key(&[value], "gleb@work.example").unwrap();
        assert_eq!(read.key.fingerprint(), key.public_key().fingerprint());
        assert!(read.key.can_encrypt_at(now));

        for other in ["else@work.example", "a;b@work.example", "gleb@work.example\r\nBcc: x@y.example"] {
            assert_eq!(autocrypt_field(key.public_key(), other, now), None, "{other}");
        }
    }

    /// The current time in Unix seconds.
    fn now() -> u32 {
        u32::try_from(SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()).unwrap()
    }

    #[test]
    fn an_address_with_an_equals_sign_is_read_back() {
        let from = "team=blue@work.example";
        let key = PgpSecretKey::generate("", from).unwrap();
        let field = autocrypt_field(key.public_key(), from, now()).unwrap();
        let value = field.strip_prefix("Autocrypt: ").unwrap().replace("\r\n", "");
        let read = autocrypt_key(&[value], from).unwrap();
        assert_eq!((read.addr.as_str(), read.key.fingerprint()), (from, key.public_key().fingerprint()));
    }

    #[test]
    fn a_field_over_ten_kilobytes_is_not_written() {
        let field = |name: usize| {
            let key = PgpSecretKey::generate(&"B".repeat(name), "bo@studio.example").unwrap();
            autocrypt_field(key.public_key(), "bo@studio.example", now())
        };
        let written = field(6_000).unwrap();
        // Three bytes of the key make four characters, and every 76 of those a line of 79 bytes.
        let room = MAX_FIELD_BYTES - written.len();
        let fits = 6_000 + room * 76 / 79 * 3 / 4 - 8;
        let longest = field(fits).unwrap();
        assert!((MAX_FIELD_BYTES - 32..=MAX_FIELD_BYTES).contains(&longest.len()), "{}", longest.len());
        assert_eq!(field(fits + 32), None);
        assert_eq!(field(7_200), None);
    }
}
