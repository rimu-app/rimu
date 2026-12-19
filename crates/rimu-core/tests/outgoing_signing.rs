//! Signing outgoing mail: which messages are signed, the signing itself
//! when a message is handed to the server, and what stops a message that
//! cannot be signed. The keys are made here or are the samples' own; the
//! user's Keychain is not touched.

use std::sync::Arc;
use std::time::Duration;

use rimu_core::{
    generate_pgp_key, Core, Draft, KeyWrap, OutgoingSigning, SharedSmimeIdentity, SignedForSending, SigningFailure,
    SmimeIdentity, COULD_NOT_SIGN,
};
use rimu_crypto::{verify_pgp_at, PgpKey, PgpOutcome};
use rimu_mime::{signed_message, SignatureKind, SignedMessage};
use rimu_model::Address;
use rimu_store::{AccountId, OutboxId};
use zeroize::Zeroizing;

const SMIME_READER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-reader.der");

/// The account's address: the one the sample certificate names.
const ME: &str = "reader@rimu.example";

/// A second sending address of the account, with no key or certificate.
const ALIAS: &str = "billing@rimu.example";

/// A time the sample certificate is valid at (December 2026).
const NOW: i64 = 1_797_000_000;

/// The sample certificate with a stand-in for its private key.
struct TestIdentity {
    /// What signing gives: `None` for a key that may not be used.
    signature: Option<Vec<u8>>,
}

impl SmimeIdentity for TestIdentity {
    fn certificate(&self) -> &[u8] {
        SMIME_READER
    }

    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        self.signature.clone()
    }
}

/// A core with one account that has a second sending address.
fn fixture() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account(ME, "Reader").unwrap();
    core.store().add_sender_address(account, ALIAS, "Billing").unwrap();
    (dir, core, account)
}

/// Hand the core the sample certificate.
fn give_certificate(core: &Core, signature: Option<&[u8]>) {
    let identity: SharedSmimeIdentity = Arc::new(TestIdentity { signature: signature.map(<[u8]>::to_vec) });
    core.set_smime_identities(vec![identity]);
}

/// A draft to Anna.
fn draft(account: AccountId, from: Option<&str>) -> Draft {
    Draft {
        account,
        from: from.map(str::to_string),
        to: vec![Address { name: None, email: Some("anna@studio.example".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Invoice".into(),
        markdown: "The invoice looks **right**.".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        adds_signature: None,
    }
}

/// Queue a draft and claim it, as a send pass does. Returns its id, its
/// bytes and its envelope sender.
fn claimed(core: &Core, draft: &Draft) -> (OutboxId, Vec<u8>, String) {
    let id = core.send(draft, Duration::ZERO).unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    let item = core.store().outgoing(id).unwrap().unwrap();
    (id, core.store().outgoing_raw(id).unwrap(), item.mail_from)
}

#[test]
fn nothing_is_signed_until_the_account_says_so() {
    let (_dir, core, account) = fixture();
    give_certificate(&core, Some(b"cms"));
    assert_eq!(core.sign_outgoing(account).unwrap(), None);
    assert_eq!(core.signs_from(account, None).unwrap(), None);
    let (id, raw, from) = claimed(&core, &draft(account, None));
    assert_eq!(core.sign_for_sending(id, &raw, &from, NOW).unwrap(), SignedForSending::AsItIs);
    assert_eq!(core.store().outgoing_raw(id).unwrap(), raw);
}

#[test]
fn mail_is_signed_with_the_senders_pgp_key_when_it_goes() {
    let (_dir, core, account) = fixture();
    let key = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_key(ME, Some(&key.secret)));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Pgp));
    assert_eq!(core.signs_from(account, Some(ME)).unwrap(), Some(OutgoingSigning::Pgp));

    let (id, raw, from) = claimed(&core, &draft(account, None));
    assert!(signed_message(&raw).is_none(), "unsigned while it waits");
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64;
    let SignedForSending::Signed(signed) = core.sign_for_sending(id, &raw, &from, now).unwrap() else {
        panic!("not signed")
    };
    assert_eq!(core.store().outgoing_raw(id).unwrap(), signed, "the copy for Sent is the signed message");
    let Some(SignedMessage::Detached { kind: SignatureKind::Pgp, content, signature }) = signed_message(&signed) else {
        panic!("not PGP/MIME")
    };
    let public = PgpKey::from_bytes(key.public_armored.as_bytes()).unwrap();
    assert!(matches!(verify_pgp_at(&content, &signature, &[public], now as u64 + 1), PgpOutcome::Valid(_)));
    let text = String::from_utf8_lossy(&signed).into_owned();
    assert!(text.contains("micalg=pgp-sha256"), "{text}");
    assert!(text.contains("Subject: Invoice\r\n"), "{text}");
    assert!(text.contains("To: <anna@studio.example>") || text.contains("anna@studio.example"), "{text}");

    // The message still reads as itself in the Outbox.
    let view = core.outgoing_view(id).unwrap().unwrap();
    assert!(view.document.contains("<strong>right</strong>"), "{}", view.document);

    // An attempt that is repeated does not sign again.
    assert_eq!(core.sign_for_sending(id, &signed, &from, now).unwrap(), SignedForSending::AsItIs);
}

#[test]
fn an_address_without_a_key_sends_unsigned() {
    let (_dir, core, account) = fixture();
    let key = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_key(ME, Some(&key.secret)));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);
    let (id, raw, from) = claimed(&core, &draft(account, Some(ALIAS)));
    assert_eq!(from, ALIAS);
    assert_eq!(core.sign_for_sending(id, &raw, &from, NOW).unwrap(), SignedForSending::AsItIs);

    // S/MIME chosen, and only a PGP key at hand: nothing to sign with.
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    assert_eq!(core.signs_from(account, None).unwrap(), None);
}

#[test]
fn mail_is_signed_with_the_senders_certificate_when_it_goes() {
    let (_dir, core, account) = fixture();
    give_certificate(&core, Some(b"a cms object"));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Smime));
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);

    let (id, raw, from) = claimed(&core, &draft(account, None));
    let SignedForSending::Signed(signed) = core.sign_for_sending(id, &raw, &from, NOW).unwrap() else {
        panic!("not signed")
    };
    let Some(SignedMessage::Detached { kind: SignatureKind::Smime, content, signature }) = signed_message(&signed) else {
        panic!("not S/MIME")
    };
    assert_eq!(signature, b"a cms object");
    assert_eq!(content, rimu_mime::signable_entity(&raw));
    let text = String::from_utf8_lossy(&signed).into_owned();
    assert!(text.contains("protocol=\"application/pkcs7-signature\""), "{text}");
    assert!(text.contains("micalg=sha-256"), "{text}");
}

#[test]
fn a_message_that_cannot_be_signed_is_stopped_with_the_reason() {
    let (_dir, core, account) = fixture();
    give_certificate(&core, None);
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let (id, raw, from) = claimed(&core, &draft(account, None));

    // The Keychain does not sign.
    let refused = core.sign_for_sending(id, &raw, &from, NOW).unwrap();
    assert_eq!(refused, SignedForSending::Failed(SigningFailure::KeychainRefused));
    assert_eq!(core.store().outgoing_raw(id).unwrap(), raw, "nothing was replaced");
    assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Smime), "still to be signed");

    // The certificate has run out: a clock in 2100.
    give_certificate(&core, Some(b"cms"));
    let expired = core.sign_for_sending(id, &raw, &from, 4_102_444_800).unwrap();
    assert_eq!(expired, SignedForSending::Failed(SigningFailure::CertificateExpired));
    // It still shows as a message that will be signed: it is stopped, it does not go unsigned.
    assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Smime));

    // The certificate is gone since the message was queued.
    core.set_smime_identities(Vec::new());
    let gone = core.sign_for_sending(id, &raw, &from, NOW).unwrap();
    assert_eq!(gone, SignedForSending::Failed(SigningFailure::NoCertificate));

    // Turning signing off afterwards does not let a queued message go unsigned.
    core.set_sign_outgoing(account, None).unwrap();
    assert_eq!(core.sign_for_sending(id, &raw, &from, NOW).unwrap(), SignedForSending::Failed(SigningFailure::NoCertificate));
}

#[test]
fn a_pgp_key_that_is_gone_or_cannot_sign_stops_the_message() {
    let (_dir, core, account) = fixture();
    let key = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_key(ME, Some(&key.secret)));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let (id, raw, from) = claimed(&core, &draft(account, None));

    // A clock before the key was made: the key may not sign then.
    let early = core.sign_for_sending(id, &raw, &from, 1_000_000_000).unwrap();
    assert_eq!(early, SignedForSending::Failed(SigningFailure::KeyCannotSign));

    core.set_pgp_secret_key(ME, None);
    let gone = core.sign_for_sending(id, &raw, &from, NOW).unwrap();
    assert_eq!(gone, SignedForSending::Failed(SigningFailure::NoKey));
}

#[test]
fn every_failure_has_a_reason_the_outbox_can_show() {
    let mut seen = std::collections::HashSet::new();
    for failure in SigningFailure::ALL {
        assert!(!failure.reason().is_empty());
        assert!(seen.insert(failure.reason()), "two failures share {:?}", failure.reason());
        assert_eq!(failure.error_text(), format!("{COULD_NOT_SIGN} {}", failure.reason()));
    }
}
