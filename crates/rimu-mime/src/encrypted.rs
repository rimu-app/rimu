//! Finding the encrypted body of an encrypted message (RFC 3156 for
//! OpenPGP, RFC 8551 for S/MIME).
//!
//! This module only takes a message apart: it hands out the encrypted
//! bytes. Opening them is `rimu-crypto`'s job. Only a message whose top
//! part is the encrypted one counts. An encrypted part somewhere inside a
//! message is left alone: putting decrypted text next to text an attacker
//! chose is how the EFAIL attacks read mail, so Rimu never does it.

use mail_parser::MessageParser;

use crate::header_fields::header_values;

/// The encrypted body of a message, taken out of it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EncryptedMessage {
    /// PGP/MIME (`multipart/encrypted;
    /// protocol="application/pgp-encrypted"`).
    Pgp {
        /// The second part's decoded body: an OpenPGP message, armored or
        /// binary.
        data: Vec<u8>,
    },
    /// S/MIME (`application/pkcs7-mime`).
    Smime {
        /// The DER CMS object.
        cms: Vec<u8>,
        /// Whether the content type says this is encrypted data
        /// (`smime-type=enveloped-data` or `authEnveloped-data`). False
        /// when it names no `smime-type` at all, as old programs send:
        /// then only the CMS object itself tells whether it is encrypted.
        declared: bool,
    },
}

/// What a message's first `Content-Type` field says about encryption.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Declared {
    /// PGP/MIME.
    Pgp,
    /// S/MIME that says it is encrypted.
    Smime,
    /// S/MIME that does not say what it is.
    SmimeUnnamed,
}

/// Read the first `Content-Type` field for signs of encryption.
///
/// Input: the raw message; only its header block is read. Returns what
/// the field declares, or `None` for any other kind of message (signed
/// S/MIME included).
fn declared(raw: &[u8]) -> Option<Declared> {
    let value = header_values(raw, "Content-Type").into_iter().next()?.to_ascii_lowercase();
    let compact: String = value.chars().filter(|c| !c.is_ascii_whitespace() && *c != '"').collect();
    if compact.starts_with("multipart/encrypted") {
        return compact.contains(";protocol=application/pgp-encrypted").then_some(Declared::Pgp);
    }
    if !(compact.starts_with("application/pkcs7-mime") || compact.starts_with("application/x-pkcs7-mime")) {
        return None;
    }
    if compact.contains(";smime-type=enveloped-data") || compact.contains(";smime-type=authenveloped-data") {
        Some(Declared::Smime)
    } else if compact.contains(";smime-type=") {
        // Signed data, a certificate bundle, compressed data: not encrypted.
        None
    } else {
        Some(Declared::SmimeUnnamed)
    }
}

/// Whether a message's top part says it is encrypted, judged from the
/// header block alone.
///
/// Input: the raw message. Returns true for PGP/MIME and for S/MIME whose
/// content type names encrypted data. S/MIME that names no `smime-type`
/// gives false here; [`encrypted_message`] hands its CMS object out for a
/// closer look. Cheap enough to ask of every message: the body is not
/// read.
pub fn is_encrypted(raw: &[u8]) -> bool {
    match declared(raw) {
        Some(Declared::Pgp | Declared::Smime) => true,
        Some(Declared::SmimeUnnamed) | None => false,
    }
}

/// Whether a message may be encrypted, judged from the header block alone.
///
/// Input: the raw message, or a start of it that holds its header block.
/// Returns false only when the message surely is not encrypted: true for what
/// [`is_encrypted`] says it of, and for S/MIME that names no `smime-type`.
pub fn may_be_encrypted(raw: &[u8]) -> bool {
    declared(raw).is_some()
}

/// Take the encrypted body out of an encrypted message.
///
/// Input: the raw message. A `multipart/encrypted` top part for OpenPGP
/// with exactly two parts gives [`EncryptedMessage::Pgp`] with the second
/// part's body; an `application/pkcs7-mime` top part that is not declared
/// to be something else gives [`EncryptedMessage::Smime`]. Returns `None`
/// for any other message, for an encrypted part that is not the top part,
/// and for input that is not a message.
pub fn encrypted_message(raw: &[u8]) -> Option<EncryptedMessage> {
    let declared = declared(raw)?;
    let msg = MessageParser::new().parse(raw)?;
    let root = msg.root_part();
    match declared {
        Declared::Pgp => {
            if !root.is_content_type("multipart", "encrypted") {
                return None;
            }
            let mut children = root.children();
            let (Some(_version), Some(data), None) = (children.next(), children.next(), children.next()) else {
                return None;
            };
            Some(EncryptedMessage::Pgp { data: data.decoded().into_owned() })
        }
        Declared::Smime => Some(EncryptedMessage::Smime { cms: root.decoded().into_owned(), declared: true }),
        Declared::SmimeUnnamed => Some(EncryptedMessage::Smime { cms: root.decoded().into_owned(), declared: false }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A PGP/MIME message with the given parts after the header.
    fn pgp_mime(parts: &str) -> Vec<u8> {
        format!(
            "From: a@b.example\r\nSubject: ...\r\nContent-Type: multipart/encrypted;\r\n \
             protocol=\"application/pgp-encrypted\"; boundary=\"b\"\r\n\r\n{parts}--b--\r\n"
        )
        .into_bytes()
    }

    const VERSION: &str = "--b\r\nContent-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n";
    const DATA: &str = "--b\r\nContent-Type: application/octet-stream\r\n\r\n-----BEGIN PGP MESSAGE-----\r\n";

    #[test]
    fn pgp_mime_hands_out_the_second_part() {
        let raw = pgp_mime(&format!("{VERSION}{DATA}"));
        assert!(is_encrypted(&raw));
        let Some(EncryptedMessage::Pgp { data }) = encrypted_message(&raw) else { panic!("not PGP/MIME") };
        assert_eq!(String::from_utf8(data).unwrap().trim(), "-----BEGIN PGP MESSAGE-----");
    }

    #[test]
    fn pgp_mime_needs_exactly_its_two_parts() {
        assert_eq!(encrypted_message(&pgp_mime(VERSION)), None);
        assert_eq!(encrypted_message(&pgp_mime(&format!("{VERSION}{DATA}{DATA}"))), None);
        // Another protocol is not ours to open.
        let other = String::from_utf8(pgp_mime(&format!("{VERSION}{DATA}"))).unwrap().replace("pgp-encrypted\";", "x\";");
        assert!(!is_encrypted(other.as_bytes()));
        assert_eq!(encrypted_message(other.as_bytes()), None);
    }

    #[test]
    fn smime_is_told_by_its_type() {
        let message = |content_type: &str| {
            format!("From: a@b.example\r\nContent-Type: {content_type}\r\nContent-Transfer-Encoding: base64\r\n\r\nAQID\r\n")
                .into_bytes()
        };
        for declared in [
            "application/pkcs7-mime; smime-type=enveloped-data; name=\"smime.p7m\"",
            "application/x-pkcs7-mime;\r\n name=smime.p7m; smime-type=\"enveloped-data\"",
            "Application/PKCS7-MIME; smime-type=authEnveloped-data",
        ] {
            let raw = message(declared);
            assert!(is_encrypted(&raw), "{declared}");
            assert_eq!(encrypted_message(&raw), Some(EncryptedMessage::Smime { cms: vec![1, 2, 3], declared: true }));
        }
        let unnamed = message("application/pkcs7-mime; name=smime.p7m");
        assert!(!is_encrypted(&unnamed));
        assert_eq!(encrypted_message(&unnamed), Some(EncryptedMessage::Smime { cms: vec![1, 2, 3], declared: false }));
        for other in ["application/pkcs7-mime; smime-type=signed-data", "application/pkcs7-mime; smime-type=certs-only"] {
            assert!(!is_encrypted(&message(other)));
            assert_eq!(encrypted_message(&message(other)), None);
        }
    }

    #[test]
    fn an_encrypted_part_inside_a_message_does_not_count() {
        let raw = format!(
            "From: a@b.example\r\nContent-Type: multipart/mixed; boundary=\"o\"\r\n\r\n--o\r\nContent-Type: text/plain\r\n\r\n\
             Look:\r\n--o\r\nContent-Type: multipart/encrypted; protocol=\"application/pgp-encrypted\"; boundary=\"b\"\r\n\r\n\
             {VERSION}{DATA}--b--\r\n--o--\r\n"
        );
        assert!(!is_encrypted(raw.as_bytes()));
        assert_eq!(encrypted_message(raw.as_bytes()), None);
        assert_eq!(encrypted_message(b"From: a@b.example\r\n\r\nplain\r\n"), None);
        assert_eq!(encrypted_message(b""), None);
    }
}
