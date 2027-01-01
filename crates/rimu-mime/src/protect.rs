//! Writing an encrypted message with its header protected (RFC 9788), and
//! the two shapes such a message has on the wire (RFC 3156 for OpenPGP,
//! RFC 8551 for S/MIME).
//!
//! What gets encrypted is the message's body together with a copy of its
//! header. The header outside keeps what mail servers need and is honest
//! about everything but the subject, which reads [`HIDDEN_SUBJECT`]: the
//! standard's baseline policy. The hidden recipients of a draft are not
//! outside at all. The fields outside are listed inside too
//! (`HP-Outer`), so a reader can tell what was visible on the way.
//!
//! A mail program that does not know the standard shows the outer subject.
//! For its reader the real one is written once more at the top of the text
//! (see [`crate::legacy_display`]).
//!
//! This module only moves bytes; encrypting them is `rimu-crypto`'s job.

use base64::Engine;

use crate::header_fields::header_values;
use crate::legacy_display::with_legacy_display;
use crate::signed::{copy_fields, is_bcc_field, is_content_field, is_subject_field, with_crlf};

/// What the subject of an encrypted message reads outside the encryption.
pub const HIDDEN_SUBJECT: &str = "[...]";

/// How many characters of base64 go on one line.
const BASE64_LINE_CHARS: usize = 76;

/// Whether a header line starts a field with a name.
///
/// Inputs: a field's first line and the name with its colon, in lower
/// case. Returns whether they match, ignoring ASCII case.
fn starts_field(line: &[u8], name: &[u8]) -> bool {
    line.len() >= name.len() && line[..name.len()].eq_ignore_ascii_case(name)
}

/// Whether a header field stays outside the encryption alone.
///
/// Input: a field's first line. Returns true for the fields that describe
/// the message's outer shape (`MIME-Version`), for `Autocrypt`, which
/// readers look for outside, and for a field that claims to be this
/// module's own (`HP-Outer`).
fn is_outside_only(line: &[u8]) -> bool {
    starts_field(line, b"mime-version:") || starts_field(line, b"autocrypt:") || starts_field(line, b"hp-outer:")
}

/// The header fields of an encrypted message outside the encryption.
///
/// Input: the raw message as it was built. Returns its header fields
/// without the `Content-` ones and `Bcc`, which only a draft has and whose
/// server has no need to know it, the subject replaced by
/// [`HIDDEN_SUBJECT`], every line ending in CRLF.
fn outer_header(raw: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    copy_fields(raw, &mut out, |line| {
        !is_content_field(line) && !is_subject_field(line) && !is_bcc_field(line) && !starts_field(line, b"hp-outer:")
    });
    out.extend_from_slice(format!("Subject: {HIDDEN_SUBJECT}\r\n").as_bytes());
    with_crlf(&out)
}

/// The part of a message that gets encrypted.
///
/// Input: the raw message as it was built (not signed, not encrypted).
/// Returns a MIME entity, every line ending in CRLF: the message's header
/// fields with the real subject, a note of each field as it stands outside
/// (`HP-Outer`), the `Content-` fields with the mark that this header is
/// the one to believe (`hp="cipher"`), and the body, with the subject once
/// more at the top of its text for programs that do not read the inner
/// header.
pub fn protected_entity(raw: &[u8]) -> Vec<u8> {
    let subject = header_values(raw, "Subject").into_iter().next().unwrap_or_default();
    let shown = if subject.is_empty() { None } else { with_legacy_display(raw) };
    let raw = shown.as_deref().unwrap_or(raw);

    let mut entity = Vec::with_capacity(raw.len() + 2048);
    copy_fields(raw, &mut entity, |line| !is_content_field(line) && !is_outside_only(line));
    let mut outside = Vec::new();
    copy_fields(&outer_header(raw), &mut outside, |line| !is_outside_only(line));
    for line in outside.split_inclusive(|&byte| byte == b'\n') {
        if !matches!(line.first(), Some(b' ' | b'\t')) {
            entity.extend_from_slice(b"HP-Outer: ");
        }
        entity.extend_from_slice(line);
    }

    let mut content = Vec::new();
    let body = copy_fields(raw, &mut content, is_content_field);
    let mut content_type = Vec::new();
    copy_fields(&content, &mut content_type, |line| starts_field(line, b"content-type:"));
    if content_type.is_empty() {
        content_type.extend_from_slice(b"Content-Type: text/plain; charset=us-ascii");
    }
    entity.extend_from_slice(content_type.trim_ascii_end());
    entity.extend_from_slice(b";\r\n hp=\"cipher\"\r\n");
    copy_fields(&content, &mut entity, |line| !starts_field(line, b"content-type:"));
    entity.extend_from_slice(b"\r\n");
    entity.extend_from_slice(body);
    with_crlf(&entity)
}

/// Put an encrypted body under a message's header, as PGP/MIME.
///
/// Inputs: the raw message as it was built, and its [`protected_entity`]
/// encrypted, ASCII-armored. Returns the message to send: the header with
/// the subject hidden over a `multipart/encrypted` body.
pub fn encrypted_pgp_message(raw: &[u8], armored: &str) -> Vec<u8> {
    // No line of the armor starts with two dashes and this word.
    const BOUNDARY: &str = "rimu-encrypted";
    let mut out = outer_header(raw);
    out.extend_from_slice(
        format!(
            "Content-Type: multipart/encrypted; protocol=\"application/pgp-encrypted\";\r\n boundary=\"{BOUNDARY}\"\r\n\r\n\
             --{BOUNDARY}\r\nContent-Type: application/pgp-encrypted\r\n\
             Content-Description: PGP/MIME version identification\r\n\r\nVersion: 1\r\n\r\n\
             --{BOUNDARY}\r\nContent-Type: application/octet-stream; name=\"encrypted.asc\"\r\n\
             Content-Description: OpenPGP encrypted message\r\n\
             Content-Disposition: inline; filename=\"encrypted.asc\"\r\n\r\n"
        )
        .as_bytes(),
    );
    out.extend_from_slice(with_crlf(armored.trim_ascii_end().as_bytes()).as_slice());
    out.extend_from_slice(format!("\r\n\r\n--{BOUNDARY}--\r\n").as_bytes());
    out
}

/// Put an encrypted body under a message's header, as S/MIME.
///
/// Inputs: the raw message as it was built, and the DER CMS object that
/// holds its [`protected_entity`], signed and encrypted. Returns the
/// message to send: the header with the subject hidden over an
/// `application/pkcs7-mime` body.
pub fn encrypted_smime_message(raw: &[u8], cms: &[u8]) -> Vec<u8> {
    let mut out = outer_header(raw);
    out.extend_from_slice(
        b"Content-Type: application/pkcs7-mime; smime-type=enveloped-data;\r\n name=\"smime.p7m\"\r\n\
          Content-Transfer-Encoding: base64\r\n\
          Content-Disposition: attachment; filename=\"smime.p7m\"\r\n\r\n",
    );
    let encoded = base64::engine::general_purpose::STANDARD.encode(cms);
    for line in encoded.as_bytes().chunks(BASE64_LINE_CHARS) {
        out.extend_from_slice(line);
        out.extend_from_slice(b"\r\n");
    }
    out
}

/// Add a field to a message's header.
///
/// Inputs: the raw message and the whole field, ending in CRLF. A field of
/// the same name that is there already goes. Returns the message with the
/// field as its last header field; everything else keeps its bytes.
pub fn with_header_field(raw: &[u8], field: &str) -> Vec<u8> {
    let name = field.split_inclusive(':').next().unwrap_or_default().to_ascii_lowercase();
    let mut out = Vec::with_capacity(raw.len() + field.len());
    let body = copy_fields(raw, &mut out, |line| !starts_field(line, name.as_bytes()));
    out.extend_from_slice(field.as_bytes());
    out.extend_from_slice(b"\r\n");
    out.extend_from_slice(body);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        build_message, encrypted_message, is_encrypted, no_extract, parse_message, signable_entity, signed_multipart,
        with_decrypted_entity, EncryptedMessage, OutgoingAttachment, OutgoingMessage, SignatureKind,
    };
    use rimu_model::Address;

    /// A message as Rimu builds one, with an HTML part and a file.
    ///
    /// Input: the subject. Returns the raw message.
    fn built(subject: &str) -> Vec<u8> {
        let person = |name: &str, email: &str| Address { name: Some(name.into()), email: Some(email.into()) };
        build_message(&OutgoingMessage {
            message_id: "1@work.example".into(),
            date: 1_798_761_600,
            from: person("Gleb", "gleb@work.example"),
            to: vec![person("Anna Petrova", "anna@petrova.example"), person("Tomás Ruiz", "tomas@ruiz.example")],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: subject.into(),
            text: "The door code is 4471.\n\nGleb".into(),
            html: Some("<p>The door code is 4471.</p><p>Gleb</p>".into()),
            in_reply_to: Some("0@petrova.example".into()),
            references: vec!["0@petrova.example".into()],
            attachments: vec![OutgoingAttachment {
                filename: "plan.txt".into(),
                mime: "text/plain".into(),
                data: b"north door".to_vec(),
                inline_cid: None,
            }],
            calendar: None,
        })
    }

    #[test]
    fn only_the_subject_is_hidden_outside_and_it_is_real_inside() {
        let raw = built("Über the offer");
        let entity = protected_entity(&raw);
        let sent = encrypted_pgp_message(&raw, "-----BEGIN PGP MESSAGE-----\n\nabcd\n-----END PGP MESSAGE-----\n");
        let outside = parse_message(&sent, &no_extract).unwrap();
        assert_eq!(outside.subject, "[...]");
        assert_eq!(outside.message_id, "1@work.example");
        assert_eq!(outside.to.len(), 2);
        assert_eq!(outside.in_reply_to, ["0@petrova.example".to_string()]);
        let text = String::from_utf8_lossy(&sent);
        assert!(!text.contains("offer") && !text.contains("4471") && !text.contains("plan.txt"), "{text}");
        assert!(is_encrypted(&sent));
        let Some(EncryptedMessage::Pgp { data }) = encrypted_message(&sent) else { panic!("not PGP/MIME") };
        assert!(data.starts_with(b"-----BEGIN PGP MESSAGE-----"));

        let inside = String::from_utf8_lossy(&entity).into_owned();
        assert!(inside.contains("\r\nHP-Outer: Subject: [...]\r\n"), "{inside}");
        assert!(inside.contains("HP-Outer: Message-ID: <1@work.example>\r\n"), "{inside}");
        assert!(inside.contains("hp=\"cipher\"") && !inside.contains("HP-Outer: MIME-Version"), "{inside}");
        assert_eq!(inside.matches('\n').count(), inside.matches("\r\n").count());

        let read = parse_message(&with_decrypted_entity(&sent, &entity), &no_extract).unwrap();
        assert_eq!(read.subject, "Über the offer");
        assert_eq!(read.attachments.len(), 1);
        assert!(read.body_text.starts_with("The door code is 4471."), "{}", read.body_text);
    }

    #[test]
    fn the_hidden_recipients_of_a_draft_are_inside_only() {
        let text = String::from_utf8(built("The offer")).unwrap();
        for bcc in ["Bcc: hidden@petrova.example", "BCC :\r\n hidden@petrova.example"] {
            let raw = text.replacen("Subject:", &format!("{bcc}\r\nSubject:"), 1).into_bytes();
            let entity = protected_entity(&raw);
            for sent in [encrypted_pgp_message(&raw, "armor"), encrypted_smime_message(&raw, b"cms")] {
                let outside = String::from_utf8_lossy(&sent).to_ascii_lowercase();
                assert!(!outside.contains("bcc") && !outside.contains("hidden@"), "{outside}");
                let read = parse_message(&with_decrypted_entity(&sent, &entity), &no_extract).unwrap();
                assert_eq!(read.bcc.len(), 1, "{bcc}");
                assert_eq!((read.bcc[0].email.as_deref(), read.to.len()), (Some("hidden@petrova.example"), 2));
            }
            assert!(!String::from_utf8_lossy(&entity).to_ascii_lowercase().contains("hp-outer: bcc"));
        }
        // What is outside already is not taken twice.
        let outside = text.replacen("Subject:", "Bcc: a@x.io\r\nSubject:", 1);
        let read = with_decrypted_entity(outside.as_bytes(), b"Bcc: b@x.io\r\nContent-Type: text/plain\r\n\r\nHi\r\n");
        let bcc = parse_message(&read, &no_extract).unwrap().bcc;
        assert_eq!(bcc.iter().filter_map(|one| one.email.as_deref()).collect::<Vec<_>>(), ["a@x.io"]);
    }

    #[test]
    fn a_program_that_does_not_know_the_standard_shows_the_subject_in_the_text() {
        let entity = String::from_utf8_lossy(&protected_entity(&built("The offer"))).into_owned();
        let legacy = entity.replace("hp-legacy-display=\"1\"", "x=y").replace("hp-legacy-display=1", "x=y");
        let read = parse_message(legacy.as_bytes(), &no_extract).unwrap();
        assert!(read.body_text.contains("Subject: The offer"), "{}", read.body_text);
        // Without a subject there is nothing to show.
        assert!(!String::from_utf8_lossy(&protected_entity(&built(""))).contains("hp-legacy-display"));
    }

    #[test]
    fn a_signature_between_the_encryption_and_the_text_hides_nothing_from_the_reader() {
        let raw = built("The offer");
        let entity = protected_entity(&raw);
        let signed = signed_multipart(b"", &entity, SignatureKind::Smime, "sha-256", b"signature");
        let sent = encrypted_smime_message(&raw, b"cms");
        assert_eq!(encrypted_message(&sent), Some(EncryptedMessage::Smime { cms: b"cms".to_vec(), declared: true }));
        let opened = with_decrypted_entity(&sent, &signed);
        let read = parse_message(&opened, &no_extract).unwrap();
        assert_eq!(read.subject, "The offer");
        assert!(read.body_text.starts_with("The door code is 4471."), "{}", read.body_text);
        // What the signature covers is untouched.
        match crate::signed_message(&opened) {
            Some(crate::SignedMessage::Detached { content, .. }) => assert_eq!(content, entity),
            other => panic!("not signed: {other:?}"),
        }
    }

    /// Encrypt an HTML message with the subject "Planning" and read it again.
    ///
    /// Input: the HTML. Returns the HTML a program sees that does not know
    /// the standard, the HTML Rimu shows and the text Rimu reads.
    fn sent_and_read(html: &str) -> (String, String, String) {
        let raw = format!(
            "From: gleb@work.example\r\nSubject: Planning\r\nMIME-Version: 1.0\r\n\
             Content-Type: text/html; charset=utf-8\r\n\r\n{html}"
        );
        let entity = protected_entity(raw.as_bytes());
        let shown = |raw: &[u8]| match crate::display_body(raw) {
            Some(crate::DisplayBody::Html(html)) => html,
            other => panic!("no HTML: {other:?}"),
        };
        let sent = encrypted_pgp_message(raw.as_bytes(), "-----BEGIN PGP MESSAGE-----\n");
        let opened = with_decrypted_entity(&sent, &entity);
        let read = parse_message(&opened, &no_extract).unwrap();
        assert_eq!(read.subject, "Planning");
        let elsewhere = String::from_utf8(entity).unwrap().replace("hp-legacy-display", "x-unknown");
        (shown(elsewhere.as_bytes()), shown(&opened), read.body_text)
    }

    #[test]
    fn the_subject_goes_into_the_body_whatever_its_tag_says() {
        for start in ["<html><body title=\"A > B\">", "<!-- <body> --><style>a{}/*<body>*/</style><BODY\n class='x'>"] {
            let html = format!("{start}<p>Body text</p></body></html>");
            let (elsewhere, here, text) = sent_and_read(&html);
            assert!(elsewhere.contains(&format!("{start}<div class=\"header-protection")), "{elsewhere}");
            assert_eq!(here.trim_end(), html);
            assert_eq!(text.trim(), "Body text");
        }
    }

    #[test]
    fn a_style_sheet_that_names_the_subjects_element_stays() {
        for html in [
            "<head><style>.header-protection-legacy-display { color: black }</style></head><body><p>Body text</p></body>",
            "<body><!-- header-protection-legacy-display --><p>Body text</p><div>More</div></body>",
        ] {
            let (_, here, text) = sent_and_read(html);
            assert_eq!(here.trim_end(), html);
            assert!(text.trim_start().starts_with("Body text") && !text.contains("Planning"), "{text}");
        }
    }

    #[test]
    fn a_header_field_is_added_once() {
        let raw = b"From: a@b.example\r\nSubject: x\r\n\r\nAutocrypt: text\r\n";
        let once = with_header_field(raw, "Autocrypt: addr=a@b.example;\r\n keydata=\r\n AAAA\r\n");
        let twice = with_header_field(&once, "Autocrypt: addr=a@b.example;\r\n keydata=\r\n BBBB\r\n");
        assert_eq!(
            String::from_utf8(twice.clone()).unwrap(),
            "From: a@b.example\r\nSubject: x\r\nAutocrypt: addr=a@b.example;\r\n keydata=\r\n BBBB\r\n\r\nAutocrypt: text\r\n"
        );
        assert_eq!(signable_entity(&twice), signable_entity(raw));
        let entity = String::from_utf8(protected_entity(&twice)).unwrap();
        assert!(!entity.contains("BBBB"), "the key stays outside: {entity}");
    }
}
