//! Wrapping an outgoing message in a signature (RFC 1847
//! `multipart/signed`; RFC 3156 for OpenPGP, RFC 8551 for S/MIME).
//!
//! This module only moves bytes: it hands out what is to be signed and
//! puts a signature made elsewhere (`rimu-crypto`) next to it. The body
//! of the message becomes the first part exactly as it was signed; the
//! header of the message stays where it was, so who it is from and to,
//! its date and its subject are not covered by the signature (they are
//! not in either standard's plain signed mail).

use base64::Engine;

use crate::signed::{copy_fields, is_content_field, with_crlf, SignatureKind};

/// The body of a message as a MIME entity of its own: what a signature
/// over the message covers.
///
/// Input: the raw message, as `build_message` writes it. Returns its
/// `Content-` header fields, an empty line and its body, every line
/// ending in CRLF. A message without `Content-` fields gives an entity
/// with an empty header, which MIME reads as plain ASCII text.
pub fn signable_entity(raw: &[u8]) -> Vec<u8> {
    let mut entity = Vec::with_capacity(raw.len());
    let body = copy_fields(raw, &mut entity, is_content_field);
    entity.extend_from_slice(b"\r\n");
    entity.extend_from_slice(body);
    with_crlf(&entity)
}

/// A boundary line text that occurs nowhere in an entity.
///
/// Input: the entity. Returns a boundary: a fixed word and a number, the
/// first number whose boundary the entity does not contain.
fn boundary_for(entity: &[u8]) -> String {
    (0u32..)
        .map(|number| format!("rimu-signed-{number:08x}"))
        .find(|candidate| !entity.windows(candidate.len()).any(|window| window == candidate.as_bytes()))
        .unwrap_or_default()
}

/// Put a signature next to the body of a message.
///
/// Inputs: the raw message; the entity the signature was made over, as
/// [`signable_entity`] gave it for this message; the kind of signature;
/// its `micalg` name (`sha-256`, `pgp-sha256`); and the signature: a DER
/// CMS object for S/MIME (written as base64), an ASCII-armored signature
/// for OpenPGP (written as it is). Returns the message with its header
/// fields as they were except the `Content-` ones, a `multipart/signed`
/// content type, the entity byte for byte as the first part and the
/// signature as the second.
pub fn signed_multipart(raw: &[u8], entity: &[u8], kind: SignatureKind, micalg: &str, signature: &[u8]) -> Vec<u8> {
    let boundary = boundary_for(entity);
    let protocol = match kind {
        SignatureKind::Pgp => "application/pgp-signature",
        SignatureKind::Smime => "application/pkcs7-signature",
    };
    let mut out = Vec::with_capacity(raw.len() + signature.len() * 2 + 512);
    copy_fields(raw, &mut out, |line| !is_content_field(line));
    out.extend_from_slice(
        format!(
            "Content-Type: multipart/signed; protocol=\"{protocol}\";\r\n micalg={micalg}; boundary=\"{boundary}\"\r\n\r\n"
        )
        .as_bytes(),
    );
    out.extend_from_slice(format!("--{boundary}\r\n").as_bytes());
    out.extend_from_slice(entity);
    out.extend_from_slice(format!("\r\n--{boundary}\r\n").as_bytes());
    match kind {
        SignatureKind::Pgp => {
            out.extend_from_slice(
                b"Content-Type: application/pgp-signature; name=\"signature.asc\"\r\n\
                  Content-Description: OpenPGP digital signature\r\n\r\n",
            );
            let armored = with_crlf(signature);
            out.extend_from_slice(armored.strip_suffix(b"\r\n").unwrap_or(&armored));
        }
        SignatureKind::Smime => {
            out.extend_from_slice(
                b"Content-Type: application/pkcs7-signature; name=\"smime.p7s\"\r\n\
                  Content-Transfer-Encoding: base64\r\n\
                  Content-Disposition: attachment; filename=\"smime.p7s\"\r\n\r\n",
            );
            let encoded = base64::engine::general_purpose::STANDARD.encode(signature);
            let lines: Vec<&[u8]> = encoded.as_bytes().chunks(76).collect();
            out.extend_from_slice(&lines.join(&b"\r\n"[..]));
        }
    }
    out.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{no_extract, parse_message, signed_message, SignedMessage};

    const RAW: &[u8] = b"Message-ID: <1@rimu.example>\r\nFrom: Gleb <gleb@work.example>\r\nTo: anna@studio.example\r\n\
Subject: Invoice\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=\"utf-8\"\r\n\
Content-Transfer-Encoding: 7bit\r\n\r\nThe invoice looks right.\r\n";

    #[test]
    fn the_entity_is_the_content_fields_and_the_body() {
        assert_eq!(
            signable_entity(RAW),
            b"Content-Type: text/plain; charset=\"utf-8\"\r\nContent-Transfer-Encoding: 7bit\r\n\r\n\
The invoice looks right.\r\n"
        );
        // Bare line feeds become CRLF: the form signatures are made over.
        assert_eq!(
            signable_entity(b"Subject: x\nContent-Type: text/plain\n\nhi\n"),
            b"Content-Type: text/plain\r\n\r\nhi\r\n"
        );
    }

    #[test]
    fn a_signed_message_reads_back_with_the_same_content_and_signature() {
        let entity = signable_entity(RAW);
        let cms: Vec<u8> = (0..200u8).collect();
        let signed = signed_multipart(RAW, &entity, SignatureKind::Smime, "sha-256", &cms);
        match signed_message(&signed) {
            Some(SignedMessage::Detached { kind: SignatureKind::Smime, content, signature }) => {
                assert_eq!(content, entity);
                assert_eq!(signature, cms);
            }
            other => panic!("not signed: {other:?}"),
        }
        let text = String::from_utf8_lossy(&signed).into_owned();
        assert!(text.starts_with("Message-ID: <1@rimu.example>\r\nFrom: Gleb <gleb@work.example>\r\n"), "{text}");
        assert_eq!(text.matches("Content-Type: text/plain").count(), 1, "{text}");
        assert!(text.contains("micalg=sha-256"), "{text}");
        let parsed = parse_message(&signed, &no_extract).expect("a message");
        assert_eq!(parsed.subject, "Invoice");
        assert!(parsed.body_text.contains("The invoice looks right."), "{}", parsed.body_text);

        let armored = b"-----BEGIN PGP SIGNATURE-----\n\nabcd\n=efgh\n-----END PGP SIGNATURE-----\n";
        let signed = signed_multipart(RAW, &entity, SignatureKind::Pgp, "pgp-sha256", armored);
        match signed_message(&signed) {
            Some(SignedMessage::Detached { kind: SignatureKind::Pgp, content, signature }) => {
                assert_eq!(content, entity);
                assert!(String::from_utf8_lossy(&signature).contains("BEGIN PGP SIGNATURE"));
            }
            other => panic!("not signed: {other:?}"),
        }
    }

    #[test]
    fn the_boundary_does_not_occur_in_the_content() {
        let raw = b"Content-Type: text/plain\r\n\r\n--rimu-signed-00000000\r\nrimu-signed-00000001\r\n";
        let entity = signable_entity(raw);
        let signed = signed_multipart(raw, &entity, SignatureKind::Smime, "sha-256", b"x");
        assert!(String::from_utf8_lossy(&signed).contains("boundary=\"rimu-signed-00000002\""));
        assert!(matches!(signed_message(&signed), Some(SignedMessage::Detached { content, .. }) if content == entity));
    }
}
