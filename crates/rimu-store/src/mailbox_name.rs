//! Mailbox names on the wire: IMAP's modified UTF-7 (RFC 3501, section 5.1.3).
//!
//! The store keeps a mailbox name exactly as the server lists it, so every
//! command can send it back unchanged. People read the decoded name
//! ([`decode_mailbox_name`]); a name someone typed is encoded before it is
//! sent ([`encode_mailbox_name`]).

/// The modified base64 alphabet: `,` in place of `/`, no padding.
const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+,";

/// Write a mailbox name in modified UTF-7.
///
/// Input: the name in Unicode. Printable ASCII stays as it is, except `&`,
/// which becomes `&-`; every other run of characters becomes `&`, its
/// UTF-16 in modified base64, and `-`. Returns the encoded name.
pub fn encode_mailbox_name(name: &str) -> String {
    let mut out = String::with_capacity(name.len());
    let mut pending: Vec<u16> = Vec::new();
    for c in name.chars() {
        if (' '..='~').contains(&c) {
            flush_utf16(&mut pending, &mut out);
            if c == '&' {
                out.push_str("&-");
            } else {
                out.push(c);
            }
        } else {
            let mut units = [0u16; 2];
            pending.extend_from_slice(c.encode_utf16(&mut units));
        }
    }
    flush_utf16(&mut pending, &mut out);
    out
}

/// Append a run of UTF-16 units as one `&...-` section and empty the run.
///
/// Inputs: the pending units and the text built so far. Does nothing for an
/// empty run.
fn flush_utf16(pending: &mut Vec<u16>, out: &mut String) {
    if pending.is_empty() {
        return;
    }
    let bytes: Vec<u8> = pending.drain(..).flat_map(u16::to_be_bytes).collect();
    out.push('&');
    for chunk in bytes.chunks(3) {
        let group = u32::from(chunk[0]) << 16
            | u32::from(chunk.get(1).copied().unwrap_or(0)) << 8
            | u32::from(chunk.get(2).copied().unwrap_or(0));
        // Three bytes give four characters, two give three, one gives two; no padding.
        for index in 0..=chunk.len() {
            out.push(char::from(ALPHABET[(group >> (18 - 6 * index) & 63) as usize]));
        }
    }
    out.push('-');
}

/// Read a mailbox name written in modified UTF-7.
///
/// Input: the name as the server lists it. `&-` is `&`, and each `&...-`
/// section is UTF-16 in modified base64. A section that is not valid (no
/// closing `-`, a character outside the alphabet, half a UTF-16 pair) is
/// kept as it is written, so a name that only looks encoded is not mangled.
/// Returns the name in Unicode.
pub fn decode_mailbox_name(wire: &str) -> String {
    let mut out = String::with_capacity(wire.len());
    let mut rest = wire;
    while let Some(start) = rest.find('&') {
        out.push_str(&rest[..start]);
        let after = &rest[start + 1..];
        let Some(end) = after.find('-') else {
            out.push_str(&rest[start..]);
            return out;
        };
        let section = &after[..end];
        if section.is_empty() {
            out.push('&');
        } else {
            match decode_section(section) {
                Some(text) => out.push_str(&text),
                None => out.push_str(&rest[start..start + end + 2]),
            }
        }
        rest = &after[end + 1..];
    }
    out.push_str(rest);
    out
}

/// Decode the inside of one `&...-` section.
///
/// Input: the modified base64 text. Returns the characters, or `None` when
/// it is not valid base64 of whole, well-formed UTF-16.
fn decode_section(section: &str) -> Option<String> {
    let mut bytes: Vec<u8> = Vec::with_capacity(section.len());
    let (mut buffer, mut bits) = (0u32, 0u32);
    for c in section.bytes() {
        let value = ALPHABET.iter().position(|&a| a == c)? as u32;
        buffer = buffer << 6 | value;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            bytes.push((buffer >> bits) as u8);
            buffer &= (1 << bits) - 1;
        }
    }
    // Left-over bits are padding and must be zero; UTF-16 comes in pairs of bytes.
    if buffer != 0 || !bytes.len().is_multiple_of(2) || bytes.is_empty() {
        return None;
    }
    let units: Vec<u16> = bytes.chunks(2).map(|pair| u16::from_be_bytes([pair[0], pair[1]])).collect();
    String::from_utf16(&units).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Names with their wire form, among them the examples of RFC 3501.
    const PAIRS: [(&str, &str); 7] = [
        ("Clients/Acme", "Clients/Acme"),
        ("R&D", "R&-D"),
        ("~peter/mail/台北/日本語", "~peter/mail/&U,BTFw-/&ZeVnLIqe-"),
        ("Entwürfe", "Entw&APw-rfe"),
        ("Счета", "&BCEERwQ1BEIEMA-"),
        ("😀", "&2D3eAA-"),
        ("Café ☕ 😀 2026", "Caf&AOk- &JhU- &2D3eAA- 2026"),
    ];

    #[test]
    fn names_are_written_in_modified_utf7() {
        for (name, wire) in PAIRS {
            assert_eq!(encode_mailbox_name(name), wire);
        }
    }

    #[test]
    fn names_are_read_back_from_modified_utf7() {
        for (name, wire) in PAIRS {
            assert_eq!(decode_mailbox_name(wire), name);
        }
        assert_eq!(decode_mailbox_name(""), "");
        assert_eq!(decode_mailbox_name("[Gmail]/&BB4EQgQ,BEAEMAQyBDsENQQ9BD0ESwQ1-"), "[Gmail]/Отправленные");
    }

    #[test]
    fn text_that_only_looks_encoded_is_kept() {
        for odd in ["Tom & Jerry", "a&b", "&!!!-", "&AA-", "&2D0-", "&BCE"] {
            assert_eq!(decode_mailbox_name(odd), odd);
        }
    }
}
