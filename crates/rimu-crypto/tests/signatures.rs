//! Signature checks on the sample messages in `tests/fixtures` (made by
//! `make.sh` there with throwaway keys and a throwaway certificate
//! authority).

use rimu_crypto::{autocrypt_key, pgp_signature_issuers, verify_pgp, PgpKey, PgpOutcome};
use rimu_mime::{autocrypt_headers, signed_message, SignatureKind, SignedMessage};

const ANNA_KEY: &[u8] = include_bytes!("fixtures/pgp-anna.key");
const BILLING_KEY: &[u8] = include_bytes!("fixtures/pgp-billing.key");
const EXPIRED_KEY: &[u8] = include_bytes!("fixtures/pgp-expired.key");
const PGP_SIGNED: &[u8] = include_bytes!("fixtures/pgp-signed.eml");
const PGP_AUTOCRYPT: &[u8] = include_bytes!("fixtures/pgp-autocrypt.eml");
const PGP_OTHER_ADDRESS: &[u8] = include_bytes!("fixtures/pgp-other-address.eml");
const PGP_EXPIRED_KEY: &[u8] = include_bytes!("fixtures/pgp-expired-key.eml");

/// Take a PGP/MIME message apart.
///
/// Input: the raw message. Returns the signed bytes and the signature.
fn pgp_parts(raw: &[u8]) -> (Vec<u8>, Vec<u8>) {
    match signed_message(raw) {
        Some(SignedMessage::Detached { kind: SignatureKind::Pgp, content, signature }) => (content, signature),
        other => panic!("not a PGP/MIME message: {other:?}"),
    }
}

/// Read a sample key.
fn key(bytes: &[u8]) -> PgpKey {
    PgpKey::from_bytes(bytes).expect("a sample key")
}

/// Replace text in a raw message.
///
/// Inputs: the message, the text to find (present exactly once) and its
/// replacement. Returns the changed message.
fn replaced(raw: &[u8], from: &str, to: &str) -> Vec<u8> {
    let text = String::from_utf8(raw.to_vec()).unwrap();
    assert_eq!(text.matches(from).count(), 1, "{from:?}");
    text.replace(from, to).into_bytes()
}

#[test]
fn a_pgp_signature_holds_with_the_signers_key() {
    let (content, signature) = pgp_parts(PGP_SIGNED);
    let anna = key(ANNA_KEY);
    let PgpOutcome::Valid(signer) = verify_pgp(&content, &signature, &[key(BILLING_KEY), anna.clone()]) else {
        panic!("not valid");
    };
    assert_eq!(signer.emails, ["anna@petrova.example".to_string()]);
    assert_eq!(signer.key_id, anna.key_id());
    assert_eq!(signer.fingerprint, anna.fingerprint());
    assert!(anna.key_ids().contains(&pgp_signature_issuers(&signature)[0]));
}

#[test]
fn a_changed_message_does_not_pass() {
    let changed = replaced(PGP_SIGNED, "next mail", "next mall");
    let (content, signature) = pgp_parts(&changed);
    assert_eq!(verify_pgp(&content, &signature, &[key(ANNA_KEY)]), PgpOutcome::Invalid);
}

#[test]
fn changes_outside_the_signed_part_do_not_matter() {
    let changed = replaced(PGP_SIGNED, "Subject: Signed with PGP", "Subject: Fwd: [list] Signed with PGP");
    let (content, signature) = pgp_parts(&changed);
    assert!(matches!(verify_pgp(&content, &signature, &[key(ANNA_KEY)]), PgpOutcome::Valid(_)));
}

#[test]
fn without_the_signers_key_nothing_is_checked() {
    let (content, signature) = pgp_parts(PGP_SIGNED);
    assert_eq!(verify_pgp(&content, &signature, &[]), PgpOutcome::NoKey);
    assert_eq!(verify_pgp(&content, &signature, &[key(BILLING_KEY)]), PgpOutcome::NoKey);
    assert_eq!(verify_pgp(&content, b"not a signature", &[key(ANNA_KEY)]), PgpOutcome::NoKey);
    assert_eq!(verify_pgp(&content, b"", &[key(ANNA_KEY)]), PgpOutcome::NoKey);
    assert!(pgp_signature_issuers(b"not a signature").is_empty());
}

#[test]
fn the_signer_is_reported_whoever_the_message_claims_to_be_from() {
    // Signed by billing@, sent as anna@: the check names the key's own address.
    let (content, signature) = pgp_parts(PGP_OTHER_ADDRESS);
    let PgpOutcome::Valid(signer) = verify_pgp(&content, &signature, &[key(ANNA_KEY), key(BILLING_KEY)]) else {
        panic!("not valid");
    };
    assert_eq!(signer.emails, ["billing@petrova.example".to_string()]);
}

#[test]
fn a_signature_made_while_the_key_was_good_still_holds() {
    // The key expired in June 2020; the message was signed in March 2020.
    let (content, signature) = pgp_parts(PGP_EXPIRED_KEY);
    assert!(matches!(verify_pgp(&content, &signature, &[key(EXPIRED_KEY)]), PgpOutcome::Valid(_)));
}

#[test]
fn the_key_in_an_autocrypt_header_checks_the_message_it_came_with() {
    let headers = autocrypt_headers(PGP_AUTOCRYPT);
    let found = autocrypt_key(&headers, "Anna@Petrova.example").expect("an Autocrypt key");
    assert_eq!(found.addr, "anna@petrova.example");
    assert_eq!(found.key.fingerprint(), key(ANNA_KEY).fingerprint());
    let (content, signature) = pgp_parts(PGP_AUTOCRYPT);
    assert!(matches!(verify_pgp(&content, &signature, &[found.key]), PgpOutcome::Valid(_)));
}

#[test]
fn an_autocrypt_header_counts_only_when_it_is_the_senders_and_well_formed() {
    let headers = autocrypt_headers(PGP_AUTOCRYPT);
    let value = headers[0].clone();
    assert!(autocrypt_key(&headers, "billing@petrova.example").is_none(), "for another address");
    assert!(autocrypt_key(&[], "anna@petrova.example").is_none());
    assert!(autocrypt_key(&[value.clone(), value.clone()], "anna@petrova.example").is_none(), "two headers");
    let critical = format!("urgent=1; {value}");
    assert!(autocrypt_key(&[critical], "anna@petrova.example").is_none(), "an unknown attribute");
    let ignorable = format!("_note=1; {value}");
    assert!(autocrypt_key(&[ignorable], "anna@petrova.example").is_some());
    let cut = value[..value.len() - 40].to_string();
    assert!(autocrypt_key(&[cut], "anna@petrova.example").is_none(), "a damaged key");
    assert!(autocrypt_key(&["addr=anna@petrova.example".to_string()], "anna@petrova.example").is_none());
    assert!(autocrypt_key(&["keydata=AAAA".to_string()], "anna@petrova.example").is_none());
    assert!(autocrypt_key(&["nonsense".to_string()], "anna@petrova.example").is_none());
}

#[cfg(target_os = "macos")]
mod smime {
    use rimu_crypto::{smime_content, verify_smime, SmimeOutcome};
    use rimu_mime::{signed_message, SignatureKind, SignedMessage};

    use super::replaced;

    const ROOT: &[u8] = include_bytes!("fixtures/smime-ca.der");
    const SIGNED: &[u8] = include_bytes!("fixtures/smime-signed.eml");
    const OPAQUE: &[u8] = include_bytes!("fixtures/smime-opaque.eml");
    const OTHER_ADDRESS: &[u8] = include_bytes!("fixtures/smime-other-address.eml");
    const EXPIRED: &[u8] = include_bytes!("fixtures/smime-expired.eml");
    const WEB_CERTIFICATE: &[u8] = include_bytes!("fixtures/smime-web-certificate.eml");

    /// Check a sample S/MIME message.
    ///
    /// Inputs: the raw message and whether the samples' own root counts as
    /// trusted. Returns the outcome.
    fn check(raw: &[u8], trust_root: bool) -> Option<SmimeOutcome> {
        let roots = if trust_root { vec![ROOT.to_vec()] } else { Vec::new() };
        match signed_message(raw)? {
            SignedMessage::Detached { kind: SignatureKind::Smime, content, signature } => {
                verify_smime(&signature, Some(&content), &roots)
            }
            SignedMessage::Detached { kind: SignatureKind::Pgp, .. } => panic!("a PGP message"),
            SignedMessage::Opaque { cms } => verify_smime(&cms, None, &roots),
        }
    }

    #[test]
    fn a_signature_holds_under_a_trusted_root() {
        let Some(SmimeOutcome::Valid(signer)) = check(SIGNED, true) else {
            panic!("not valid: {:?}", check(SIGNED, true));
        };
        assert_eq!(signer.emails, ["anna@petrova.example".to_string()]);
        assert_eq!(signer.issuer, "Petrova Studio CA");
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64;
        assert!(signer.not_after > now + 2000 * 86_400, "{}", signer.not_after);
        assert!(!signer.certificate.is_empty());
    }

    #[test]
    fn a_root_this_mac_does_not_know_is_not_trusted() {
        let Some(SmimeOutcome::Untrusted(signer)) = check(SIGNED, false) else {
            panic!("not untrusted: {:?}", check(SIGNED, false));
        };
        assert_eq!(signer.issuer, "Petrova Studio CA");
        assert_eq!(signer.emails, ["anna@petrova.example".to_string()]);
    }

    #[test]
    fn a_changed_message_does_not_pass() {
        let changed = replaced(SIGNED, "ready to sign", "ready to burn");
        assert_eq!(check(&changed, true), Some(SmimeOutcome::Invalid));
    }

    #[test]
    fn an_opaque_signed_message_gives_its_content_and_holds() {
        let Some(SignedMessage::Opaque { cms }) = signed_message(OPAQUE) else { panic!("not opaque") };
        let content = smime_content(&cms).expect("content");
        assert_eq!(content, b"Content-Type: text/plain\r\n\r\nThe contract is ready to sign.\r\nAnna\r\n");
        assert!(matches!(check(OPAQUE, true), Some(SmimeOutcome::Valid(_))));
    }

    #[test]
    fn the_signer_is_reported_whoever_the_message_claims_to_be_from() {
        let Some(SmimeOutcome::Valid(signer)) = check(OTHER_ADDRESS, true) else { panic!("not valid") };
        assert_eq!(signer.emails, ["billing@petrova.example".to_string()]);
    }

    #[test]
    fn an_expired_certificate_is_reported_with_its_end_date() {
        let Some(SmimeOutcome::Expired(signer)) = check(EXPIRED, true) else {
            panic!("not expired: {:?}", check(EXPIRED, true));
        };
        // 1 Jan 2021 00:00:00 UTC.
        assert_eq!(signer.not_after, 1_609_459_200);
    }

    #[test]
    fn a_web_server_certificate_does_not_sign_mail() {
        assert!(matches!(check(WEB_CERTIFICATE, true), Some(SmimeOutcome::Untrusted(_))));
    }

    #[test]
    fn bytes_that_are_not_cms_give_none() {
        assert_eq!(verify_smime(b"", None, &[]), None);
        assert_eq!(verify_smime(b"not cms", Some(b"content"), &[]), None);
        assert_eq!(smime_content(b"not cms"), None);
        assert_eq!(smime_content(b""), None);
        // A detached signature has no content inside.
        let Some(SignedMessage::Detached { signature, .. }) = signed_message(SIGNED) else { panic!("not detached") };
        assert_eq!(smime_content(&signature), None);
    }
}
