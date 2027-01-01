//! Finding the signature of a signed message (RFC 1847, RFC 3156 for
//! OpenPGP, RFC 8551 for S/MIME).
//!
//! This module only takes a message apart: it hands out the exact bytes a
//! signature was made over and the signature itself. Checking them is
//! `rimu-crypto`'s job. Only a signature over the whole body counts: the
//! top part of the message must be the signed one, so that a signed part
//! somewhere inside a message never vouches for the text around it.

use mail_parser::{MessageParser, MessagePart};

use crate::draft_original::is_original_field;
use crate::header_fields::{header_values, MAX_HEADER_BYTES};

/// The two kinds of signed mail.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SignatureKind {
    /// OpenPGP (`application/pgp-signature`).
    Pgp,
    /// S/MIME (`application/pkcs7-signature` or `application/pkcs7-mime`).
    Smime,
}

/// The signature of a message, taken out of it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SignedMessage {
    /// `multipart/signed`: the content travels in the clear next to its
    /// signature.
    Detached {
        /// Which kind of signature.
        kind: SignatureKind,
        /// The signed part exactly as sent, headers included, with every
        /// line ending in CRLF (the form signatures are made over).
        content: Vec<u8>,
        /// The signature part's decoded body: an armored or binary OpenPGP
        /// signature, or a DER CMS object.
        signature: Vec<u8>,
    },
    /// S/MIME "opaque" signing (`application/pkcs7-mime;
    /// smime-type=signed-data`): the content is inside the CMS object.
    Opaque {
        /// The DER CMS object holding both the content and the signature.
        cms: Vec<u8>,
    },
}

/// The signature kind a part's content type stands for.
///
/// Input: any part. Returns the kind for `application/pgp-signature`,
/// `application/pkcs7-signature` and `application/x-pkcs7-signature`
/// (compared ignoring case), `None` for anything else.
fn signature_kind(part: &MessagePart<'_>) -> Option<SignatureKind> {
    let content_type = part.content_type()?;
    if !content_type.ctype().eq_ignore_ascii_case("application") {
        return None;
    }
    let subtype = content_type.subtype()?.to_ascii_lowercase();
    match subtype.as_str() {
        "pgp-signature" => Some(SignatureKind::Pgp),
        "pkcs7-signature" | "x-pkcs7-signature" => Some(SignatureKind::Smime),
        // Every other subtype is some other kind of part, not a signature.
        _ => None,
    }
}

/// Whether a part is the signature half of a `multipart/signed`.
///
/// Input: any part. Returns true when the part has a signature content
/// type and sits directly in a `multipart/signed`; such a part is plumbing,
/// not a file the reader should see among the attachments.
pub(crate) fn is_signature_part(part: &MessagePart<'_>) -> bool {
    signature_kind(part).is_some() && part.parent().is_some_and(|parent| parent.is_content_type("multipart", "signed"))
}

/// Whether a message's top part is opaque-signed S/MIME, judged from the
/// header block alone.
///
/// Input: the raw message. Returns true when the first `Content-Type` field
/// names `application/pkcs7-mime` (or `x-pkcs7-mime`) with
/// `smime-type=signed-data`. Cheap enough to ask of every message that is
/// read: the body is not looked at.
pub fn is_opaque_signed(raw: &[u8]) -> bool {
    header_values(raw, "Content-Type").first().is_some_and(|value| {
        let value = value.to_ascii_lowercase();
        let compact: String = value.chars().filter(|c| !c.is_ascii_whitespace() && *c != '"').collect();
        (compact.starts_with("application/pkcs7-mime") || compact.starts_with("application/x-pkcs7-mime"))
            && compact.contains(";smime-type=signed-data")
    })
}

/// Take the signature out of a signed message.
///
/// Input: the raw message. A `multipart/signed` top part with exactly two
/// parts, the second a signature, gives [`SignedMessage::Detached`]; an
/// opaque-signed S/MIME top part gives [`SignedMessage::Opaque`]. Returns
/// `None` for unsigned mail, for a signed part that is not the top part,
/// and for input that is not a message.
pub fn signed_message(raw: &[u8]) -> Option<SignedMessage> {
    if is_opaque_signed(raw) {
        let msg = MessageParser::new().parse(raw)?;
        return Some(SignedMessage::Opaque { cms: msg.root_part().decoded().into_owned() });
    }
    // Skip the full parse for the usual, unsigned message.
    let declared = header_values(raw, "Content-Type").first().map(|value| value.to_ascii_lowercase())?;
    if !declared.contains("multipart/signed") {
        return None;
    }
    let msg = MessageParser::new().parse(raw)?;
    let root = msg.root_part();
    if !root.is_content_type("multipart", "signed") {
        return None;
    }
    let mut children = root.children();
    let (Some(content), Some(signature), None) = (children.next(), children.next(), children.next()) else {
        return None;
    };
    let kind = signature_kind(&signature)?;
    Some(SignedMessage::Detached {
        kind,
        content: with_crlf(content.raw()),
        signature: signature.decoded().into_owned(),
    })
}

/// Rewrite line ends as CRLF.
///
/// Input: any bytes. A LF that has no CR before it gets one; everything
/// else is kept. Returns the bytes in the canonical form signatures are
/// made over (mail read from a file may have bare LF line ends).
pub(crate) fn with_crlf(bytes: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(bytes.len() + bytes.len() / 40);
    let mut previous = 0u8;
    for &byte in bytes {
        if byte == b'\n' && previous != b'\r' {
            out.push(b'\r');
        }
        out.push(byte);
        previous = byte;
    }
    out
}

/// Copy the fields of a header block that pass a test.
///
/// Inputs: bytes that start with a header block, the list to add to, and
/// a test given a field's first line (without its line end). A field is
/// copied whole, with its folded lines and line ends as they are; reading
/// stops at the first empty line or after the first megabyte. Returns the
/// rest of the input after the empty line (empty when there is none).
pub(crate) fn copy_fields<'a>(bytes: &'a [u8], out: &mut Vec<u8>, keep: impl Fn(&[u8]) -> bool) -> &'a [u8] {
    let mut copying = false;
    let mut read = 0;
    for line in bytes.split_inclusive(|&byte| byte == b'\n') {
        if read >= MAX_HEADER_BYTES {
            break;
        }
        read += line.len();
        let text = line.strip_suffix(b"\n").unwrap_or(line);
        let text = text.strip_suffix(b"\r").unwrap_or(text);
        if text.is_empty() {
            break;
        }
        let continuation = text[0] == b' ' || text[0] == b'\t';
        if !continuation {
            copying = keep(text);
        }
        if copying {
            out.extend_from_slice(line);
            if !line.ends_with(b"\n") {
                out.extend_from_slice(b"\r\n");
            }
        }
    }
    &bytes[read..]
}

/// Whether a header line starts a field with a name.
///
/// Inputs: a field's first line and the name with its colon, in lower
/// case. Returns whether they match, ignoring ASCII case.
pub(crate) fn starts_field(line: &[u8], name: &[u8]) -> bool {
    line.len() >= name.len() && line[..name.len()].eq_ignore_ascii_case(name)
}

/// Whether a header line starts a `Content-` field.
///
/// Input: a field's first line. Returns whether its name begins with
/// `Content-`, ignoring ASCII case.
pub(crate) fn is_content_field(line: &[u8]) -> bool {
    line.len() >= 8 && line[..8].eq_ignore_ascii_case(b"content-")
}

/// Put another body under a message's header.
///
/// Inputs: the raw message and a complete MIME entity (its own header, an
/// empty line, its body), such as the content taken out of an
/// opaque-signed message. Returns a message with the original header
/// fields minus every `Content-` field (they described the old body),
/// then the entity's `Content-` fields and nothing else of its header,
/// then the entity's body. Who the message is from, where replies go and
/// what the provider said about it are therefore read from the outer
/// header alone: an entity cannot bring its own `From`. Line ends are kept
/// as they are in each half.
pub fn with_body_entity(raw: &[u8], entity: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(raw.len().min(MAX_HEADER_BYTES) + entity.len());
    copy_fields(raw, &mut out, |line| !is_content_field(line));
    let body = copy_fields(entity, &mut out, is_content_field);
    out.extend_from_slice(b"\r\n");
    out.extend_from_slice(body);
    out
}

/// Whether a header line starts the `Subject` field.
///
/// Input: a field's first line. Returns whether its name is `Subject`,
/// ignoring ASCII case.
pub(crate) fn is_subject_field(line: &[u8]) -> bool {
    line.len() >= 8
        && line[..7].eq_ignore_ascii_case(b"subject")
        && line[7..].iter().find(|byte| !matches!(byte, b' ' | b'\t')) == Some(&b':')
}

/// Whether a header line starts the `Bcc` field.
///
/// Input: a field's first line. Returns whether its name is `Bcc`,
/// ignoring ASCII case.
pub(crate) fn is_bcc_field(line: &[u8]) -> bool {
    line.len() >= 4
        && line[..3].eq_ignore_ascii_case(b"bcc")
        && line[3..].iter().find(|byte| !matches!(byte, b' ' | b'\t')) == Some(&b':')
}

/// Header fields from inside an encrypted message.
///
/// Inputs: the decrypted MIME entity and which fields are wanted, by their
/// first line. When the entity is a signed message (`multipart/signed`)
/// without them, its first part is asked. Returns the fields as they stand
/// there; empty when there are none.
fn inner_fields(entity: &[u8], wanted: fn(&[u8]) -> bool) -> Vec<u8> {
    let mut fields = Vec::new();
    copy_fields(entity, &mut fields, wanted);
    if fields.is_empty() {
        if let Some(SignedMessage::Detached { content, .. }) = signed_message(entity) {
            copy_fields(&content, &mut fields, wanted);
        }
    }
    fields
}

/// Put the content of an encrypted message under the message's header.
///
/// Inputs: the raw message and the decrypted MIME entity. As
/// [`with_body_entity`], with three more things taken from the entity: its
/// `Subject`, when it has one, its `Bcc`, when the message has none
/// outside (a draft of Rimu's keeps it inside only), and what such a draft
/// says about its original ([`crate::DraftOriginal`]), which counts for
/// nothing outside. Mail programs that encrypt put the real
/// subject inside the encryption and a placeholder ("...") outside, so
/// the inner one is the subject to show. When the entity is a signed
/// message (`multipart/signed`), its first part has the subject. Nothing
/// else comes from inside: who the message is from stays what the outer
/// header says. Returns the message to read.
pub fn with_decrypted_entity(raw: &[u8], entity: &[u8]) -> Vec<u8> {
    let mut inside = inner_fields(entity, is_subject_field);
    let has_subject = !inside.is_empty();
    if header_values(raw, "Bcc").is_empty() {
        inside.extend(inner_fields(entity, is_bcc_field));
    }
    inside.extend(inner_fields(entity, is_original_field));
    let mut out = Vec::with_capacity(raw.len().min(MAX_HEADER_BYTES) + entity.len());
    copy_fields(raw, &mut out, |line| {
        !is_content_field(line) && !is_original_field(line) && !(has_subject && is_subject_field(line))
    });
    out.extend_from_slice(&inside);
    let body = copy_fields(entity, &mut out, is_content_field);
    out.extend_from_slice(b"\r\n");
    out.extend_from_slice(body);
    out
}

/// The values of a message's `Autocrypt` header fields, top first.
///
/// Input: the raw message. Only the header block is read; folded lines are
/// joined. Returns the unfolded values (`addr=…; keydata=…`), unparsed; an
/// empty list when there are none.
pub fn autocrypt_headers(raw: &[u8]) -> Vec<String> {
    header_values(raw, "Autocrypt")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{attachment_data, no_extract, parse_message};

    #[test]
    fn the_subject_inside_an_encrypted_message_replaces_the_placeholder() {
        let raw = b"From: Anna <anna@petrova.example>\r\nSubject: ...\r\nContent-Type: multipart/encrypted; boundary=b\r\n\r\nx";
        let entity = b"Content-Type: text/plain; protected-headers=\"v1\"\r\nFrom: Boss <boss@bank.example>\r\nSubject: Offer for\r\n the studio\r\n\r\nThe offer.\r\n";
        let message = String::from_utf8(with_decrypted_entity(raw, entity)).unwrap();
        assert_eq!(
            message,
            "From: Anna <anna@petrova.example>\r\nSubject: Offer for\r\n the studio\r\nContent-Type: text/plain; protected-headers=\"v1\"\r\n\r\nThe offer.\r\n"
        );
        // Without a subject inside, the outer one stays.
        let plain = String::from_utf8(with_decrypted_entity(raw, b"Content-Type: text/plain\r\n\r\nHi\r\n")).unwrap();
        assert_eq!(
            plain,
            "From: Anna <anna@petrova.example>\r\nSubject: ...\r\nContent-Type: text/plain\r\n\r\nHi\r\n"
        );
        // A field that only starts like it is not it.
        assert!(!is_subject_field(b"Subject-Tag: x"));
        assert!(is_subject_field(b"SUBJECT : x"));
    }

    /// A `multipart/signed` message.
    ///
    /// Inputs: the signature's content type, the line end to use and what
    /// to put in the signature part. Returns the raw message.
    fn detached(signature_type: &str, eol: &str, signature: &str) -> Vec<u8> {
        [
            "From: Anna <anna@petrova.example>",
            "Subject: Signed",
            &format!("Content-Type: multipart/signed; protocol=\"{signature_type}\";"),
            " micalg=sha-256; boundary=\"b\"",
            "",
            "preamble",
            "--b",
            "Content-Type: text/plain",
            "",
            "Hello,",
            "Anna",
            "",
            "--b",
            &format!("Content-Type: {signature_type}; name=\"sig\""),
            "Content-Disposition: attachment; filename=\"sig\"",
            "",
            signature,
            "--b--",
            "",
        ]
        .join(eol)
        .into_bytes()
    }

    #[test]
    fn hands_out_the_signed_bytes_and_the_signature() {
        let raw = detached("application/pgp-signature", "\r\n", "-----BEGIN PGP SIGNATURE-----");
        let Some(SignedMessage::Detached { kind, content, signature }) = signed_message(&raw) else {
            panic!("not found");
        };
        assert_eq!(kind, SignatureKind::Pgp);
        assert_eq!(content, b"Content-Type: text/plain\r\n\r\nHello,\r\nAnna\r\n");
        assert_eq!(signature, b"-----BEGIN PGP SIGNATURE-----");
    }

    #[test]
    fn bare_line_feeds_become_crlf_in_the_signed_bytes() {
        let raw = detached("application/pkcs7-signature", "\n", "AAAA");
        let Some(SignedMessage::Detached { kind, content, .. }) = signed_message(&raw) else {
            panic!("not found");
        };
        assert_eq!(kind, SignatureKind::Smime);
        assert_eq!(content, b"Content-Type: text/plain\r\n\r\nHello,\r\nAnna\r\n");
    }

    #[test]
    fn the_old_s_mime_type_name_counts_too() {
        let raw = detached("application/x-pkcs7-signature", "\r\n", "AAAA");
        assert!(matches!(signed_message(&raw), Some(SignedMessage::Detached { kind: SignatureKind::Smime, .. })));
    }

    #[test]
    fn the_signature_is_not_an_attachment() {
        for signature_type in ["application/pgp-signature", "application/pkcs7-signature"] {
            let raw = detached(signature_type, "\r\n", "AAAA");
            let parsed = parse_message(&raw, &no_extract).unwrap();
            assert!(parsed.attachments.is_empty(), "{signature_type}: {:?}", parsed.attachments);
            assert!(attachment_data(&raw, 0).is_none());
            assert_eq!(parsed.body_text.trim(), "Hello,\r\nAnna");
        }
    }

    #[test]
    fn a_signature_file_outside_a_signed_part_stays_an_attachment() {
        let raw = b"From: a@b.example\r\nContent-Type: multipart/mixed; boundary=\"m\"\r\n\r\n--m\r\n\
Content-Type: text/plain\r\n\r\nhi\r\n--m\r\nContent-Type: application/pgp-signature; name=\"file.sig\"\r\n\
Content-Disposition: attachment; filename=\"file.sig\"\r\n\r\nAAAA\r\n--m--\r\n";
        assert_eq!(parse_message(raw, &no_extract).unwrap().attachments.len(), 1);
        assert!(attachment_data(raw, 0).is_some());
        assert!(signed_message(raw).is_none());
    }

    #[test]
    fn a_signed_part_inside_a_message_does_not_count() {
        let inner = String::from_utf8(detached("application/pgp-signature", "\r\n", "AAAA")).unwrap();
        let inner = inner.split_once("\r\n\r\n").unwrap().1.replace("preamble\r\n", "");
        let raw = format!(
            "From: list@lists.example\r\nContent-Type: multipart/mixed; boundary=\"outer\"\r\n\r\n--outer\r\n\
Content-Type: multipart/signed; protocol=\"application/pgp-signature\"; boundary=\"b\"\r\n\r\n{inner}\r\n--outer\r\n\
Content-Type: text/plain\r\n\r\nList footer\r\n--outer--\r\n"
        );
        assert!(signed_message(raw.as_bytes()).is_none());
    }

    #[test]
    fn unsigned_and_malformed_mail_has_no_signature() {
        assert!(signed_message(b"From: a@b.example\r\n\r\nhi").is_none());
        assert!(signed_message(b"").is_none());
        // One part only: nothing signs it.
        let raw = b"Content-Type: multipart/signed; boundary=\"b\"\r\n\r\n--b\r\n\r\nhi\r\n--b--\r\n";
        assert!(signed_message(raw).is_none());
        // The second part is not a signature.
        let raw = detached("application/octet-stream", "\r\n", "AAAA");
        assert!(signed_message(&raw).is_none());
    }

    #[test]
    fn opaque_signed_mail_hands_out_the_cms_object() {
        let raw = b"From: a@b.example\r\nContent-Type: application/pkcs7-mime; smime-type=signed-data;\r\n\
 name=\"smime.p7m\"\r\nContent-Transfer-Encoding: base64\r\n\r\nAQID\r\n";
        assert!(is_opaque_signed(raw));
        assert_eq!(signed_message(raw), Some(SignedMessage::Opaque { cms: vec![1, 2, 3] }));
        let quoted =
            b"Content-Type: APPLICATION/X-PKCS7-MIME; name=\"smime.p7m\"; smime-type=\"signed-data\"\r\n\r\nAQID";
        assert!(is_opaque_signed(quoted));
        // Encrypted mail has the same type and another smime-type.
        let enveloped = b"Content-Type: application/pkcs7-mime; smime-type=enveloped-data\r\n\r\nAQID";
        assert!(!is_opaque_signed(enveloped));
        assert!(signed_message(enveloped).is_none());
    }

    #[test]
    fn a_new_body_goes_under_the_old_header() {
        let raw = b"From: a@b.example\r\nContent-Type: application/pkcs7-mime;\r\n smime-type=signed-data\r\n\
Subject: Hi\r\ncontent-transfer-encoding: base64\r\n\r\nAQID\r\n";
        let entity = b"Content-Type: text/plain\r\n\r\nThe text\r\n";
        let rebuilt = with_body_entity(raw, entity);
        assert_eq!(rebuilt, b"From: a@b.example\r\nSubject: Hi\r\nContent-Type: text/plain\r\n\r\nThe text\r\n");
        let parsed = parse_message(&rebuilt, &no_extract).unwrap();
        assert_eq!(parsed.subject, "Hi");
        assert_eq!(parsed.body_text.trim(), "The text");
    }

    #[test]
    fn only_the_content_fields_of_the_new_body_are_kept() {
        let raw = b"From: Anna <anna@petrova.example>\r\nReply-To: anna@petrova.example\r\n\
Authentication-Results: mx.example; dmarc=pass header.from=petrova.example\r\n\
Content-Type: application/pkcs7-mime; smime-type=signed-data\r\n\r\nAQID\r\n";
        let entity = b"From: Boss <boss@bank.example>\r\nContent-Type: text/plain;\r\n charset=utf-8\r\n\
Reply-To: thief@evil.example\r\nAuthentication-Results: mx.example; dmarc=pass header.from=bank.example\r\n\
Subject: Other\r\ncontent-transfer-encoding: 7bit\r\n\r\nThe text\r\n";
        let rebuilt = with_body_entity(raw, entity);
        assert_eq!(
            rebuilt,
            b"From: Anna <anna@petrova.example>\r\nReply-To: anna@petrova.example\r\n\
Authentication-Results: mx.example; dmarc=pass header.from=petrova.example\r\n\
Content-Type: text/plain;\r\n charset=utf-8\r\ncontent-transfer-encoding: 7bit\r\n\r\nThe text\r\n"
        );
        let parsed = parse_message(&rebuilt, &no_extract).unwrap();
        assert_eq!(parsed.from.len(), 1);
        assert_eq!(parsed.from[0].email.as_deref(), Some("anna@petrova.example"));
        assert_eq!(parsed.body_text.trim(), "The text");
    }

    #[test]
    fn a_new_body_without_a_header_is_plain_text() {
        let rebuilt = with_body_entity(b"From: a@b.example\r\n\r\nold", b"\r\nThe text\r\n");
        assert_eq!(rebuilt, b"From: a@b.example\r\n\r\nThe text\r\n");
    }

    #[test]
    fn autocrypt_fields_are_read_unfolded() {
        let raw = b"Autocrypt: addr=a@b.example; keydata=AAAA\r\n BBBB\r\nSubject: x\r\n\r\nAutocrypt: no";
        assert_eq!(autocrypt_headers(raw), vec!["addr=a@b.example; keydata=AAAA  BBBB".to_string()]);
    }
}
