//! Signing outgoing mail, the follow-up review at a99a8f0: a lookup of
//! keys or certificates that was not complete is never taken for "none",
//! a message signed before migration 0045 keeps its signing through
//! Cancel and Undo, and a queued message has one sender. The keys are
//! made here or are the samples' own; the user's Keychain is not touched.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use rimu_core::{
    generate_pgp_key, Core, CoreError, CredentialLookup, Draft, KeyWrap, OutgoingSigning, SharedSmimeIdentity,
    SignedForSending, SmimeIdentity,
};
use rimu_mime::{parse_message, signed_message, SignatureKind, SignedMessage};
use rimu_model::Address;
use rimu_store::{AccountId, OutboxId};
use zeroize::Zeroizing;

const SMIME_READER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-reader.der");

/// The account's address: the one the sample certificate names.
const ME: &str = "reader@rimu.example";

/// A second sending address of the account, with no key or certificate.
const ALIAS: &str = "billing@rimu.example";

/// A time the sample certificate is valid at (15 January 2027).
const NOW: i64 = 1_800_000_000;

/// The sample certificate with a stand-in for its private key.
struct TestIdentity;

impl SmimeIdentity for TestIdentity {
    fn certificate(&self) -> &[u8] {
        SMIME_READER
    }

    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        Some(b"a cms object".to_vec())
    }
}

/// The sample certificate as an identity.
fn certificate() -> SharedSmimeIdentity {
    Arc::new(TestIdentity)
}

/// A core with one account that has a second sending address, as a run
/// of the app that read its keys and certificates and found none.
fn fixture() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account(ME, "Reader").unwrap();
    core.store().add_sender_address(account, ALIAS, "Billing").unwrap();
    assert!(core.set_pgp_secret_keys(&[], true));
    core.set_smime_identities(Vec::new());
    (dir, core, account)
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

/// Whether an answer about signing says the lookup could not tell.
fn is_unavailable<T: std::fmt::Debug>(answer: &Result<T, CoreError>, way: OutgoingSigning) -> bool {
    matches!(answer, Err(CoreError::SigningUnavailable(w)) if *w == way)
}

// Finding 1: an incomplete lookup is a failed one.

#[test]
fn stored_bytes_that_are_not_a_key_make_the_lookup_incomplete() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    // The store was read without an error, and what it holds for the
    // account is not a key (a damaged item, a form this version cannot
    // read).
    let complete = core.set_pgp_secret_keys(&[(ME.to_string(), b"not a key".to_vec())], true);
    assert!(!complete);
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Failed);
    assert!(is_unavailable(&core.signs_from(account, None), OutgoingSigning::Pgp));
    assert!(is_unavailable(&core.send(&draft(account, None), Duration::ZERO), OutgoingSigning::Pgp));
    assert!(core.store().waiting_outgoing().unwrap().is_empty(), "nothing waits to go out unsigned");

    // A good key for one account beside unreadable bytes for another:
    // the good one signs, and "none" is still not settled for the rest.
    let key = generate_pgp_key("Reader", ME).unwrap();
    let stored = [(ME.to_string(), key.secret.clone()), ("other@rimu.example".to_string(), b"junk".to_vec())];
    assert!(!core.set_pgp_secret_keys(&stored, true));
    assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Pgp));
    assert!(is_unavailable(&core.signs_from(account, Some(ALIAS)), OutgoingSigning::Pgp));

    // Read in full, the alias is known to have no key and goes unsigned.
    assert!(core.set_pgp_secret_keys(&[(ME.to_string(), key.secret)], true));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);
}

#[test]
fn one_key_rejected_later_takes_the_lookup_back_to_failed() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let key = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_keys(&[(ME.to_string(), key.secret)], true));
    // The account's key is replaced by bytes the core cannot take: the
    // old key is gone and the core no longer knows all the keys.
    assert!(!core.set_pgp_secret_key(ME, Some(b"not a key")));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Failed);
    assert!(is_unavailable(&core.send(&draft(account, None), Duration::ZERO), OutgoingSigning::Pgp));
    assert!(core.store().waiting_outgoing().unwrap().is_empty());
    // Taking a key away on purpose is not a failed read.
    assert!(core.set_pgp_secret_keys(&[], true));
    assert!(!core.set_pgp_secret_key(ME, None));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);
}

#[test]
fn a_keychain_identity_that_could_not_be_read_makes_the_lookup_incomplete() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    // The search worked; one mail identity was read (it names the
    // account's address) and another could not be.
    core.set_smime_identities_read(vec![certificate()], false);
    assert_eq!(core.smime_identities_lookup(), CredentialLookup::Failed);
    assert_eq!(core.signs_from(account, None).unwrap(), Some(OutgoingSigning::Smime));
    // The unreadable one may be the alias's: its mail is not queued unsigned.
    assert!(is_unavailable(&core.signs_from(account, Some(ALIAS)), OutgoingSigning::Smime));
    assert!(is_unavailable(&core.send(&draft(account, Some(ALIAS)), Duration::ZERO), OutgoingSigning::Smime));
    assert!(core.store().waiting_outgoing().unwrap().is_empty());
    // After a search in which everything was read, the alias has none.
    core.set_smime_identities_read(vec![certificate()], true);
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);
}

#[test]
fn a_refresh_that_fails_is_never_seen_as_a_complete_lookup_that_found_nothing() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    core.set_smime_identities(vec![certificate()]);
    let core = Arc::new(core);
    let stop = Arc::new(AtomicBool::new(false));
    // The Keychain is read again and again: the read fails, then works.
    let refresher = {
        let (core, stop) = (Arc::clone(&core), Arc::clone(&stop));
        std::thread::spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                core.set_smime_identities_read(Vec::new(), false);
                core.set_smime_identities_read(vec![certificate()], true);
            }
        })
    };
    // Meanwhile mail is queued. Whatever moment it meets, the answer is
    // "signed" or "cannot tell", never "unsigned".
    for _ in 0..3_000 {
        match core.signs_from(account, None) {
            Ok(Some(OutgoingSigning::Smime)) | Err(CoreError::SigningUnavailable(OutgoingSigning::Smime)) => {}
            other => panic!("the account's mail was judged unsigned during a failed refresh: {other:?}"),
        }
    }
    for _ in 0..40 {
        match core.send(&draft(account, None), Duration::ZERO) {
            Ok(id) => assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Smime)),
            Err(CoreError::SigningUnavailable(OutgoingSigning::Smime)) => {}
            Err(other) => panic!("{other:?}"),
        }
    }
    stop.store(true, Ordering::Relaxed);
    refresher.join().unwrap();
}

#[test]
fn replacing_all_pgp_keys_is_one_step_for_a_reader() {
    let (_dir, core, account) = fixture();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let key = generate_pgp_key("Reader", ME).unwrap();
    let stored = vec![(ME.to_string(), key.secret)];
    assert!(core.set_pgp_secret_keys(&stored, true));
    let core = Arc::new(core);
    let stop = Arc::new(AtomicBool::new(false));
    let refresher = {
        let (core, stop) = (Arc::clone(&core), Arc::clone(&stop));
        std::thread::spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                // A read in which the store failed, then one that worked.
                core.set_pgp_secret_keys(&[], false);
                core.set_pgp_secret_keys(&stored, true);
            }
        })
    };
    for _ in 0..3_000 {
        match core.signs_from(account, None) {
            Ok(Some(OutgoingSigning::Pgp)) | Err(CoreError::SigningUnavailable(OutgoingSigning::Pgp)) => {}
            other => panic!("judged unsigned while the keys were being read again: {other:?}"),
        }
    }
    stop.store(true, Ordering::Relaxed);
    refresher.join().unwrap();
}

// Finding 4: messages signed before migration 0045.

/// Queue a draft, claim it and sign it, then let the server refuse it:
/// a signed message waiting in the Outbox for a retry.
fn signed_and_refused(core: &Core, account: AccountId) -> OutboxId {
    let id = core.send(&draft(account, None), Duration::ZERO).unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    let raw = core.store().outgoing_raw(id).unwrap();
    let outcome = core.sign_for_sending(id, &raw, ME, NOW.max(now())).unwrap();
    assert!(matches!(outcome, SignedForSending::Signed(_)), "{outcome:?}");
    assert!(core.store().fail_outgoing(id, "550 5.7.1 refused", true).unwrap());
    id
}

/// The clock of this run, Unix seconds.
fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// Leave the outbox rows as a store of schema 44 has them after the
/// upgrade: a signed entry has `sign` cleared and nothing in `signed_as`,
/// which that version did not write and migration 0045 cannot fill in.
fn as_upgraded_from_schema_44(dir: &std::path::Path) {
    let db = rusqlite::Connection::open(dir.join("store").join("rimu.db")).unwrap();
    db.execute("UPDATE outbox SET signed_as = NULL", []).unwrap();
}

#[test]
fn a_message_signed_before_the_upgrade_keeps_its_signing_through_cancel_and_undo() {
    for way in OutgoingSigning::ALL {
        let (dir, core, account) = fixture();
        match way {
            OutgoingSigning::Smime => core.set_smime_identities(vec![certificate()]),
            OutgoingSigning::Pgp => {
                let key = generate_pgp_key("Reader", ME).unwrap();
                assert!(core.set_pgp_secret_keys(&[(ME.to_string(), key.secret)], true));
            }
        }
        core.set_sign_outgoing(account, Some(way)).unwrap();
        let signed = signed_and_refused(&core, account);
        // A genuinely unsigned message beside it, queued before signing was on.
        core.set_sign_outgoing(account, None).unwrap();
        let plain = core.send(&draft(account, None), Duration::from_secs(600)).unwrap();
        as_upgraded_from_schema_44(dir.path());
        assert_eq!(core.store().outgoing_signing(signed).unwrap(), None, "as that version left it");

        // Cancel, then Undo, with signing off by now.
        let saved = core.outgoing_to_draft(signed).unwrap().expect("moved to Drafts");
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), Some(Some(way)), "read from the message itself");
        let again = core.send_cancelled_again(&draft(account, None), saved, Duration::ZERO).unwrap();
        assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(way), "{way:?}: it comes back to be signed");

        // What then goes to the server is signed.
        assert!(core.store().claim_outgoing(again).unwrap());
        let raw = core.store().outgoing_raw(again).unwrap();
        let SignedForSending::Signed(sent) = core.sign_for_sending(again, &raw, ME, NOW.max(now())).unwrap() else {
            panic!("{way:?}: not signed")
        };
        let kind = match way {
            OutgoingSigning::Smime => SignatureKind::Smime,
            OutgoingSigning::Pgp => SignatureKind::Pgp,
        };
        assert!(matches!(signed_message(&sent), Some(SignedMessage::Detached { kind: k, .. }) if k == kind));
        let text = String::from_utf8_lossy(&sent).into_owned();
        assert!(text.contains("Subject: Invoice\r\n") && text.contains("right"), "the message itself survived: {text}");

        // The unsigned control stays unsigned, even with signing on again.
        let saved = core.outgoing_to_draft(plain).unwrap().expect("moved to Drafts");
        assert_eq!(core.store().draft_cancelled_sign(saved).unwrap(), Some(None));
        core.set_sign_outgoing(account, Some(way)).unwrap();
        let again = core.send_cancelled_again(&draft(account, None), saved, Duration::ZERO).unwrap();
        assert_eq!(core.store().outgoing_signing(again).unwrap(), None);
    }
}

// Finding 7: one sender for the header, the envelope and the decision.

#[test]
fn the_header_the_envelope_and_the_signing_decision_agree_while_the_default_changes() {
    let (_dir, core, account) = fixture();
    // The account's own address has a certificate and the alias has not,
    // so the decision shows which address it was made for.
    core.set_smime_identities(vec![certificate()]);
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let core = Arc::new(core);
    let stop = Arc::new(AtomicBool::new(false));
    let switcher = {
        let (core, stop) = (Arc::clone(&core), Arc::clone(&stop));
        std::thread::spawn(move || {
            while !stop.load(Ordering::Relaxed) {
                core.store().set_default_sender(account, ALIAS).unwrap();
                core.store().set_default_sender(account, ME).unwrap();
            }
        })
    };
    let mut seen = std::collections::HashSet::new();
    for _ in 0..60 {
        // No address chosen: the default, whichever it is at that moment.
        let id = core.send(&draft(account, None), Duration::ZERO).unwrap();
        let item = core.store().outgoing(id).unwrap().unwrap();
        let raw = core.store().outgoing_raw(id).unwrap();
        let from = parse_message(&raw, &rimu_mime::no_extract).unwrap().from.first().and_then(|address| address.email.clone()).unwrap();
        assert_eq!(from, item.mail_from, "From and the envelope sender are one address");
        let expected = (item.mail_from == ME).then_some(OutgoingSigning::Smime);
        assert_eq!(core.store().outgoing_signing(id).unwrap(), expected, "decided for {}", item.mail_from);
        seen.insert(item.mail_from);
    }
    stop.store(true, Ordering::Relaxed);
    switcher.join().unwrap();
    assert!(!seen.is_empty());
}

// Fourth round, 1c: an account added after the keys were read.

#[test]
fn an_account_added_after_the_keys_were_read_is_not_judged_before_its_store_is_read() {
    let (_dir, core, first) = fixture();
    // The app read the one account there was: complete, no keys.
    assert!(core.set_pgp_secret_keys_of(&[], &[ME.to_string()]));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);

    // An account is added; its key store (which may hold a key from an
    // earlier time the account was here) has not been read.
    const NEW: &str = "new@rimu.example";
    let added = core.store().add_account(NEW, "New").unwrap();
    core.set_sign_outgoing(added, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::NotDone);
    assert!(is_unavailable(&core.signs_from(added, None), OutgoingSigning::Pgp));
    assert!(is_unavailable(&core.send(&draft(added, None), Duration::ZERO), OutgoingSigning::Pgp));
    assert!(core.store().waiting_outgoing().unwrap().is_empty(), "nothing is queued unsigned");

    // A batch that was read before the account existed and arrives now
    // does not make the lookup complete either.
    assert!(!core.set_pgp_secret_keys_of(&[], &[ME.to_string()]));
    assert!(is_unavailable(&core.send(&draft(added, None), Duration::ZERO), OutgoingSigning::Pgp));

    // A read in which the new account's store failed: still not settled.
    assert!(!core.set_pgp_secret_keys_of(&[], &[ME.to_string()]));
    assert!(is_unavailable(&core.signs_from(added, None), OutgoingSigning::Pgp));

    // The read that covers it finds its key: the first message is signed.
    let key = generate_pgp_key("New", NEW).unwrap();
    assert!(core.set_pgp_secret_keys_of(&[(NEW.to_string(), key.secret)], &[ME.to_string(), NEW.to_string()]));
    let id = core.send(&draft(added, None), Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Pgp));
    // And the first account, which has none, is known to have none.
    core.set_sign_outgoing(first, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.signs_from(first, None).unwrap(), None);
}

#[test]
fn a_key_set_for_one_account_settles_that_account() {
    let (_dir, core, _first) = fixture();
    assert!(core.set_pgp_secret_keys_of(&[], &[ME.to_string()]));
    const NEW: &str = "new@rimu.example";
    let added = core.store().add_account(NEW, "New").unwrap();
    core.set_sign_outgoing(added, Some(OutgoingSigning::Pgp)).unwrap();
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::NotDone);
    // Generate or Import for the new account: its store is known now.
    let key = generate_pgp_key("New", NEW).unwrap();
    assert!(core.set_pgp_secret_key(NEW, Some(&key.secret)));
    assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Complete);
    assert_eq!(core.signs_from(added, None).unwrap(), Some(OutgoingSigning::Pgp));
}

// Fourth round, 1d: an internationalized address in a certificate.

/// An identity made of a certificate, for the addresses the certificate
/// names; it signs with a stand-in.
struct CertificateIdentity(Vec<u8>);

impl SmimeIdentity for CertificateIdentity {
    fn certificate(&self) -> &[u8] {
        &self.0
    }

    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        Some(b"a cms object".to_vec())
    }
}

/// An identity made of a certificate and the addresses it is said to be
/// for, as one from the Keychain; it signs with a stand-in.
struct NamedIdentity {
    /// The certificate, DER.
    certificate: Vec<u8>,
    /// The addresses it reports, whatever the certificate says here.
    addresses: Vec<String>,
}

impl SmimeIdentity for NamedIdentity {
    fn certificate(&self) -> &[u8] {
        &self.certificate
    }

    fn mail_addresses(&self) -> Vec<String> {
        self.addresses.clone()
    }

    fn unwrap_key(&self, _wrap: KeyWrap, _wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        Some(b"a cms object".to_vec())
    }
}

#[test]
fn mail_from_an_internationalized_address_its_certificate_names_is_signed() {
    const REMI: &str = "rémi@rimu.example";
    let (_dir, core, account) = fixture();
    core.store().add_sender_address(account, REMI, "Rémi").unwrap();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let utf8 = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-utf8.der").to_vec();
    let identity: SharedSmimeIdentity = Arc::new(CertificateIdentity(utf8));
    core.set_smime_identities(vec![identity]);

    assert_eq!(core.signs_from(account, Some(REMI)).unwrap(), Some(OutgoingSigning::Smime));
    let id = core.send(&draft(account, Some(REMI)), Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Smime));
    assert!(core.store().claim_outgoing(id).unwrap());
    let raw = core.store().outgoing_raw(id).unwrap();
    let outcome = core.sign_for_sending(id, &raw, REMI, NOW).unwrap();
    assert!(matches!(outcome, SignedForSending::Signed(_)), "{outcome:?}");
    // The controls: an address no certificate names goes unsigned after
    // this complete lookup, as before.
    assert_eq!(core.signs_from(account, Some(ALIAS)).unwrap(), None);
}

// Fourth round, 1e: an address only the system could read.

/// The certificate of `smime-signer-ok.der` with its subject alternative
/// names made undecodable: read here, it names nobody.
fn certificate_with_unreadable_names() -> Vec<u8> {
    let mut der = include_bytes!("../../rimu-crypto/tests/fixtures/smime-signer-ok.der").to_vec();
    let oid = [0x06, 0x03, 0x55, 0x1d, 0x11, 0x04];
    let at = der.windows(oid.len()).position(|window| window == oid).expect("the extension") + oid.len();
    assert_eq!(der[at + 1], 0x30);
    der[at + 1] = 0x31;
    der
}

#[test]
fn an_address_only_the_system_could_read_selects_its_identity() {
    const KNOWN: &str = "signer@rimu.example";
    let (_dir, core, account) = fixture();
    core.store().add_sender_address(account, KNOWN, "Signer").unwrap();
    core.set_sign_outgoing(account, Some(OutgoingSigning::Smime)).unwrap();
    let certificate = certificate_with_unreadable_names();
    // Read here, the certificate names nobody: an identity that only
    // has the certificate to go by is for no address.
    core.set_smime_identities(vec![Arc::new(CertificateIdentity(certificate.clone()))]);
    assert_eq!(core.signs_from(account, Some(KNOWN)).unwrap(), None);
    // As the Keychain search hands it over: the address the system
    // recovered, and a lookup that is not complete.
    let identity: SharedSmimeIdentity =
        Arc::new(NamedIdentity { certificate, addresses: vec![KNOWN.to_string()] });
    core.set_smime_identities_read(vec![identity], false);

    // The known address: decided at queueing, and signed at the handoff.
    assert_eq!(core.signs_from(account, Some(KNOWN)).unwrap(), Some(OutgoingSigning::Smime));
    let id = core.send(&draft(account, Some(KNOWN)), Duration::ZERO).unwrap();
    assert_eq!(core.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Smime));
    assert!(core.store().claim_outgoing(id).unwrap());
    let raw = core.store().outgoing_raw(id).unwrap();
    let outcome = core.sign_for_sending(id, &raw, KNOWN, NOW).unwrap();
    assert!(matches!(outcome, SignedForSending::Signed(_)), "{outcome:?}");
    assert_eq!(core.smime_certificate(KNOWN).map(|own| own.issuer), Some("Rimu Signer Test".to_string()));

    // Validity and usage still come from the certificate: after it ran out it signs nothing.
    let later = core.send(&draft(account, Some(KNOWN)), Duration::ZERO).unwrap();
    assert!(core.store().claim_outgoing(later).unwrap());
    let raw = core.store().outgoing_raw(later).unwrap();
    let outcome = core.sign_for_sending(later, &raw, KNOWN, 1_900_000_000).unwrap();
    assert_eq!(outcome, SignedForSending::Failed(rimu_core::SigningFailure::CertificateExpired));

    // An address nobody could read stays blocked while the lookup is incomplete.
    assert!(is_unavailable(&core.signs_from(account, Some(ALIAS)), OutgoingSigning::Smime));
    assert!(is_unavailable(&core.send(&draft(account, Some(ALIAS)), Duration::ZERO), OutgoingSigning::Smime));
}
