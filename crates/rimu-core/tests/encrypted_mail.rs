//! End-to-end tests for encrypted mail: store the sample messages of
//! `rimu-crypto` the way sync does, hand the core the reader's test keys
//! and read the messages. The keys are the samples' own and protect
//! nothing; the user's Keychain is not touched.

use std::collections::BTreeMap;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};

use rimu_core::{
    generate_pgp_key, import_pgp_key, Core, EncryptionKind, EncryptionStatus, KeyWrap, PgpImportError, RemoteState,
    SenderTrust, SharedSmimeIdentity, SigningStatus, SigningUnchecked, SmimeIdentity, SystemSearchDoc,
    ENCRYPTED_PREVIEW,
};
use rimu_model::DocId;
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole, MessageSummary};
use rsa::pkcs8::DecodePrivateKey;
use rsa::{Oaep, Pkcs1v15Encrypt, PrivateKey};
use zeroize::Zeroizing;

#[path = "../../rimu-crypto/tests/forge/mod.rs"]
mod forge;

const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");
const LOCKED_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-locked.secret.asc");
const PGP_AUTOCRYPT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-autocrypt.eml");
const PGP_ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted.eml");
const PGP_UNSIGNED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted-unsigned.eml");
const PGP_MIME_SIGNED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted-mime-signed.eml");
const PGP_FOR_LOCKED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted-locked.eml");
const PGP_FOR_OTHER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted-other.eml");
const PGP_HTML: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted-html.eml");
const SMIME_ROOT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-ca.der");
const SMIME_READER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-reader.der");
const SMIME_READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-reader.key.der");
const SMIME_ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-encrypted.eml");
const SMIME_FOR_OTHER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-encrypted-other.eml");
const SMIME_HTML: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-encrypted-html.eml");
const SMIME_HTML_GCM: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-encrypted-html-gcm.eml");

/// Gmail's word that a message came from petrova.example.
const VOUCHED: &str =
    "Authentication-Results: mx.google.com;\r\n       dkim=pass header.i=@petrova.example;\r\n       \
     dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=petrova.example\r\n";

/// The reader's account address.
const READER: &str = "reader@rimu.example";

/// The account with an address.
///
/// Inputs: the core and the account's address, exactly as it was added.
/// Returns its id; panics when there is no such account.
fn acct(core: &Core, email: &str) -> AccountId {
    let accounts = core.store().accounts().unwrap();
    accounts.iter().find(|account| account.email == email).unwrap_or_else(|| panic!("no account {email}")).id
}

/// Put header lines in front of a message.
fn with_headers(headers: &str, raw: &[u8]) -> Vec<u8> {
    [headers.as_bytes(), raw].concat()
}

/// The reader's S/MIME certificate with its private key held in memory.
struct TestIdentity {
    /// The private key.
    key: PrivateKey,
}

impl SmimeIdentity for TestIdentity {
    fn certificate(&self) -> &[u8] {
        SMIME_READER
    }

    fn unwrap_key(&self, wrap: KeyWrap, wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        let key = match wrap {
            KeyWrap::Pkcs1 => self.key.decrypt(Pkcs1v15Encrypt, wrapped),
            KeyWrap::OaepSha1 => self.key.decrypt(Oaep::<sha1::Sha1>::new(), wrapped),
            KeyWrap::OaepSha256 => self.key.decrypt(Oaep::<sha2::Sha256>::new(), wrapped),
            KeyWrap::OaepSha384 => self.key.decrypt(Oaep::<sha2::Sha384>::new(), wrapped),
            KeyWrap::OaepSha512 => self.key.decrypt(Oaep::<sha2::Sha512>::new(), wrapped),
        };
        key.ok().map(Zeroizing::new)
    }
}

/// A Gmail account with an Inbox.
struct Fixture {
    /// Keeps the data directory alive.
    _dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The Inbox.
    inbox: MailboxId,
    /// The next UID to hand out.
    next_uid: u32,
}

impl Fixture {
    /// Open a core with the reader's account. Returns the fixture; the
    /// core has no keys yet.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account(READER, "Reader").unwrap();
        core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        Self { _dir: dir, core, inbox, next_uid: 1 }
    }

    /// A fixture whose core holds the reader's OpenPGP key and S/MIME
    /// identity.
    fn with_keys() -> Self {
        let f = Self::new();
        assert!(f.core.set_pgp_secret_key(acct(&f.core, READER), Some(READER_KEY)));
        f.give_smime_identity();
        f
    }

    /// Hand the core the reader's S/MIME identity.
    fn give_smime_identity(&self) {
        let identity: SharedSmimeIdentity =
            Arc::new(TestIdentity { key: PrivateKey::from_pkcs8_der(SMIME_READER_KEY).unwrap() });
        self.core.set_smime_identities(vec![identity]);
    }

    /// Store a message in the Inbox the way sync does. Returns its id.
    fn inbox(&mut self, raw: &[u8]) -> DocId {
        let location = Location { mailbox: self.inbox, uid: self.next_uid, flags: Flags::default(), modseq: None };
        self.next_uid += 1;
        self.core.ingest(&location, raw).unwrap().doc_id
    }

    /// The list row of a message.
    fn row(&self, doc: DocId) -> MessageSummary {
        self.core.store().summaries(&[doc]).unwrap().remove(0)
    }

    /// Index what is waiting and say whether a search finds a message.
    fn found(&self, query: &str, doc: DocId) -> bool {
        while self.core.index_pending(50).unwrap() > 0 {}
        self.core.search(query, 10, 0).unwrap().rows.iter().any(|row| row.summary.doc_id == doc)
    }
}

#[test]
fn mail_that_is_not_encrypted_has_no_status() {
    let mut f = Fixture::with_keys();
    let doc = f.inbox(b"From: a@b.example\r\nSubject: hi\r\n\r\nhello\r\n");
    assert_eq!(f.core.encryption_status(doc).unwrap(), None);
    let signed = f.inbox(PGP_AUTOCRYPT);
    assert_eq!(f.core.encryption_status(signed).unwrap(), None);
}

#[test]
fn a_pgp_message_opens_with_the_accounts_key() {
    let mut f = Fixture::with_keys();
    // Anna's key arrives with an earlier message of hers.
    f.inbox(&with_headers(VOUCHED, PGP_AUTOCRYPT));
    let doc = f.inbox(&with_headers(VOUCHED, PGP_ENCRYPTED));

    let Some(EncryptionStatus::OpenedPgp { key_id }) = f.core.encryption_status(doc).unwrap() else {
        panic!("did not open: {:?}", f.core.encryption_status(doc));
    };
    assert_eq!(key_id, f.core.pgp_secret_key(acct(&f.core, READER)).unwrap().key_id);
    let details = f.core.message_details(doc).unwrap();
    assert_eq!(details.subject, "Offer for the studio", "the subject from inside the encryption");
    assert!(details.body_text.contains("The offer is 4,200 euros."), "{}", details.body_text);
    assert_eq!(details.from[0].email.as_deref(), Some("anna@petrova.example"));
    let names: Vec<_> = details.attachments.iter().map(|a| a.filename.clone().unwrap_or_default()).collect();
    assert_eq!(names, ["terms.txt"]);
    assert_eq!(f.core.attachment(doc, 0).unwrap().unwrap().data, b"Net 14 days.");
    // The signature made together with the encryption is Anna's.
    assert!(
        matches!(f.core.signing_status(doc).unwrap(), Some(SigningStatus::PgpValid { ref signer, .. }) if signer == "anna@petrova.example"),
        "{:?}",
        f.core.signing_status(doc)
    );
    // "Show source" still shows what arrived.
    assert!(String::from_utf8_lossy(&f.core.raw_message(doc).unwrap()).contains("multipart/encrypted"));
}

#[test]
fn a_signed_part_inside_the_encryption_is_checked_too() {
    let mut f = Fixture::with_keys();
    f.inbox(&with_headers(VOUCHED, PGP_AUTOCRYPT));
    let signed = f.inbox(&with_headers(VOUCHED, PGP_MIME_SIGNED));
    assert!(matches!(f.core.signing_status(signed).unwrap(), Some(SigningStatus::PgpValid { .. })));
    assert!(f.core.message_details(signed).unwrap().body_text.contains("The door code is 4471."));
    assert!(f.core.message_details(signed).unwrap().attachments.is_empty(), "the signature is not an attachment");
    // Encrypted and not signed at all.
    let unsigned = f.inbox(&with_headers(VOUCHED, PGP_UNSIGNED));
    assert_eq!(f.core.signing_status(unsigned).unwrap(), None);
}

/// The search is off a moment before the store has that, and only then do
/// rows hide what was inside: who is about to list mail waits for the store.
#[test]
fn rows_hide_the_inside_once_the_store_has_the_search_as_off() {
    let mut f = Fixture::with_keys();
    f.core.set_search_encrypted_mail(true).unwrap();
    let doc = f.inbox(PGP_ENCRYPTED);
    let writer = rusqlite::Connection::open(f._dir.path().join("store").join("rimu.db")).unwrap();
    writer.execute_batch("BEGIN IMMEDIATE").unwrap();
    std::thread::scope(|scope| {
        let turning_off = scope.spawn(|| f.core.set_search_encrypted_mail(false));
        while f.core.search_encrypted_mail() {
            std::thread::yield_now();
        }
        assert!(f.core.stored_search_encrypted_mail().unwrap());
        assert_eq!(f.row(doc).subject, "Offer for the studio");
        writer.execute_batch("COMMIT").unwrap();
        while f.core.stored_search_encrypted_mail().unwrap() {
            std::thread::yield_now();
        }
        assert_ne!(f.row(doc).subject, "Offer for the studio");
        turning_off.join().unwrap().unwrap();
    });
    assert_eq!(f.row(doc).subject, "...");
}

/// The warning about an undo that was given up while encrypted mail was
/// searched names the message as the list does once that is off, also after a
/// restart.
#[test]
fn a_lost_undo_says_nothing_from_inside_once_search_is_off() {
    for restarts in [false, true] {
        let mut f = Fixture::with_keys();
        let account = acct(&f.core, READER);
        let archive = f.core.store().upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
        f.core.set_search_encrypted_mail(true).unwrap();
        let doc = f.inbox(PGP_ENCRYPTED);
        assert_eq!(f.row(doc).subject, "Offer for the studio");
        let archived = f.core.store().enqueue_move(f.inbox, doc, archive, 0, 0).unwrap();
        f.core.store().complete_copied_action(archived, 1, 8).unwrap();
        let undo = f.core.store().reverse_action(archived, 0).unwrap().unwrap();
        f.core.store().reject_action(undo).unwrap();

        f.core.set_search_encrypted_mail(false).unwrap();
        let Fixture { _dir: dir, mut core, .. } = f;
        if restarts {
            drop(core);
            core = Core::open(dir.path()).unwrap();
        }
        let told = core.store().take_lost_undos(account).unwrap();
        let subjects: Vec<&str> = told.iter().map(|lost| lost.subject.as_str()).collect();
        assert_eq!(subjects, ["..."], "restarted: {restarts}");
    }
}

#[test]
fn nothing_from_inside_is_stored_unless_search_is_turned_on() {
    let mut f = Fixture::with_keys();
    assert!(!f.core.search_encrypted_mail());
    let doc = f.inbox(PGP_ENCRYPTED);
    let row = f.row(doc);
    assert_eq!((row.subject.as_str(), row.preview.as_str(), row.has_attachments), ("...", ENCRYPTED_PREVIEW, false));
    assert!(!f.found("euros", doc));
    assert!(!f.found("terms", doc));
    assert!(f.found("from:anna", doc), "the outer header is searchable as ever");
    assert!(!f.found("has:attachment", doc));

    // Turned on: the stored message follows at once.
    assert_eq!(f.core.set_search_encrypted_mail(true).unwrap(), 1);
    let row = f.row(doc);
    assert_eq!(row.subject, "Offer for the studio");
    assert!(row.preview.starts_with("The offer is 4,200 euros."), "{}", row.preview);
    assert!(row.has_attachments);
    assert!(f.found("has:attachment", doc));
    assert!(f.found("euros", doc));
    // New mail is listed by what is inside as it arrives.
    let later = f.inbox(PGP_UNSIGNED);
    assert!(f.row(later).preview.starts_with("The door code is 4471."));
    assert!(f.found("door code 4471", later));

    // Turned off again: what was kept goes.
    assert_eq!(f.core.set_search_encrypted_mail(false).unwrap(), 2);
    let row = f.row(doc);
    assert_eq!((row.subject.as_str(), row.preview.as_str(), row.has_attachments), ("...", ENCRYPTED_PREVIEW, false));
    assert!(!f.found("euros", doc));
    assert!(!f.found("has:attachment", doc));
    assert!(!f.found("4471", later));
    // Reading is as before.
    assert!(f.core.message_details(doc).unwrap().body_text.contains("The offer is 4,200 euros."));
}

/// The operating system's search (Spotlight), kept in memory, fed the way
/// the app feeds the real one.
#[derive(Default)]
struct SystemIndex {
    /// The messages it holds.
    entries: BTreeMap<DocId, SystemSearchDoc>,
}

impl SystemIndex {
    /// One pass of the app: drop what must go, then take in what waits.
    fn update(&mut self, core: &Core) {
        loop {
            let ids = core.system_search_removed(10).unwrap();
            if ids.is_empty() {
                break;
            }
            self.drop_entries(&ids);
            core.forget_system_search_removed(&ids).unwrap();
        }
        loop {
            let batch = core.system_search_batch(10).unwrap();
            if batch.is_empty() {
                break;
            }
            self.take_in(core, batch);
        }
    }

    /// Take a batch in and tell the core.
    fn take_in(&mut self, core: &Core, batch: Vec<SystemSearchDoc>) {
        let ids: Vec<DocId> = batch.iter().map(|doc| doc.doc_id).collect();
        self.entries.extend(batch.into_iter().map(|doc| (doc.doc_id, doc)));
        core.mark_system_search_listed(&ids).unwrap();
    }

    /// Forget messages.
    fn drop_entries(&mut self, ids: &[DocId]) {
        for id in ids {
            self.entries.remove(id);
        }
    }

    /// The preview it shows for a message, if it holds the message.
    fn preview(&self, doc: DocId) -> Option<&str> {
        self.entries.get(&doc).map(|entry| entry.preview.as_str())
    }
}

#[test]
fn turning_search_off_takes_what_was_inside_out_of_the_systems_search() {
    let mut f = Fixture::with_keys();
    let mut system = SystemIndex::default();
    f.core.set_search_encrypted_mail(true).unwrap();
    let doc = f.inbox(PGP_UNSIGNED);
    system.update(&f.core);
    assert!(system.preview(doc).unwrap().starts_with("The door code is 4471."));

    f.core.set_search_encrypted_mail(false).unwrap();
    system.update(&f.core);
    assert_eq!(system.preview(doc), Some(ENCRYPTED_PREVIEW));
    assert!(!format!("{:?}", system.entries).contains("4471"));
}

#[test]
fn the_systems_search_follows_the_search_choice() {
    let mut f = Fixture::with_keys();
    let mut system = SystemIndex::default();
    let doc = f.inbox(PGP_UNSIGNED);
    system.update(&f.core);
    assert_eq!(system.preview(doc), Some(ENCRYPTED_PREVIEW));

    f.core.set_search_encrypted_mail(true).unwrap();
    system.update(&f.core);
    assert!(system.preview(doc).unwrap().starts_with("The door code is 4471."));

    f.core.set_search_encrypted_mail(false).unwrap();
    system.update(&f.core);
    assert_eq!(system.preview(doc), Some(ENCRYPTED_PREVIEW));
    assert!(!format!("{:?}", system.entries).contains("4471"));
}

#[test]
fn the_systems_search_forgets_a_message_when_its_key_is_taken_away() {
    let mut f = Fixture::with_keys();
    let mut system = SystemIndex::default();
    f.core.set_search_encrypted_mail(true).unwrap();
    let doc = f.inbox(PGP_UNSIGNED);
    system.update(&f.core);
    assert!(system.preview(doc).unwrap().starts_with("The door code is 4471."));

    f.core.set_pgp_secret_key(acct(&f.core, READER), None);
    f.core.relist_encrypted_mail().unwrap();
    system.update(&f.core);
    assert_eq!(system.preview(doc), Some(ENCRYPTED_PREVIEW));
}

/// The key is taken away and handed back: the system's search shows what
/// is inside only while the key is there, also when both happen between
/// two passes of the app.
#[test]
fn the_systems_search_follows_a_key_taken_away_and_handed_back() {
    for passes_between in [true, false] {
        let mut f = Fixture::with_keys();
        let mut system = SystemIndex::default();
        f.core.set_search_encrypted_mail(true).unwrap();
        let doc = f.inbox(PGP_UNSIGNED);
        system.update(&f.core);

        f.core.set_pgp_secret_key(acct(&f.core, READER), None);
        assert_eq!(f.core.relist_encrypted_mail().unwrap(), 1);
        if passes_between {
            system.update(&f.core);
            assert_eq!(system.preview(doc), Some(ENCRYPTED_PREVIEW));
        }
        assert!(f.core.set_pgp_secret_key(acct(&f.core, READER), Some(READER_KEY)));
        assert_eq!(f.core.relist_encrypted_mail().unwrap(), 1);
        system.update(&f.core);
        assert!(system.preview(doc).unwrap().starts_with("The door code is 4471."), "{passes_between}");
    }
}

/// The app quits after the choice was stored and before every message was
/// listed again, and once more before the system's search was told. The
/// next launch finishes both.
#[test]
fn a_relisting_that_was_cut_short_reaches_the_systems_search_after_a_restart() {
    let Fixture { _dir: dir, core, inbox, .. } = Fixture::with_keys();
    let mut system = SystemIndex::default();
    core.set_search_encrypted_mail(true).unwrap();
    let docs: Vec<DocId> = [PGP_UNSIGNED, PGP_ENCRYPTED]
        .iter()
        .zip(1..)
        .map(|(raw, uid)| {
            core.ingest(&Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None }, raw).unwrap().doc_id
        })
        .collect();
    system.update(&core);
    assert!(system.preview(docs[0]).unwrap().starts_with("The door code is 4471."));
    // The choice is stored first; nothing is listed again yet.
    core.store().set_setting("search-encrypted-mail", "0").unwrap();
    drop(core);

    let core = Core::open(dir.path()).unwrap();
    assert!(!core.search_encrypted_mail());
    for row in core.store().summaries(&docs).unwrap() {
        assert_eq!(row.preview, ENCRYPTED_PREVIEW, "listed anew when the core is opened");
    }
    drop(core);

    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.relist_encrypted_mail().unwrap(), 0, "the rows are right by now");
    system.update(&core);
    for doc in docs {
        assert_eq!(system.preview(doc), Some(ENCRYPTED_PREVIEW));
    }
}

/// The choice is turned off after the app read a batch and before the
/// system took it in: the batch still says what was inside.
#[test]
fn a_batch_read_before_search_was_turned_off_does_not_stay() {
    let mut f = Fixture::with_keys();
    let mut system = SystemIndex::default();
    f.core.set_search_encrypted_mail(true).unwrap();
    let doc = f.inbox(PGP_UNSIGNED);
    let batch = f.core.system_search_batch(10).unwrap();
    f.core.set_search_encrypted_mail(false).unwrap();
    system.take_in(&f.core, batch);
    assert!(system.preview(doc).unwrap().starts_with("The door code is 4471."));
    assert!(f.core.system_search_batch(10).unwrap().is_empty(), "it waits until the old entry is dropped");

    system.update(&f.core);
    assert_eq!(system.preview(doc), Some(ENCRYPTED_PREVIEW));
}

/// The message is moved to Trash after the choice was turned off and
/// before the app's next pass: it is not listed again, and its old entry
/// must go all the same.
#[test]
fn a_message_trashed_right_after_search_was_turned_off_leaves_the_systems_search() {
    let mut f = Fixture::with_keys();
    let mut system = SystemIndex::default();
    f.core.set_search_encrypted_mail(true).unwrap();
    let doc = f.inbox(PGP_UNSIGNED);
    system.update(&f.core);

    f.core.set_search_encrypted_mail(false).unwrap();
    let account = acct(&f.core, READER);
    let trash = f.core.store().upsert_mailbox(account, "Trash", Some(MailboxRole::Trash)).unwrap();
    f.core.store().remove_copy(f.inbox, 1).unwrap();
    f.core.store().link_copy(&Location { mailbox: trash, uid: 1, flags: Flags::default(), modseq: None }, doc).unwrap();
    system.update(&f.core);
    assert_eq!(system.preview(doc), None);
}

/// The reader's S/MIME identity, which stops the first time it opens a
/// message until the test lets it go on.
struct PausingIdentity {
    /// The identity.
    identity: TestIdentity,
    /// Tells the test that a message is being opened, and waits for it;
    /// taken by the first opening.
    pause: Mutex<Option<(Sender<()>, Receiver<()>)>>,
}

impl SmimeIdentity for PausingIdentity {
    fn certificate(&self) -> &[u8] {
        self.identity.certificate()
    }

    fn unwrap_key(&self, wrap: KeyWrap, wrapped: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
        let pause = self.pause.lock().unwrap().take();
        if let Some((opening, go_on)) = pause {
            opening.send(()).unwrap();
            go_on.recv().unwrap();
        }
        self.identity.unwrap_key(wrap, wrapped)
    }
}

/// The reader's S/MIME certificate with its key.
fn reader_identity() -> TestIdentity {
    TestIdentity { key: PrivateKey::from_pkcs8_der(SMIME_READER_KEY).unwrap() }
}

/// Store an encrypted message while something changes what may be kept of
/// it: the change, with its pass over stored mail, begins and ends after
/// the message was opened for its row and before the row is stored.
///
/// Input: the change. Returns the fixture and the message.
fn stored_during(change: impl FnOnce(&Core)) -> (Fixture, DocId) {
    let mut f = Fixture::new();
    f.core.set_search_encrypted_mail(true).unwrap();
    let (opening, is_opening) = channel();
    let (let_go, go_on) = channel();
    let pause = Mutex::new(Some((opening, go_on)));
    f.core.set_smime_identities(vec![Arc::new(PausingIdentity { identity: reader_identity(), pause })]);
    let location = Location { mailbox: f.inbox, uid: f.next_uid, flags: Flags::default(), modseq: None };
    f.next_uid += 1;
    let core = &f.core;
    let doc = std::thread::scope(|scope| {
        let storing = scope.spawn(|| core.ingest(&location, SMIME_ENCRYPTED).unwrap().doc_id);
        is_opening.recv().unwrap();
        change(core);
        let_go.send(()).unwrap();
        storing.join().unwrap()
    });
    (f, doc)
}

/// Something that changes what may be kept of an encrypted message.
type Change = fn(&Core);

/// Mail stored at the moment the choice is turned off, or the certificate
/// is taken away, keeps nothing from inside: not in its row, the keyword
/// index or the system's search.
#[test]
fn mail_stored_while_it_may_no_longer_be_shown_keeps_nothing_from_inside() {
    let changes: [(&str, Change); 2] = [
        ("search off", |core| {
            core.set_search_encrypted_mail(false).unwrap();
        }),
        ("no certificate", |core| {
            core.set_smime_identities(Vec::new());
            core.relist_encrypted_mail().unwrap();
        }),
    ];
    for (what, change) in changes {
        let (f, doc) = stored_during(change);
        let mut system = SystemIndex::default();
        system.update(&f.core);
        assert_eq!(f.row(doc).preview, ENCRYPTED_PREVIEW, "{what}");
        assert!(!f.row(doc).has_attachments, "{what}");
        assert_eq!(system.preview(doc), Some(ENCRYPTED_PREVIEW), "{what}");
        assert_eq!(f.core.relist_encrypted_mail().unwrap(), 0, "{what}: nothing is left for the next launch");
    }
}

/// Changes that follow each other while a message is stored end with the
/// last one.
#[test]
fn mail_stored_while_the_choice_goes_off_and_on_is_listed_by_what_is_inside() {
    let (f, doc) = stored_during(|core| {
        core.set_search_encrypted_mail(false).unwrap();
        core.set_search_encrypted_mail(true).unwrap();
    });
    assert_ne!(f.row(doc).preview, ENCRYPTED_PREVIEW);
    assert_eq!(f.core.relist_encrypted_mail().unwrap(), 0);
}

#[test]
fn the_search_choice_is_remembered() {
    let dir = tempfile::tempdir().unwrap();
    {
        let core = Core::open(dir.path()).unwrap();
        assert!(!core.search_encrypted_mail());
        core.set_search_encrypted_mail(true).unwrap();
    }
    assert!(Core::open(dir.path()).unwrap().search_encrypted_mail());
}

#[test]
fn a_message_for_another_key_says_which_key_is_missing() {
    let mut f = Fixture::new();
    let doc = f.inbox(PGP_UNSIGNED);
    let no_key = Some(EncryptionStatus::NoKey { kind: EncryptionKind::Pgp, address: READER.into() });
    assert_eq!(f.core.encryption_status(doc).unwrap(), no_key);
    let details = f.core.message_details(doc).unwrap();
    assert_eq!(details.subject, "Door code");
    assert_eq!(details.body_text.trim(), "");
    assert!(details.attachments.is_empty(), "the encrypted body is not an attachment");
    assert_eq!(f.core.signing_status(doc).unwrap(), None);

    // The key is added: the same message opens.
    assert!(f.core.set_pgp_secret_key(acct(&f.core, READER), Some(READER_KEY)));
    assert!(matches!(f.core.encryption_status(doc).unwrap(), Some(EncryptionStatus::OpenedPgp { .. })));
    assert!(f.core.message_details(doc).unwrap().body_text.contains("The door code is 4471."));
    // Somebody else's mail stays closed, and the key can be taken away.
    let other = f.inbox(PGP_FOR_OTHER);
    assert_eq!(f.core.encryption_status(other).unwrap(), no_key);
    assert!(!f.core.set_pgp_secret_key(acct(&f.core, READER), None));
    assert_eq!(f.core.encryption_status(doc).unwrap(), no_key);
    assert_eq!(f.core.pgp_secret_key(acct(&f.core, READER)), None);
}

#[test]
fn stored_mail_follows_a_new_key_when_search_is_on() {
    let mut f = Fixture::new();
    f.core.set_search_encrypted_mail(true).unwrap();
    let doc = f.inbox(PGP_UNSIGNED);
    assert_eq!(f.row(doc).preview, ENCRYPTED_PREVIEW);
    assert!(!f.found("4471", doc));
    f.core.set_pgp_secret_key(acct(&f.core, READER), Some(READER_KEY));
    assert_eq!(f.core.relist_encrypted_mail().unwrap(), 1);
    assert!(f.found("4471", doc));
    assert_eq!(f.core.relist_encrypted_mail().unwrap(), 0, "nothing left to change");
}

#[test]
fn a_damaged_message_shows_nothing() {
    let mut f = Fixture::with_keys();
    let text = String::from_utf8(PGP_UNSIGNED.to_vec()).unwrap();
    // Change one character in the middle of the armored data.
    let start = text.find("-----BEGIN PGP MESSAGE-----").unwrap();
    let at = start + (text.len() - start) / 2;
    let mut bytes = text.into_bytes();
    bytes[at] = if bytes[at] == b'A' { b'B' } else { b'A' };
    let doc = f.inbox(&bytes);
    assert_eq!(f.core.encryption_status(doc).unwrap(), Some(EncryptionStatus::Damaged));
    let details = f.core.message_details(doc).unwrap();
    assert_eq!(details.body_text.trim(), "");
    assert!(details.attachments.is_empty());
}

#[test]
fn an_smime_message_opens_with_the_readers_certificate() {
    let mut f = Fixture::with_keys();
    let doc = f.inbox(SMIME_ENCRYPTED);
    assert_eq!(
        f.core.encryption_status(doc).unwrap(),
        Some(EncryptionStatus::OpenedSmime { issuer: "Petrova Studio CA".into() })
    );
    let details = f.core.message_details(doc).unwrap();
    assert!(details.body_text.contains("The contract is ready to sign."), "{}", details.body_text);
    assert!(details.attachments.is_empty(), "neither the envelope nor the signature is an attachment");
    // What is inside is a signed message of Anna's.
    let signature = f.core.signing_status_trusting(doc, &[SMIME_ROOT.to_vec()]).unwrap();
    assert!(
        matches!(signature, Some(SigningStatus::SmimeValid { ref signer, .. }) if signer == "anna@petrova.example"),
        "{signature:?}"
    );
    assert_eq!(f.row(doc).preview, ENCRYPTED_PREVIEW);

    let certificate = f.core.smime_certificate(" Reader@Rimu.Example ").unwrap();
    assert_eq!(certificate.issuer, "Petrova Studio CA");
    assert!(certificate.not_after > 1_798_761_600);
    assert_eq!(f.core.smime_certificate("anna@petrova.example"), None);
}

#[test]
fn smime_mail_without_a_certificate_says_so() {
    let mut f = Fixture::new();
    let doc = f.inbox(SMIME_ENCRYPTED);
    let no_key = Some(EncryptionStatus::NoKey { kind: EncryptionKind::Smime, address: READER.into() });
    assert_eq!(f.core.encryption_status(doc).unwrap(), no_key);
    assert_eq!(f.core.message_details(doc).unwrap().body_text.trim(), "");
    assert_eq!(f.core.smime_certificate(READER), None);
    f.give_smime_identity();
    assert!(matches!(f.core.encryption_status(doc).unwrap(), Some(EncryptionStatus::OpenedSmime { .. })));
    let other = f.inbox(SMIME_FOR_OTHER);
    assert_eq!(f.core.encryption_status(other).unwrap(), no_key);
}

#[test]
fn a_message_opened_from_a_file_is_decrypted_too() {
    let f = Fixture::with_keys();
    let doc = f.core.open_message_file(PGP_UNSIGNED.to_vec()).unwrap().doc_id;
    assert!(matches!(f.core.encryption_status(doc).unwrap(), Some(EncryptionStatus::OpenedPgp { .. })));
    assert!(f.core.message_details(doc).unwrap().body_text.contains("The door code is 4471."));
    let other = f.core.open_message_file(PGP_FOR_OTHER.to_vec()).unwrap().doc_id;
    assert_eq!(
        f.core.encryption_status(other).unwrap(),
        Some(EncryptionStatus::NoKey { kind: EncryptionKind::Pgp, address: String::new() })
    );
}

#[test]
fn decrypted_mail_loads_remote_content_only_when_asked_and_only_with_an_integrity_check() {
    let mut f = Fixture::with_keys();
    // The sender is one whose pictures always load.
    f.core.set_remote_sender("anna@petrova.example", true).unwrap();
    let plain = f.inbox(&with_headers(
        VOUCHED,
        b"From: Anna Petrova <anna@petrova.example>\r\nSubject: Plan\r\nContent-Type: text/html\r\n\r\n\
          <p>Plan</p><img src=\"https://petrova.example/plan.png\" width=\"600\" height=\"400\">\r\n",
    ));
    let rendered = f.core.render_message(plain, false).unwrap();
    assert_eq!(rendered.remote, RemoteState::AlwaysForSender);
    assert!(!rendered.only_on_request);

    // OpenPGP and S/MIME with AES-GCM: only on request.
    for sample in [PGP_HTML, SMIME_HTML_GCM] {
        let doc = f.inbox(&with_headers(VOUCHED, sample));
        let rendered = f.core.render_message(doc, false).unwrap();
        assert_eq!(rendered.remote, RemoteState::Blocked);
        assert!(rendered.has_remote_content);
        assert_eq!(rendered.sender_trust, SenderTrust::Verified);
        assert!(rendered.only_on_request, "the rule is not offered, whoever the sender is");
        assert!(!rendered.document.contains("https://petrova.example/plan.png"));
        let loaded = f.core.render_message(doc, true).unwrap();
        assert_eq!(loaded.remote, RemoteState::LoadedOnce);
        assert!(loaded.only_on_request);
        assert!(loaded.document.contains("https://petrova.example/plan.png"));
    }

    // S/MIME with a CBC cipher has no check against changes: never.
    let doc = f.inbox(&with_headers(VOUCHED, SMIME_HTML));
    for asked in [false, true] {
        let rendered = f.core.render_message(doc, asked).unwrap();
        assert_eq!(rendered.remote, RemoteState::Blocked);
        assert!(!rendered.has_remote_content, "nothing is offered");
        assert!(rendered.only_on_request);
        assert!(!rendered.is_self_contained, "but there is something that must not load");
        assert!(rendered.document.contains("The plan is in the picture."));
        assert!(!rendered.document.contains("https://petrova.example/plan.png"));
    }
}

#[test]
fn a_draft_shows_an_encrypted_original_without_its_remote_content() {
    let mut f = Fixture::with_keys();
    f.core.set_remote_sender("anna@petrova.example", true).unwrap();
    let picture = "https://petrova.example/plan.png";
    let html = format!("<p>Plan</p><img src=\"{picture}\" width=\"600\" height=\"400\">");
    let plain = f.inbox(&with_headers(
        VOUCHED,
        format!("From: Anna <anna@petrova.example>\r\nContent-Type: text/html\r\n\r\n{html}\r\n").as_bytes(),
    ));
    assert!(f.core.render_quoted(&html, Some(plain)).unwrap().document.contains(picture));
    for sample in [PGP_HTML, SMIME_HTML_GCM, SMIME_HTML] {
        let doc = f.inbox(&with_headers(VOUCHED, sample));
        assert!(!f.core.render_quoted(&html, Some(doc)).unwrap().document.contains(picture));
    }
}

#[test]
fn a_key_is_made_or_read_from_a_file_and_then_opens_mail() {
    let made = generate_pgp_key("Reader", READER).unwrap();
    assert_eq!(made.emails, [READER.to_string()]);
    assert_eq!(made.key_id.len(), 16);
    assert!(made.public_armored.starts_with("-----BEGIN PGP PUBLIC KEY BLOCK-----"));
    assert!(generate_pgp_key("Reader", "").is_none());

    assert_eq!(import_pgp_key(LOCKED_KEY, None).unwrap_err(), PgpImportError::NeedsPassphrase);
    assert_eq!(import_pgp_key(LOCKED_KEY, Some("wrong")).unwrap_err(), PgpImportError::WrongPassphrase);
    assert_eq!(import_pgp_key(b"hello", None).unwrap_err(), PgpImportError::NotAKey);
    let locked = import_pgp_key(LOCKED_KEY, Some("correct horse")).unwrap();

    // What the app keeps is what the core takes back.
    let mut f = Fixture::new();
    let doc = f.inbox(PGP_FOR_LOCKED);
    assert!(f.core.set_pgp_secret_key(acct(&f.core, READER), Some(&made.secret)));
    assert!(matches!(f.core.encryption_status(doc).unwrap(), Some(EncryptionStatus::NoKey { .. })));
    assert!(f.core.set_pgp_secret_key(acct(&f.core, READER), Some(&locked.secret)));
    assert_eq!(f.core.pgp_secret_key(acct(&f.core, READER)).unwrap(), locked);
    assert!(matches!(f.core.encryption_status(doc).unwrap(), Some(EncryptionStatus::OpenedPgp { .. })));
    assert!(!f.core.set_pgp_secret_key(acct(&f.core, READER), Some(b"not a key")));
}

/// A message whose `Autocrypt` header announces a key, vouched for by the
/// provider for the address's own domain.
///
/// Inputs: the sender's address, the key and a word for the message id.
/// Returns the raw message.
fn announcing(address: &str, key: &[u8], id: &str) -> Vec<u8> {
    use base64::Engine as _;
    let keydata = base64::engine::general_purpose::STANDARD.encode(key);
    let domain = address.rsplit('@').next().unwrap();
    let vouched = VOUCHED.replace("petrova.example", domain);
    format!(
        "{vouched}Autocrypt: addr={address}; keydata={keydata}\r\nFrom: {address}\r\n\
         Message-ID: <{id}@{domain}>\r\nSubject: Hello\r\n\r\nHello\r\n"
    )
    .into_bytes()
}

/// Zoe's key, made for the test, in two copies, and a message she signed
/// and encrypted to the reader in one go.
struct Zoe {
    /// Her key as she first published it.
    key: Vec<u8>,
    /// A later copy in which she says the key was stolen.
    revoked: Vec<u8>,
    /// A later copy in which, since the middle of 2026, the key may
    /// certify and no longer sign mail.
    limited: Vec<u8>,
    /// Her PGP/MIME message to the reader, vouched for by the provider.
    message: Vec<u8>,
}

impl Zoe {
    /// Zoe's address.
    const ADDRESS: &'static str = "zoe@forge.example";

    /// Make the key and the message. Returns them.
    fn new() -> Self {
        let forge = forge::Forge::new(pgp::composed::KeyType::Ed25519Legacy);
        let sha256 = pgp::crypto::hash::HashAlgorithm::Sha256;
        let user = || vec![forge.user("Zoe <zoe@forge.example>", sha256, forge::year(2020), None)];
        let binding = || vec![forge.binding(forge::year(2020), None)];
        let key = forge.public(user(), binding());
        let revoked = forge.public_with(vec![forge.key_revocation(forge::year(2026))], user(), binding());
        let mut twice = user();
        twice[0].signatures.extend(forge.user_without_signing("Zoe <zoe@forge.example>", forge::mid(2026)).signatures);
        let limited = forge.public(twice, binding());
        let inside = b"Content-Type: text/plain\r\n\r\nThe gate code is 9913.\r\n";
        let armored = forge.signed_and_encrypted(inside, READER_KEY);
        let vouched = VOUCHED.replace("petrova.example", "forge.example");
        let message = format!(
            "{vouched}From: Zoe <{address}>\r\nTo: {READER}\r\nSubject: ...\r\n\
             Message-ID: <zoe-encrypted@forge.example>\r\nMIME-Version: 1.0\r\n\
             Content-Type: multipart/encrypted;\r\n protocol=\"application/pgp-encrypted\"; boundary=\"enc-z\"\r\n\r\n\
             --enc-z\r\nContent-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n\r\n\
             --enc-z\r\nContent-Type: application/octet-stream; name=\"encrypted.asc\"\r\n\r\n\
             {armored}\r\n--enc-z--\r\n",
            address = Self::ADDRESS,
            armored = armored.replace('\n', "\r\n"),
        )
        .into_bytes();
        Self { key, revoked, limited, message }
    }
}

#[test]
fn a_revocation_learned_after_a_message_was_opened_takes_its_mark_away() {
    let zoe = Zoe::new();
    let mut f = Fixture::with_keys();
    f.inbox(&announcing(Zoe::ADDRESS, &zoe.key, "z1"));
    let doc = f.inbox(&zoe.message);
    assert!(f.core.message_details(doc).unwrap().body_text.contains("The gate code is 9913."));
    assert!(
        matches!(f.core.signing_status(doc).unwrap(), Some(SigningStatus::PgpValid { ref signer, .. }) if signer == Zoe::ADDRESS),
        "{:?}",
        f.core.signing_status(doc)
    );
    // Her next mail says the key was stolen. The opened message is still
    // remembered; what its signature says is not kept past the news.
    f.inbox(&announcing(Zoe::ADDRESS, &zoe.revoked, "z2"));
    assert_eq!(
        f.core.signing_status(doc).unwrap(),
        Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood })
    );
    // An older copy of the key arriving again changes nothing back.
    f.inbox(&announcing(Zoe::ADDRESS, &zoe.key, "z3"));
    assert_eq!(
        f.core.signing_status(doc).unwrap(),
        Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood })
    );
    assert!(f.core.message_details(doc).unwrap().body_text.contains("The gate code is 9913."), "still readable");
}

#[test]
fn leave_to_sign_taken_away_after_a_message_was_opened_takes_its_mark_away() {
    let zoe = Zoe::new();
    let mut f = Fixture::with_keys();
    f.inbox(&announcing(Zoe::ADDRESS, &zoe.key, "z1"));
    let doc = f.inbox(&zoe.message);
    assert!(matches!(f.core.signing_status(doc).unwrap(), Some(SigningStatus::PgpValid { .. })));
    // Her next mail carries a copy in which the key had lost its leave
    // to sign before this message was signed. No revocation: only a
    // newer word on what the key may do.
    f.inbox(&announcing(Zoe::ADDRESS, &zoe.limited, "z2"));
    assert_eq!(
        f.core.signing_status(doc).unwrap(),
        Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood })
    );
    f.inbox(&announcing(Zoe::ADDRESS, &zoe.key, "z3"));
    assert_eq!(
        f.core.signing_status(doc).unwrap(),
        Some(SigningStatus::NotChecked { reason: SigningUnchecked::KeyNotGood })
    );
    assert!(f.core.message_details(doc).unwrap().body_text.contains("The gate code is 9913."), "still readable");
}

#[test]
fn a_key_learned_after_a_message_was_opened_checks_it() {
    let zoe = Zoe::new();
    let mut f = Fixture::with_keys();
    let doc = f.inbox(&zoe.message);
    assert_eq!(f.core.signing_status(doc).unwrap(), Some(SigningStatus::NoKey { from: Zoe::ADDRESS.into() }));
    f.inbox(&announcing(Zoe::ADDRESS, &zoe.key, "z1"));
    assert!(
        matches!(f.core.signing_status(doc).unwrap(), Some(SigningStatus::PgpValid { .. })),
        "{:?}",
        f.core.signing_status(doc)
    );
}
