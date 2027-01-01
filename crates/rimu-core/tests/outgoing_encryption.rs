//! Encrypting outgoing mail: whose key is used, what stops a message that
//! cannot be encrypted, what the people it is for read, and what the server
//! is given of a draft. The keys are made here or are the samples' own; the
//! user's Keychain is not touched and nothing is sent.

use std::sync::Arc;
use std::time::Duration;

use rimu_core::{
    generate_pgp_key, Core, CoreError, Draft, EncryptedForSending, EncryptionFailure, EncryptionKind, EncryptionStatus,
    KeyWrap, OutgoingEncryption, OutgoingSigning, OwnPgpKey, PgpKeyOrigin, RecipientKey, RecipientKeyProblem,
    SenderKeyImport, SharedSmimeIdentity, SigningFailure, SigningStatus, SmimeIdentity, COULD_NOT_ENCRYPT,
    ENCRYPTED_PREVIEW,
};
use rimu_crypto::{autocrypt_field, PgpKey};
use rimu_mime::{no_extract, parse_message};
use rimu_model::{Address, DocId};
use rimu_store::{AccountId, DraftContent, Flags, Location, MailboxRole, OutboxId, StoredCertificate};
use rsa::pkcs8::DecodePrivateKey;
use rsa::{Pkcs1v15Encrypt, PrivateKey};
use zeroize::Zeroizing;

/// The user's address: the one the sample certificate names.
const ME: &str = "reader@rimu.example";
/// Two people the user writes to.
const ANNA: &str = "anna@petrova.example";
const TOMAS: &str = "tomas@ruiz.example";
/// The person the sample recipient certificates name.
const BO: &str = "bo@studio.example";

const SMIME_ME: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-reader.der");
const SMIME_ME_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-reader.key.der");
const SMIME_BO: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-recipient-rsa.der");
const SMIME_BO_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-recipient-rsa.key.der");
const SMIME_BO_CURVE: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-recipient-p256.der");
const SMIME_CHAINED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-recipient-chained.der");
const SMIME_BETWEEN: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-recipient-intermediate.der");
const SMIME_ROOT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-recipient-ca.der");
/// Tomás' key, which signs and encrypts and expired in 2020.
const TOMAS_EXPIRED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-recipient-expired.key");

/// A certificate with its private key held in memory.
struct TestIdentity {
    /// The certificate, DER.
    certificate: &'static [u8],
    /// Its private key.
    key: PrivateKey,
}

impl SmimeIdentity for TestIdentity {
    fn certificate(&self) -> &[u8] {
        self.certificate
    }

    fn unwrap_key(&self, _wrap: KeyWrap, wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        self.key.decrypt(Pkcs1v15Encrypt, wrapped).ok().map(Zeroizing::new)
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        Some(b"a cms object".to_vec())
    }
}

/// An identity of a sample certificate and its private key (PKCS #8, DER).
fn identity(certificate: &'static [u8], key: &[u8]) -> SharedSmimeIdentity {
    Arc::new(TestIdentity { certificate, key: PrivateKey::from_pkcs8_der(key).unwrap() })
}

/// The current time, Unix seconds.
fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// A core of somebody's with one account and its mailboxes.
struct Person {
    /// Keeps the data directory alive.
    dir: tempfile::TempDir,
    /// The core.
    core: Core,
    /// The account.
    account: AccountId,
}

impl Person {
    /// A person with an address and no keys, all of them read.
    fn new(email: &str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account(email, "").unwrap();
        core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
        core.set_pgp_keys_read(true);
        core.set_smime_identities(Vec::new());
        Self { dir, core, account }
    }

    /// A person with an OpenPGP key. Returns the key too.
    fn with_pgp(email: &str) -> (Self, OwnPgpKey) {
        let person = Self::new(email);
        let key = generate_pgp_key("", email).unwrap();
        assert!(person.core.set_pgp_secret_key(person.account, Some(&key.secret)));
        (person, key)
    }

    /// Store a message in one of the person's mailboxes, as sync does.
    fn receive(&self, name: &str, role: MailboxRole, uid: u32, raw: &[u8]) -> DocId {
        let mailbox = self.core.store().upsert_mailbox(self.account, name, Some(role)).unwrap();
        self.core.ingest(&Location { mailbox, uid, flags: Flags::default(), modseq: None }, raw).unwrap().doc_id
    }

    /// Get a mail from Anna, vouched for by the provider, that announces a
    /// key of hers.
    fn hear_from_anna(&self, uid: u32, date: &str, key: &OwnPgpKey) {
        let field = autocrypt_field(&public(key), ANNA, now() as u32).unwrap();
        let mail = format!(
            "Authentication-Results: mx.google.com;\r\n dkim=pass header.i=@petrova.example;\r\n \
             dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=petrova.example\r\n\
             From: Anna Petrova <{ANNA}>\r\nTo: {ME}\r\nSubject: Hello\r\nDate: {date}\r\n\
             Message-ID: <{uid}@petrova.example>\r\n{field}\r\nHello.\r\n"
        );
        self.receive("INBOX", MailboxRole::Inbox, uid, mail.as_bytes());
    }

    /// Add somebody's key from a file.
    fn add_key(&self, key: &[u8], email: &str) {
        assert_eq!(self.core.add_sender_key(key, email).unwrap(), SenderKeyImport::Added);
    }

    /// Queue a draft and claim it, as a send pass does. Returns its id and
    /// bytes.
    fn claimed(&self, draft: &Draft) -> (OutboxId, Vec<u8>) {
        let id = self.core.send(draft, Duration::ZERO).unwrap();
        assert!(self.core.store().claim_outgoing(id).unwrap());
        (id, self.core.store().outgoing_raw(id).unwrap())
    }

    /// Queue a draft and encrypt it as a send pass does. Returns the message
    /// to send.
    fn encrypted(&self, draft: &Draft) -> Vec<u8> {
        let (id, raw) = self.claimed(draft);
        match self.core.encrypt_for_sending(id, &raw, ME, now()).unwrap() {
            EncryptedForSending::Encrypted { raw, .. } => raw,
            other => panic!("not encrypted: {other:?}"),
        }
    }

    /// The subject and the text of a message as it is read, less the empty
    /// lines around the text.
    fn read(&self, doc: DocId) -> (String, String) {
        let parsed = parse_message(&self.core.readable_message(doc).unwrap(), &no_extract).unwrap();
        (parsed.subject, parsed.body_text.trim().to_string())
    }

    /// What the check says of one address.
    fn key_of(&self, address: &str) -> Result<RecipientKey, RecipientKeyProblem> {
        let check = self.core.check_encryption(self.account, None, &[address.to_string()]).unwrap().expect("a lock");
        check.recipients[0].key.clone()
    }
}

/// The public half of a key.
fn public(key: &OwnPgpKey) -> PgpKey {
    PgpKey::from_bytes(key.public_armored.as_bytes()).unwrap()
}

/// Somebody in a header.
fn someone(name: &str, email: &str) -> Address {
    Address { name: Some(name.to_string()).filter(|name| !name.is_empty()), email: Some(email.into()) }
}

/// A draft that is to go encrypted.
fn draft(account: AccountId, to: Vec<Address>) -> Draft {
    Draft {
        account,
        from: None,
        to,
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "The door".into(),
        markdown: "The code is **4471**.".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        adds_signature: None,
        encrypt: true,
        may_hold_original: false,
    }
}

/// Why queueing a draft was refused.
fn refusal(core: &Core, draft: &Draft) -> EncryptionFailure {
    match core.send(draft, Duration::ZERO) {
        Err(CoreError::CannotEncrypt(failure)) => failure,
        other => panic!("not refused: {other:?}"),
    }
}

/// Whether some bytes hold a text.
fn holds(raw: &[u8], text: &str) -> bool {
    String::from_utf8_lossy(raw).contains(text)
}

#[test]
fn everyone_reads_it_and_nobody_else_sees_the_subject() {
    let (me, my_key) = Person::with_pgp(ME);
    let (anna, anna_key) = Person::with_pgp(ANNA);
    let (tomas, tomas_key) = Person::with_pgp(TOMAS);
    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    me.add_key(tomas_key.public_armored.as_bytes(), TOMAS);
    let mut mail = draft(me.account, vec![someone("Anna Petrova", ANNA)]);
    mail.cc = vec![someone("", TOMAS)];
    let (id, readable) = me.claimed(&mail);
    assert_eq!(me.core.store().outgoing_encryption(id).unwrap(), Some(OutgoingEncryption::Pgp));
    let EncryptedForSending::Encrypted { raw, keys } = me.core.encrypt_for_sending(id, &readable, ME, now()).unwrap()
    else {
        panic!("not encrypted")
    };
    assert_eq!(
        keys,
        [(ANNA.to_string(), public(&anna_key).fingerprint()), (TOMAS.to_string(), public(&tomas_key).fingerprint())]
    );
    assert!(!holds(&raw, "The door") && !holds(&raw, "code is") && holds(&raw, "Subject: [...]\r\n"));
    assert!(holds(&raw, "Autocrypt: addr=reader@rimu.example"));
    // The Outbox keeps what can become a draft again.
    assert_eq!(me.core.store().outgoing_raw(id).unwrap(), readable);

    for reader in [&me, &anna, &tomas] {
        // The writer's own key needs no adding, and adding it does no harm.
        reader.add_key(my_key.public_armored.as_bytes(), ME);
        let doc = reader.receive("INBOX", MailboxRole::Inbox, 1, &raw);
        let status = reader.core.encryption_status(doc).unwrap();
        assert!(matches!(status, Some(EncryptionStatus::OpenedPgp { .. })), "{status:?}");
        assert_eq!(reader.read(doc), ("The door".to_string(), "The code is **4471**.".to_string()));
        let signed = reader.core.signing_status(doc).unwrap();
        assert!(matches!(&signed, Some(SigningStatus::PgpValid { signer, .. }) if signer == ME), "{signed:?}");
    }
    let (eve, _) = Person::with_pgp("eve@evil.example");
    let doc = eve.receive("INBOX", MailboxRole::Inbox, 1, &raw);
    assert!(matches!(eve.core.encryption_status(doc).unwrap(), Some(EncryptionStatus::NoKey { .. })));
}

#[test]
fn a_message_somebody_has_no_key_for_is_not_queued() {
    let (me, _) = Person::with_pgp(ME);
    let (_, anna_key) = Person::with_pgp(ANNA);
    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    let kind = EncryptionKind::Pgp;
    let both = draft(me.account, vec![someone("Anna", ANNA), someone("Tomás Ruiz", TOMAS)]);
    let missing = |problem| EncryptionFailure::Recipient { name: "Tomás Ruiz".into(), problem, kind };
    assert_eq!(refusal(&me.core, &both), missing(RecipientKeyProblem::NoKey));
    assert_eq!(missing(RecipientKeyProblem::NoKey).reason(), "No key for Tomás Ruiz");
    me.add_key(TOMAS_EXPIRED, TOMAS);
    assert_eq!(refusal(&me.core, &both), missing(RecipientKeyProblem::Expired));

    let mut hidden = draft(me.account, vec![someone("Anna", ANNA)]);
    hidden.bcc = vec![someone("", ANNA)];
    assert_eq!(refusal(&me.core, &hidden), EncryptionFailure::HasBcc);
    assert!(me.core.store().outbox(me.account).unwrap().is_empty(), "nothing was queued");
}

#[test]
fn keys_are_looked_up_again_when_the_message_goes() {
    let (me, _) = Person::with_pgp(ME);
    let (_, anna_key) = Person::with_pgp(ANNA);
    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    let (id, raw) = me.claimed(&draft(me.account, vec![someone("Anna Petrova", ANNA)]));
    // A run that has not read the user's keys leaves it waiting.
    me.core.set_pgp_secret_keys(&[], false);
    let waits = me.core.encrypt_for_sending(id, &raw, ME, now()).unwrap();
    assert_eq!(waits, EncryptedForSending::Failed(EncryptionFailure::Signing(SigningFailure::KeysNotRead)));
    // One that knows there is no key stops it.
    me.core.set_pgp_secret_keys(&[], true);
    let stops = me.core.encrypt_for_sending(id, &raw, ME, now()).unwrap();
    let own = EncryptionFailure::OwnKey { problem: RecipientKeyProblem::NoKey, kind: EncryptionKind::Pgp };
    assert_eq!(stops, EncryptedForSending::Failed(own));

    let key = generate_pgp_key("", ME).unwrap();
    assert!(me.core.set_pgp_secret_key(me.account, Some(&key.secret)));
    let database = rusqlite::Connection::open(me.dir.path().join("store").join("rimu.db")).unwrap();
    database.execute("DELETE FROM pgp_key_address", []).unwrap();
    let EncryptedForSending::Failed(failure) = me.core.encrypt_for_sending(id, &raw, ME, now()).unwrap() else {
        panic!("it went")
    };
    assert_eq!(failure.error_text(), format!("{COULD_NOT_ENCRYPT} No key for Anna Petrova"));
    assert!(failure.is_final());
}

#[test]
fn an_envelope_with_somebody_the_message_does_not_name_never_goes() {
    let (me, _) = Person::with_pgp(ME);
    let (_, anna_key) = Person::with_pgp(ANNA);
    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    let (id, raw) = me.claimed(&draft(me.account, vec![someone("", ANNA)]));
    let raw = String::from_utf8(raw).unwrap().replace(ANNA, "other@petrova.example");
    let outcome = me.core.encrypt_for_sending(id, raw.as_bytes(), ME, now()).unwrap();
    assert_eq!(outcome, EncryptedForSending::Failed(EncryptionFailure::HasBcc));
}

#[test]
fn the_check_says_where_a_key_came_from_and_when_it_is_a_new_one() {
    let (me, _) = Person::with_pgp(ME);
    assert_eq!(me.key_of(ANNA), Err(RecipientKeyProblem::NoKey));
    let keys = [0, 1, 2].map(|_| generate_pgp_key("Anna", ANNA).unwrap());
    let fingerprints = keys.each_ref().map(|key| public(key).fingerprint());
    let shown = |found: Result<RecipientKey, RecipientKeyProblem>| match found {
        Ok(RecipientKey::Pgp { fingerprint, origin, since, is_new }) => (fingerprint, origin, since, is_new),
        other => panic!("{other:?}"),
    };
    let from_mail = PgpKeyOrigin::SenderMail;
    me.hear_from_anna(1, "Thu, 12 Nov 2026 10:00:00 +0000", &keys[0]);
    assert_eq!(shown(me.key_of(ANNA)), (fingerprints[0].clone(), from_mail, Some(1_794_477_600), false));
    me.core.store().note_encrypted_to(&[(ANNA.into(), fingerprints[0].clone())], 1_794_500_000).unwrap();

    // Another key, in a later mail: told until mail went to it.
    me.hear_from_anna(2, "Mon, 28 Dec 2026 10:00:00 +0000", &keys[1]);
    assert_eq!(shown(me.key_of(ANNA)), (fingerprints[1].clone(), from_mail, Some(1_798_452_000), true));
    me.core.store().note_encrypted_to(&[(ANNA.into(), fingerprints[1].clone())], 1_798_500_000).unwrap();
    assert!(!shown(me.key_of(ANNA)).3);
    // An old mail that arrives late does not bring the first key back.
    me.hear_from_anna(3, "Fri, 13 Nov 2026 10:00:00 +0000", &keys[0]);
    assert_eq!(shown(me.key_of(ANNA)).0, fingerprints[1]);

    // The user's own choice of a file goes before both.
    me.add_key(keys[2].public_armored.as_bytes(), ANNA);
    let (fingerprint, origin, _, is_new) = shown(me.key_of(ANNA));
    assert_eq!((fingerprint, origin, is_new), (fingerprints[2].clone(), PgpKeyOrigin::File, false));
    // The user's own address needs no announcement.
    assert_eq!(shown(me.key_of("Reader@rimu.example")).1, PgpKeyOrigin::OwnKey);
}

#[test]
fn there_is_no_lock_without_a_key_of_ones_own() {
    let me = Person::new(ME);
    assert_eq!(me.core.check_encryption(me.account, None, &[ANNA.into()]).unwrap(), None);
    let (_, anna_key) = Person::with_pgp(ANNA);
    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    let problem = RecipientKeyProblem::NoKey;
    let own = EncryptionFailure::OwnKey { problem, kind: EncryptionKind::Pgp };
    assert_eq!(refusal(&me.core, &draft(me.account, vec![someone("", ANNA)])), own);
}

/// A person with the sample S/MIME certificate who knows Bo's.
fn with_certificates(bo: &StoredCertificate) -> Person {
    let me = Person::new(ME);
    me.core.set_smime_identities(vec![identity(SMIME_ME, SMIME_ME_KEY)]);
    me.core.trust_recipient_roots(vec![SMIME_ROOT.to_vec()]);
    me.core.store().save_smime_certificate(BO, bo, i64::MAX, 1).unwrap();
    me
}

/// A stored certificate with none between it and its root.
fn alone(certificate: &[u8]) -> StoredCertificate {
    StoredCertificate { certificate: certificate.to_vec(), intermediates: Vec::new() }
}

#[test]
fn mail_goes_encrypted_with_smime_too() {
    let me = with_certificates(&alone(SMIME_BO));
    assert!(matches!(me.key_of(BO), Ok(RecipientKey::Smime { issuer, .. }) if issuer == "Rimu Recipient Test CA"));
    let raw = me.encrypted(&draft(me.account, vec![someone("Bo", BO)]));
    assert!(!holds(&raw, "The door") && holds(&raw, "smime-type=enveloped-data"));
    let bo = Person::new(BO);
    bo.core.set_smime_identities(vec![identity(SMIME_BO, SMIME_BO_KEY)]);
    for reader in [&me, &bo] {
        let doc = reader.receive("INBOX", MailboxRole::Inbox, 1, &raw);
        let status = reader.core.encryption_status(doc).unwrap();
        assert!(matches!(status, Some(EncryptionStatus::OpenedSmime { .. })), "{status:?}");
        assert_eq!(reader.read(doc), ("The door".to_string(), "The code is **4471**.".to_string()));
        let text = reader.core.readable_message(doc).unwrap();
        assert!(holds(&text, "application/pkcs7-signature"), "signed inside");
    }
}

#[cfg(target_os = "macos")]
#[test]
fn a_certificate_must_be_trusted_with_what_is_known_of_its_issuers() {
    let me = with_certificates(&alone(SMIME_CHAINED));
    assert_eq!(me.key_of(BO), Err(RecipientKeyProblem::NotTrusted));
    let whole = StoredCertificate { certificate: SMIME_CHAINED.to_vec(), intermediates: vec![SMIME_BETWEEN.to_vec()] };
    me.core.store().save_smime_certificate(BO, &whole, i64::MAX, 2).unwrap();
    assert!(me.key_of(BO).is_ok());
    me.core.trust_recipient_roots(Vec::new());
    assert_eq!(me.key_of(BO), Err(RecipientKeyProblem::NotTrusted));
}

#[test]
fn a_certificate_for_another_address_is_not_used() {
    let me = with_certificates(&alone(SMIME_BO));
    me.core.store().save_smime_certificate(ANNA, &alone(SMIME_BO), i64::MAX, 1).unwrap();
    assert_eq!(me.key_of(ANNA), Err(RecipientKeyProblem::Unusable));
}

#[test]
fn ones_own_certificate_must_open_here_again() {
    let bo = Person::new(BO);
    bo.core.set_smime_identities(vec![identity(SMIME_BO_CURVE, SMIME_BO_KEY)]);
    let check = bo.core.check_encryption(bo.account, None, &[]).unwrap().unwrap();
    assert_eq!((check.kind, check.own_problem), (EncryptionKind::Smime, Some(RecipientKeyProblem::Unusable)));
    assert!(!check.covers_everyone());
}

#[test]
fn the_kind_that_covers_everyone_is_used_else_the_one_the_account_signs_with() {
    let me = with_certificates(&alone(SMIME_BO));
    let key = generate_pgp_key("", ME).unwrap();
    assert!(me.core.set_pgp_secret_key(me.account, Some(&key.secret)));
    let kind = |to: &[&str]| {
        let to: Vec<String> = to.iter().map(|address| address.to_string()).collect();
        me.core.check_encryption(me.account, None, &to).unwrap().unwrap().kind
    };
    assert_eq!(kind(&[BO]), EncryptionKind::Smime, "only a certificate is known");
    assert_eq!(kind(&[]), EncryptionKind::Pgp);
    let bo_key = generate_pgp_key("", BO).unwrap();
    me.add_key(bo_key.public_armored.as_bytes(), BO);
    assert_eq!(kind(&[BO]), EncryptionKind::Pgp);
    me.core.set_sign_outgoing(me.account, Some(OutgoingSigning::Smime)).unwrap();
    assert_eq!(kind(&[BO]), EncryptionKind::Smime);
}

#[test]
fn encrypted_mail_is_signed_inside_whatever_the_account_does() {
    let (me, _) = Person::with_pgp(ME);
    let (_, anna_key) = Person::with_pgp(ANNA);
    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    me.core.set_sign_outgoing(me.account, Some(OutgoingSigning::Pgp)).unwrap();
    let (id, _) = me.claimed(&draft(me.account, vec![someone("", ANNA)]));
    assert_eq!(me.core.store().outgoing_signing(id).unwrap(), None, "no second signature outside");
}

#[test]
fn all_mail_carries_the_senders_public_key() {
    let (me, key) = Person::with_pgp(ME);
    let mut plain = draft(me.account, vec![someone("", ANNA)]);
    plain.encrypt = false;
    let (id, raw) = me.claimed(&plain);
    assert_eq!(me.core.encrypt_for_sending(id, &raw, ME, now()).unwrap(), EncryptedForSending::AsItIs);
    let found = rimu_crypto::autocrypt_key(&rimu_mime::autocrypt_headers(&raw), ME).expect("the key");
    assert_eq!(found.key.fingerprint(), public(&key).fingerprint());

    let without = Person::new(ME);
    let (_, raw) = without.claimed(&Draft { account: without.account, ..plain });
    assert!(rimu_mime::autocrypt_headers(&raw).is_empty());
}

#[test]
fn a_cancelled_message_is_a_draft_with_its_lock_closed() {
    let (me, _) = Person::with_pgp(ME);
    let (_, anna_key) = Person::with_pgp(ANNA);
    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    let hour = Duration::from_secs(3_600);
    let id = me.core.send(&draft(me.account, vec![someone("", ANNA)]), hour).unwrap();
    let saved = me.core.outgoing_to_draft(id).unwrap().unwrap();
    let content = me.core.store().draft(saved).unwrap();
    assert!(content.encrypt && content.markdown.contains("4471"));
    // Undo queues it encrypted again, also when the key is gone by then: it
    // stops in the Outbox rather than going readable.
    let database = rusqlite::Connection::open(me.dir.path().join("store").join("rimu.db")).unwrap();
    database.execute("DELETE FROM pgp_key_address", []).unwrap();
    let again = me.core.send_cancelled_again(saved, hour).unwrap();
    assert_eq!(me.core.store().outgoing_encryption(again).unwrap(), Some(OutgoingEncryption::Pgp));
}

#[test]
fn a_message_that_may_hold_an_original_says_so_to_its_draft_and_to_nobody_else() {
    let (me, _) = Person::with_pgp(ME);
    let (anna, anna_key) = Person::with_pgp(ANNA);
    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    for (uid, may_hold_original) in [(1, true), (2, false)] {
        let mail = Draft { may_hold_original, ..draft(me.account, vec![someone("Anna Petrova", ANNA)]) };
        let id = me.core.send(&mail, Duration::from_secs(60)).unwrap();
        let saved = me.core.outgoing_to_draft(id).unwrap().expect("a draft");
        assert_eq!(me.core.store().draft(saved).unwrap().may_hold_original, may_hold_original);
        // Undo of Cancel queues it again, and Cancel takes it back again.
        let id = me.core.send_cancelled_again(saved, Duration::from_secs(60)).unwrap();
        let saved = me.core.outgoing_to_draft(id).unwrap().expect("a draft");
        assert_eq!(me.core.store().draft(saved).unwrap().may_hold_original, may_hold_original);

        let raw = me.encrypted(&mail);
        let doc = anna.receive("INBOX", MailboxRole::Inbox, uid, &raw);
        let read = anna.core.readable_message(doc).unwrap();
        assert!(holds(&read, "Subject: The door") && !holds(&read, "X-Rimu-"), "{}", String::from_utf8_lossy(&read));
    }
}

#[test]
fn a_reply_to_encrypted_mail_is_encrypted_with_the_original_when_everyone_has_a_key() {
    let (me, my_key) = Person::with_pgp(ME);
    let (anna, anna_key) = Person::with_pgp(ANNA);
    anna.add_key(my_key.public_armored.as_bytes(), ME);
    let mut mail = draft(anna.account, vec![someone("", ME)]);
    mail.cc = vec![someone("", TOMAS)];
    let (_, tomas_key) = Person::with_pgp(TOMAS);
    anna.add_key(tomas_key.public_armored.as_bytes(), TOMAS);
    let (id, raw) = anna.claimed(&mail);
    let EncryptedForSending::Encrypted { raw, .. } = anna.core.encrypt_for_sending(id, &raw, ANNA, now()).unwrap()
    else {
        panic!("not encrypted")
    };
    let doc = me.receive("INBOX", MailboxRole::Inbox, 1, &raw);

    // Nobody's key is known: as before, without what was inside.
    let open = me.core.reply_draft(doc, false).unwrap();
    assert_eq!((open.encrypt, open.quoted, open.subject.as_str()), (false, None, "Re: Encrypted message"));

    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    let locked = me.core.reply_draft(doc, false).unwrap();
    assert_eq!((locked.encrypt, locked.subject.as_str()), (true, "Re: The door"));
    assert!(locked.quoted.is_some_and(|quoted| quoted.text.contains("4471")));

    // A reply to all goes to Tomás too, who has no key here yet.
    let all = me.core.reply_draft(doc, true).unwrap();
    assert_eq!((all.encrypt, all.quoted), (false, None));
    me.add_key(tomas_key.public_armored.as_bytes(), TOMAS);
    assert!(me.core.reply_draft(doc, true).unwrap().encrypt);

    // A forward goes to somebody not known yet.
    let forward = me.core.forward_draft(doc).unwrap();
    assert_eq!((forward.encrypt, forward.quoted), (false, None));

    // Without a key of one's own there is nothing to encrypt with, and an
    // ordinary message is answered as it came.
    let plain =
        me.receive("INBOX", MailboxRole::Inbox, 2, format!("From: {ANNA}\r\nTo: {ME}\r\n\r\nHi\r\n").as_bytes());
    assert!(!me.core.reply_draft(plain, false).unwrap().encrypt);
    me.core.set_pgp_secret_key(me.account, None);
    let without = me.core.reply_draft(doc, false).unwrap();
    assert_eq!((without.encrypt, without.quoted), (false, None));
}

/// Save a draft that is to go encrypted and return the message for the
/// server's Drafts mailbox.
fn saved_for_server(person: &Person) -> Option<Vec<u8>> {
    let content = DraftContent {
        account: person.account,
        from: None,
        to: vec![ANNA.into()],
        cc: Vec::new(),
        bcc: vec!["hidden@example.test".into()],
        subject: "The door".into(),
        markdown: "The code is **4471**.".into(),
        in_reply_to: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: true,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = person.core.store().save_draft(None, &content, now()).unwrap();
    person.core.saved_draft_message(id, person.account, "rimu-draft-1@rimu.example").unwrap().map(|(raw, _)| raw)
}

#[test]
fn a_draft_with_its_lock_closed_leaves_encrypted_to_its_writer_or_not_at_all() {
    assert_eq!(saved_for_server(&Person::new(ME)), None, "no key to encrypt it to");
    let with_certificate = Person::new(ME);
    with_certificate.core.set_smime_identities(vec![identity(SMIME_ME, SMIME_ME_KEY)]);
    let (with_key, _) = Person::with_pgp(ME);
    for person in [with_key, with_certificate] {
        let raw = saved_for_server(&person).unwrap();
        assert!(!holds(&raw, "code is") && !holds(&raw, "The door") && holds(&raw, "rimu-draft-1@rimu.example"));
        assert!(!holds(&raw, "hidden@example.test") && !holds(&raw, "Bcc:"), "{}", String::from_utf8_lossy(&raw));
        // Another Mac with the key goes on writing it; one without leaves it.
        let copy = String::from_utf8(raw).unwrap().replace("rimu-draft-1@", "rimu-draft-2@");
        let there = person.receive("Drafts", MailboxRole::Drafts, 7, copy.as_bytes());
        let opened = person.core.edit_draft_message(there).unwrap().unwrap();
        let content = person.core.store().draft(opened).unwrap();
        assert_eq!((content.subject.as_str(), content.encrypt), ("The door", true));
        assert_eq!((content.to, content.bcc), (vec![ANNA.to_string()], vec!["hidden@example.test".to_string()]));
        assert!(content.markdown.contains("The code is **4471**."), "{}", content.markdown);
        let other = Person::new(ME);
        let there = other.receive("Drafts", MailboxRole::Drafts, 7, copy.as_bytes());
        assert_eq!(other.core.edit_draft_message(there).unwrap(), None);
    }
}

#[test]
fn the_copy_in_sent_says_nothing_until_encrypted_mail_is_searched() {
    let (me, _) = Person::with_pgp(ME);
    let (_, anna_key) = Person::with_pgp(ANNA);
    me.add_key(anna_key.public_armored.as_bytes(), ANNA);
    me.core.store().upsert_mailbox(me.account, "Sent", Some(MailboxRole::Sent)).unwrap();
    let (id, raw) = me.claimed(&draft(me.account, vec![someone("", ANNA)]));
    let EncryptedForSending::Encrypted { raw, .. } = me.core.encrypt_for_sending(id, &raw, ME, now()).unwrap() else {
        panic!("not encrypted")
    };
    assert!(me.core.file_sent_locally(me.account, id, &raw).unwrap());
    let database = rusqlite::Connection::open(me.dir.path().join("store").join("rimu.db")).unwrap();
    let filed: i64 = database.query_row("SELECT id FROM message", [], |row| row.get(0)).unwrap();
    let row = || me.core.store().summaries(&[filed as DocId]).unwrap().remove(0);
    assert_eq!((row().subject.as_str(), row().preview.as_str()), ("[...]", ENCRYPTED_PREVIEW));
    me.core.set_search_encrypted_mail(true).unwrap();
    assert_eq!(row().subject, "The door");
}

#[test]
fn every_failure_says_why() {
    let mut failures = vec![EncryptionFailure::HasBcc, EncryptionFailure::Failed];
    for kind in [EncryptionKind::Pgp, EncryptionKind::Smime] {
        for problem in RecipientKeyProblem::ALL {
            failures.push(EncryptionFailure::Recipient { name: "Anna".into(), problem, kind });
            failures.push(EncryptionFailure::OwnKey { problem, kind });
        }
    }
    failures.extend(SigningFailure::ALL.map(EncryptionFailure::Signing));
    for failure in failures {
        assert!(!failure.reason().is_empty() && failure.error_text().starts_with(COULD_NOT_ENCRYPT));
        let waits = matches!(
            failure,
            EncryptionFailure::Signing(SigningFailure::KeysNotRead | SigningFailure::CertificatesNotRead)
        );
        assert_eq!(failure.is_final(), !waits, "{failure:?}");
    }
}
