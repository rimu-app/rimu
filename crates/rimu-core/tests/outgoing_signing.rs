//! Signing outgoing mail: which messages are signed, the signing itself
//! when a message is handed to the server, and what stops a message that
//! cannot be signed. The keys are made here or are the samples' own; the
//! user's Keychain is not touched.

use std::sync::Arc;
use std::time::Duration;

use rimu_core::{
    generate_pgp_key, Core, CoreError, CredentialLookup, Draft, KeyWrap, OutgoingSigning, SharedSmimeIdentity,
    SignedForSending, SigningFailure, SmimeIdentity, COULD_NOT_SIGN,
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

/// A time the sample certificates are valid at (15 January 2027; the
/// reader's starts on 18 December 2026, and signing before that is
/// refused since the review).
const NOW: i64 = 1_800_000_000;

/// Certificates that name [`SIGNER`], made by
/// `rimu-crypto/tests/fixtures/make-smime-signers.sh`: one that may sign
/// mail until 2029, and four that may not at [`NOW`] (three of them valid
/// longer than the first).
const SIGNER_OK: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-ok.der");
const SIGNER_FUTURE: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-future.der");
const SIGNER_ENCRYPT_ONLY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-encrypt-only.der");
const SIGNER_WEB: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-web.der");
const SIGNER_EXPIRED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-expired.der");

/// The address those certificates name.
const SIGNER: &str = "signer@rimu.example";

/// A certificate with a stand-in for its private key.
struct TestIdentity {
    /// The certificate, DER.
    certificate: &'static [u8],
    /// What signing gives: `None` for a key that may not be used.
    signature: Option<Vec<u8>>,
}

impl SmimeIdentity for TestIdentity {
    fn certificate(&self) -> &[u8] {
        self.certificate
    }

    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        self.signature.clone()
    }
}

/// A core with one account that has a second sending address, as a run
/// of the app that read its keys and certificates and found none.
fn fixture() -> (tempfile::TempDir, Core, AccountId) {
    let (dir, core, account) = unread_fixture();
    core.set_pgp_keys_read(true);
    core.set_smime_identities(Vec::new());
    (dir, core, account)
}

/// As [`fixture`], for a run that has not read any keys or certificates:
/// the command-line tool, or the app before it has.
fn unread_fixture() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account(ME, "Reader").unwrap();
    core.store().add_sender_address(account, ALIAS, "Billing").unwrap();
    (dir, core, account)
}

/// Hand the core the sample certificate.
fn give_certificate(core: &Core, signature: Option<&[u8]>) {
    core.set_smime_identities(vec![identity(SMIME_READER, signature)]);
}

/// An identity of a certificate.
///
/// Inputs: the certificate and what its key signs with (`None` for a key
/// that may not be used). Returns the identity.
fn identity(certificate: &'static [u8], signature: Option<&[u8]>) -> SharedSmimeIdentity {
    Arc::new(TestIdentity { certificate, signature: signature.map(<[u8]>::to_vec) })
}

/// Queue a draft from [`SIGNER`] on an account that signs with S/MIME and
/// try to sign it with some certificates. Returns what became of it.
fn signed_by_signer(certificates: Vec<SharedSmimeIdentity>) -> SignedForSending {
    let (_dir, core, account) = fixture();
    core.store().add_sender_address(account, SIGNER, "Signer").unwrap();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    core.set_smime_identities(certificates);
    let (id, raw, from) = claimed(&core, &draft(account, Some(SIGNER)));
    assert_eq!(from, SIGNER);
    core.sign_for_sending(id, &raw, &from, NOW).unwrap()
}

/// The S/MIME signature bytes in a signed message.
fn smime_signature_of(outcome: SignedForSending) -> Vec<u8> {
    let SignedForSending::Signed(signed) = outcome else { panic!("not signed: {outcome:?}") };
    let Some(SignedMessage::Detached { kind: SignatureKind::Smime, signature, .. }) = signed_message(&signed) else {
        panic!("not S/MIME")
    };
    signature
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

/// The account with an address.
///
/// Inputs: the core and the account's address, exactly as it was added.
/// Returns its id; panics when there is no such account.
fn acct(core: &Core, email: &str) -> AccountId {
    let accounts = core.store().accounts().unwrap();
    accounts.iter().find(|account| account.email == email).unwrap_or_else(|| panic!("no account {email}")).id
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
    assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&key.secret)));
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
    assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&key.secret)));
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
    assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&key.secret)));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let (id, raw, from) = claimed(&core, &draft(account, None));

    // A clock before the key was made: the key may not sign then.
    let early = core.sign_for_sending(id, &raw, &from, 1_000_000_000).unwrap();
    assert_eq!(early, SignedForSending::Failed(SigningFailure::KeyCannotSign));

    core.set_pgp_secret_key(acct(&core, ME), None);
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

// Review finding 2: only a certificate that may sign mail now signs.

#[test]
fn a_longer_lived_certificate_that_may_not_sign_never_displaces_one_that_may() {
    for (name, ineligible) in [
        ("not valid yet", SIGNER_FUTURE),
        ("for encrypting only", SIGNER_ENCRYPT_ONLY),
        ("a web server's", SIGNER_WEB),
        ("expired", SIGNER_EXPIRED),
    ] {
        // Both orders: the choice does not depend on the Keychain's order.
        let first = signed_by_signer(vec![identity(ineligible, Some(b"wrong")), identity(SIGNER_OK, Some(b"right"))]);
        assert_eq!(smime_signature_of(first), b"right", "{name}, listed first");
        let last = signed_by_signer(vec![identity(SIGNER_OK, Some(b"right")), identity(ineligible, Some(b"wrong"))]);
        assert_eq!(smime_signature_of(last), b"right", "{name}, listed last");
    }
}

#[test]
fn certificates_that_may_not_sign_stop_the_message_with_the_reason() {
    for ineligible in [SIGNER_FUTURE, SIGNER_ENCRYPT_ONLY, SIGNER_WEB] {
        let outcome = signed_by_signer(vec![identity(ineligible, Some(b"wrong"))]);
        assert_eq!(outcome, SignedForSending::Failed(SigningFailure::CertificateCannotSign));
    }
    // One that ran out beside one that cannot sign: still "cannot sign".
    let mixed = signed_by_signer(vec![identity(SIGNER_EXPIRED, Some(b"x")), identity(SIGNER_WEB, Some(b"y"))]);
    assert_eq!(mixed, SignedForSending::Failed(SigningFailure::CertificateCannotSign));
    let expired = signed_by_signer(vec![identity(SIGNER_EXPIRED, Some(b"wrong"))]);
    assert_eq!(expired, SignedForSending::Failed(SigningFailure::CertificateExpired));
}

// Review finding 1: "none found" only counts after a lookup that worked.

#[test]
fn mail_is_not_queued_unsigned_while_the_certificates_or_keys_were_not_read() {
    for way in OutgoingSigning::ALL {
        let (_dir, core, account) = unread_fixture();
        core.set_sign_outgoing(account, Some(way)).unwrap();
        assert!(matches!(core.signs_from(account, None), Err(CoreError::SigningUnavailable(w)) if w == way));
        let refused = core.send(&draft(account, None), Duration::ZERO);
        assert!(matches!(refused, Err(CoreError::SigningUnavailable(w)) if w == way), "{refused:?}");
        assert!(core.store().waiting_outgoing().unwrap().is_empty(), "nothing was queued");
    }
}

#[test]
fn a_failed_lookup_is_not_taken_for_no_key() {
    let (_dir, core, account) = unread_fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    // One account's key was read, another's could not be.
    let key = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&key.secret)));
    core.set_pgp_keys_read(false);
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Failed);
    // The address a key was found for is signed; the other is unknown.
    assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Pgp));
    assert!(matches!(core.signs_from(account, Some(ALIAS)), Err(CoreError::SigningUnavailable(OutgoingSigning::Pgp))));
    assert!(core.send(&draft(account, Some(ALIAS)), Duration::ZERO).is_err());
    assert!(core.store().waiting_outgoing().unwrap().is_empty());
    // Read in full, the alias is known to have no key and goes unsigned.
    core.set_pgp_keys_read(true);
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);
}

#[test]
fn a_queued_message_waits_while_the_certificates_or_keys_are_not_read() {
    // Queued by the app, which had the certificate and the key.
    for way in OutgoingSigning::ALL {
        let (dir, core, account) = fixture();
        give_certificate(&core, Some(b"cms"));
        let key = generate_pgp_key("Reader", ME).unwrap();
        assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&key.secret)));
        core.set_sign_outgoing(account, Some(way)).unwrap();
        let id = core.send(&draft(account, None), Duration::ZERO).unwrap();
        drop(core);

        // Met by a run that read nothing (the command-line tool).
        let core = Core::open(dir.path()).unwrap();
        assert!(core.store().claim_outgoing(id).unwrap());
        let item = core.store().outgoing(id).unwrap().unwrap();
        let raw = core.store().outgoing_raw(id).unwrap();
        let outcome = core.sign_for_sending(id, &raw, &item.mail_from, NOW).unwrap();
        let SignedForSending::Failed(failure) = outcome else { panic!("{outcome:?}") };
        let expected = match way {
            OutgoingSigning::Smime => SigningFailure::CertificatesNotRead,
            OutgoingSigning::Pgp => SigningFailure::KeysNotRead,
        };
        assert_eq!(failure, expected);
        assert!(!failure.is_final(), "the message is not marked as missing its key");
        assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(way), "still to be signed");
    }
}

#[test]
fn only_an_unread_lookup_leaves_a_message_waiting() {
    for failure in SigningFailure::ALL {
        let waits = matches!(failure, SigningFailure::CertificatesNotRead | SigningFailure::KeysNotRead);
        assert_eq!(failure.is_final(), !waits, "{failure:?}");
    }
}

// Review finding 4: Undo of Cancel keeps what the message was queued with.

#[test]
fn undo_of_cancel_keeps_the_signing_the_message_was_queued_with() {
    let (_dir, core, account) = fixture();
    let key = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&key.secret)));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let waiting = core.send(&draft(account, None), Duration::from_secs(60)).unwrap();
    let saved = core.outgoing_to_draft(waiting).unwrap().expect("moved to Drafts");

    // Meanwhile signing is turned off and the key removed.
    core.set_sign_outgoing(account, None).unwrap();
    core.set_pgp_secret_key(acct(&core, ME), None);
    assert_eq!(core.signs_from(account, None).unwrap(), None);

    let again = core.send_cancelled_again(&draft(account, None), saved, Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp), "still to be signed");
    // It cannot be: it stops with the reason instead of going unsigned.
    assert!(core.store().claim_outgoing(again).unwrap());
    let raw = core.store().outgoing_raw(again).unwrap();
    let outcome = core.sign_for_sending(again, &raw, ME, NOW).unwrap();
    assert_eq!(outcome, SignedForSending::Failed(SigningFailure::NoKey));
}

#[test]
fn undo_of_cancel_of_a_message_that_could_not_be_signed_keeps_it_to_be_signed() {
    let (_dir, core, account) = fixture();
    give_certificate(&core, None);
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let (id, raw, from) = claimed(&core, &draft(account, None));
    let failure = SigningFailure::KeychainRefused;
    assert_eq!(core.sign_for_sending(id, &raw, &from, NOW).unwrap(), SignedForSending::Failed(failure));
    assert!(core.store().fail_outgoing(id, &failure.error_text(), true).unwrap());
    let saved = core.outgoing_to_draft(id).unwrap().expect("moved to Drafts");

    core.set_sign_outgoing(account, None).unwrap();
    let again = core.send_cancelled_again(&draft(account, None), saved, Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Smime));
}

#[test]
fn undo_of_cancel_of_an_unsigned_message_does_not_start_signing_it() {
    let (_dir, core, account) = fixture();
    let waiting = core.send(&draft(account, None), Duration::from_secs(60)).unwrap();
    let saved = core.outgoing_to_draft(waiting).unwrap().expect("moved to Drafts");
    give_certificate(&core, Some(b"cms"));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let again = core.send_cancelled_again(&draft(account, None), saved, Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(again).unwrap(), None);
}

#[test]
fn a_cancelled_message_that_was_edited_or_sent_anew_follows_the_account_again() {
    let (_dir, core, account) = fixture();
    give_certificate(&core, Some(b"cms"));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let waiting = core.send(&draft(account, None), Duration::from_secs(60)).unwrap();
    let saved = core.outgoing_to_draft(waiting).unwrap().expect("moved to Drafts");
    assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), Some(Some(OutgoingSigning::Smime)));
    core.set_sign_outgoing(account, None).unwrap();

    // Edit and Send are the user's new decision: the ordinary send path.
    let sent = core.send_replacing(&draft(account, None), Duration::ZERO, Some(saved)).unwrap();
    assert_eq!(core.store().outgoing_signing(sent).unwrap(), None);

    // A saved change to the draft drops the remembered requirement too.
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let waiting = core.send(&draft(account, None), Duration::from_secs(60)).unwrap();
    let saved = core.outgoing_to_draft(waiting).unwrap().expect("moved to Drafts");
    let mut content = core.store().draft(saved).unwrap();
    content.subject = "Invoice, corrected".into();
    core.store().save_draft(Some(saved), &content, NOW).unwrap();
    assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), None);
}

// Review finding 6: which PGP key signs.

/// The sample secret key: it names [`ME`] and was made at
/// [`READER_KEY_MADE`] (`rimu-crypto/tests/fixtures/make.sh`).
const PGP_READER_SECRET: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");
const PGP_READER_PUBLIC: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.key");

/// When the sample key was made, Unix seconds (18 December 2026). A key
/// generated by a test is always younger. Change it with the sample.
const READER_KEY_MADE: i64 = 1_797_568_460;

/// The address of a second account.
const OTHER: &str = "other@rimu.example";

/// The clock of this run, Unix seconds.
fn clock() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// Queue a draft on an account that signs with PGP and sign it. Returns
/// the signed content and the signature.
fn pgp_signed(core: &Core, account: AccountId, from: Option<&str>, now: i64) -> (Vec<u8>, Vec<u8>) {
    let (id, raw, sender) = claimed(core, &draft(account, from));
    let outcome = core.sign_for_sending(id, &raw, &sender, now).unwrap();
    let SignedForSending::Signed(signed) = outcome else { panic!("not signed: {outcome:?}") };
    let Some(SignedMessage::Detached { kind: SignatureKind::Pgp, content, signature }) = signed_message(&signed) else {
        panic!("not PGP/MIME")
    };
    (content, signature)
}

/// The fingerprint of the key that made a signature and the addresses it
/// vouches for then, as a reader with the public key finds them.
fn pgp_signer(content: &[u8], signature: &[u8], public: &[u8], now: i64) -> Option<(String, Vec<String>)> {
    let key = PgpKey::from_bytes(public).unwrap();
    match verify_pgp_at(content, signature, &[key], now as u64 + 1) {
        PgpOutcome::Valid(signer) => Some((signer.fingerprint, signer.emails)),
        PgpOutcome::Invalid | PgpOutcome::NotChecked(_) => None,
    }
}

#[test]
fn the_sending_accounts_own_key_signs_whatever_order_the_keys_came_in() {
    for own_first in [true, false] {
        let (_dir, core, account) = fixture();
        core.store().add_account(OTHER, "Other").unwrap();
        // Two keys name the address: the account's own, and one another
        // account holds (an old key imported there, say).
        let own = generate_pgp_key("Reader", ME).unwrap();
        let stray = generate_pgp_key("Reader, old", ME).unwrap();
        if own_first {
            assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&own.secret)));
            assert!(core.set_pgp_secret_key(acct(&core, OTHER), Some(&stray.secret)));
        } else {
            assert!(core.set_pgp_secret_key(acct(&core, OTHER), Some(&stray.secret)));
            assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&own.secret)));
        }
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        let now = clock();
        let (content, signature) = pgp_signed(&core, account, None, now);
        let signer = pgp_signer(&content, &signature, own.public_armored.as_bytes(), now);
        let (fingerprint, emails) = signer.unwrap_or_else(|| panic!("not the account's key (own first: {own_first})"));
        assert_eq!(fingerprint, own.fingerprint);
        assert_eq!(emails, [ME.to_string()], "it vouches for the sending address");
        assert_eq!(pgp_signer(&content, &signature, stray.public_armored.as_bytes(), now), None);
    }
}

#[test]
fn an_alias_only_another_accounts_key_names_is_signed_by_that_key() {
    let (_dir, core, account) = fixture();
    core.store().add_account(OTHER, "Other").unwrap();
    let own = generate_pgp_key("Reader", ME).unwrap();
    let billing = generate_pgp_key("Billing", ALIAS).unwrap();
    assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&own.secret)));
    assert!(core.set_pgp_secret_key(acct(&core, OTHER), Some(&billing.secret)));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), Some(OutgoingSigning::Pgp));
    let now = clock();
    let (content, signature) = pgp_signed(&core, account, Some(ALIAS), now);
    // Never by the account's own key, which does not name the alias.
    assert_eq!(pgp_signer(&content, &signature, own.public_armored.as_bytes(), now), None);
    let (fingerprint, emails) = pgp_signer(&content, &signature, billing.public_armored.as_bytes(), now).unwrap();
    assert_eq!(fingerprint, billing.fingerprint);
    assert_eq!(emails, [ALIAS.to_string()]);
}

#[test]
fn a_key_that_cannot_sign_at_the_moment_is_passed_over_for_one_that_can() {
    for own_first in [true, false] {
        let (_dir, core, account) = fixture();
        core.store().add_account(OTHER, "Other").unwrap();
        // The account's own key is younger than the signing time used
        // below: it neither names the address then nor may sign then.
        let own = generate_pgp_key("Reader", ME).unwrap();
        if own_first {
            assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&own.secret)));
            assert!(core.set_pgp_secret_key(acct(&core, OTHER), Some(PGP_READER_SECRET)));
        } else {
            assert!(core.set_pgp_secret_key(acct(&core, OTHER), Some(PGP_READER_SECRET)));
            assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&own.secret)));
        }
        core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
        let then = READER_KEY_MADE + 3_600;
        let (content, signature) = pgp_signed(&core, account, None, then);
        let (_, emails) = pgp_signer(&content, &signature, PGP_READER_PUBLIC, then).expect("signed by the sample key");
        assert_eq!(emails, [ME.to_string()]);
        assert_eq!(pgp_signer(&content, &signature, own.public_armored.as_bytes(), then), None);
    }
}

#[test]
fn keys_that_name_the_address_and_cannot_sign_stop_the_message() {
    let (_dir, core, account) = fixture();
    let own = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&own.secret)));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let (id, raw, from) = claimed(&core, &draft(account, None));
    // Before any key at hand was made.
    let outcome = core.sign_for_sending(id, &raw, &from, READER_KEY_MADE - 86_400).unwrap();
    assert_eq!(outcome, SignedForSending::Failed(SigningFailure::KeyCannotSign));
}

/// A key whose primary key signs over ECDSA P-384, naming [`ME`], made
/// with rPGP (the app makes Ed25519 keys only).
///
/// Returns the secret key's bytes and the public key, armored.
fn p384_key() -> (Vec<u8>, String) {
    use pgp::composed::{KeyType, SecretKeyParamsBuilder};
    use pgp::crypto::ecc_curve::ECCCurve;
    use pgp::ser::Serialize;
    let mut params = SecretKeyParamsBuilder::default();
    params
        .key_type(KeyType::ECDSA(ECCCurve::P384))
        .can_certify(true)
        .can_sign(true)
        .primary_user_id(format!("<{ME}>"));
    let key = params.build().unwrap().generate(rand::thread_rng()).unwrap();
    let public = key.to_public_key().to_armored_string(Default::default()).unwrap();
    (key.to_bytes().unwrap(), public)
}

#[test]
fn a_key_that_needs_a_longer_digest_signs_with_it_and_says_so() {
    let (_dir, core, account) = fixture();
    let (secret, public) = p384_key();
    assert!(core.set_pgp_secret_key(acct(&core, ME), Some(&secret)));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let now = clock();
    let (id, raw, from) = claimed(&core, &draft(account, None));
    let SignedForSending::Signed(signed) = core.sign_for_sending(id, &raw, &from, now).unwrap() else {
        panic!("not signed")
    };
    let text = String::from_utf8_lossy(&signed).into_owned();
    assert!(text.contains("micalg=pgp-sha384"), "{text}");
    let Some(SignedMessage::Detached { kind: SignatureKind::Pgp, content, signature }) = signed_message(&signed) else {
        panic!("not PGP/MIME")
    };
    let (_, emails) = pgp_signer(&content, &signature, public.as_bytes(), now).expect("valid for a reader");
    assert_eq!(emails, [ME.to_string()]);
}

/// A key whose only signer is DSA, naming [`ME`], made with rPGP.
///
/// Returns the secret key's bytes.
fn dsa_key() -> Vec<u8> {
    use pgp::composed::{DsaKeySize, KeyType, SecretKeyParamsBuilder};
    use pgp::ser::Serialize;
    let mut params = SecretKeyParamsBuilder::default();
    params
        .key_type(KeyType::Dsa(DsaKeySize::B1024))
        .can_certify(true)
        .can_sign(true)
        .primary_user_id(format!("<{ME}>"));
    params.build().unwrap().generate(rand::thread_rng()).unwrap().to_bytes().unwrap()
}

/// No DSA signature is made (RFC 9580, section 12.5): a message from an
/// address only a DSA key names is not sent, and is not sent unsigned.
#[test]
fn a_message_only_a_dsa_key_could_sign_is_left_unsent() {
    let (_dir, core, account) = fixture();
    assert!(core.set_pgp_secret_keys(&[(acct(&core, ME), dsa_key())], true), "the key itself is read");
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Pgp), "its key names the address");
    let (id, raw, from) = claimed(&core, &draft(account, None));
    let outcome = core.sign_for_sending(id, &raw, &from, clock()).unwrap();
    assert_eq!(outcome, SignedForSending::Failed(SigningFailure::KeyCannotSign));
    assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Pgp), "still to be signed");
    assert_eq!(core.store().outgoing_raw(id).unwrap(), raw, "and unchanged");
}
