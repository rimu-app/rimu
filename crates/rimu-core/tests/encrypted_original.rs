//! Replies to and forwards of encrypted mail give nothing away of what was
//! inside the encryption until the user asks for it.

use rimu_core::{AnswerKind, Core, Draft};
use rimu_model::DocId;
use rimu_store::{Flags, Location, MailboxId, MailboxRole};

const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");
const PGP_ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted.eml");
const PGP_HTML: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted-html.eml");
const PGP_FOR_OTHER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted-other.eml");
const PLAIN: &[u8] =
    b"From: Anna <anna@petrova.example>\r\nTo: reader@rimu.example\r\nSubject: Lunch\r\nMessage-ID: <lunch@petrova.example>\r\n\r\nAt noon?\r\n";

/// The words of the sample message, in its text, its subject and its file.
const INSIDE: [&str; 3] = ["4,200 euros", "Offer for the studio", "terms.txt"];

/// A core with the reader's account and OpenPGP key.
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
    /// Open the core. Returns the fixture.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("reader@rimu.example", "Reader").unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        assert!(core.set_pgp_secret_key(account, Some(READER_KEY)));
        Self { _dir: dir, core, inbox, next_uid: 1 }
    }

    /// Store a message the way sync does. Returns its id.
    fn store(&mut self, raw: &[u8]) -> DocId {
        let location = Location { mailbox: self.inbox, uid: self.next_uid, flags: Flags::default(), modseq: None };
        self.next_uid += 1;
        self.core.ingest(&location, raw).unwrap().doc_id
    }
}

/// Assert that a draft holds nothing that was inside the sample message.
///
/// Input: the draft.
fn assert_gives_nothing_away(draft: &Draft) {
    let written = format!("{draft:?}");
    for secret in INSIDE {
        assert!(!written.contains(secret), "{secret} in {written}");
    }
    assert_eq!(draft.quoted, None);
    assert!(draft.attachments.is_empty());
}

#[test]
fn a_reply_to_encrypted_mail_starts_without_the_original() {
    let mut f = Fixture::new();
    let doc = f.store(PGP_ENCRYPTED);
    for reply_all in [false, true] {
        let draft = f.core.reply_draft(doc, reply_all).unwrap();
        assert_gives_nothing_away(&draft);
        assert_eq!(draft.subject, "Re: Encrypted message");
        assert_eq!(draft.in_reply_to, Some(doc));
        assert_eq!(draft.to[0].email.as_deref(), Some("anna@petrova.example"));
    }
}

#[test]
fn a_forward_of_encrypted_mail_starts_without_the_original_and_its_files() {
    let mut f = Fixture::new();
    let doc = f.store(PGP_ENCRYPTED);
    let draft = f.core.forward_draft(doc).unwrap();
    assert_gives_nothing_away(&draft);
    assert_eq!(draft.subject, "Fwd: Encrypted message");
    assert_eq!(draft.forward_of, Some(doc));
}

#[test]
fn what_was_left_out_is_given_when_asked_for() {
    let mut f = Fixture::new();
    let doc = f.store(PGP_ENCRYPTED);
    let reply = f.core.encrypted_original(doc, AnswerKind::Reply).unwrap().unwrap();
    assert_eq!(reply.subject, "Re: Offer for the studio");
    assert_eq!(reply.withheld_subject, "Re: Encrypted message");
    assert!(reply.quoted.text.contains("> The offer is 4,200 euros."), "{}", reply.quoted.text);
    assert!(reply.attachments.is_empty(), "a reply does not send the files back");

    let forward = f.core.encrypted_original(doc, AnswerKind::Forward).unwrap().unwrap();
    assert_eq!(forward.subject, "Fwd: Offer for the studio");
    assert_eq!(forward.withheld_subject, "Fwd: Encrypted message");
    assert!(forward.quoted.text.contains("4,200 euros"));
    let names: Vec<_> = forward.attachments.iter().map(|file| file.filename.as_str()).collect();
    assert_eq!(names, ["terms.txt"]);
}

#[test]
fn a_subject_everyone_could_read_stays() {
    let mut f = Fixture::new();
    let doc = f.store(PGP_HTML);
    let draft = f.core.reply_draft(doc, false).unwrap();
    assert_eq!((draft.subject.as_str(), draft.quoted), ("Re: Plan", None));
    let original = f.core.encrypted_original(doc, AnswerKind::Reply).unwrap().unwrap();
    assert_eq!(original.subject, original.withheld_subject);
}

#[test]
fn other_mail_leaves_nothing_out() {
    let mut f = Fixture::new();
    let plain = f.store(PLAIN);
    assert!(f.core.reply_draft(plain, false).unwrap().quoted.is_some());
    assert!(f.core.forward_draft(plain).unwrap().quoted.is_some());
    for doc in [plain, f.store(PGP_FOR_OTHER)] {
        assert!(!f.core.opens_encrypted(doc).unwrap());
        for kind in [AnswerKind::Reply, AnswerKind::Forward] {
            assert_eq!(f.core.encrypted_original(doc, kind).unwrap(), None);
        }
    }
}

#[test]
fn a_saved_draft_is_known_to_answer_encrypted_mail() {
    let mut f = Fixture::new();
    let doc = f.store(PGP_ENCRYPTED);
    let plain = f.store(PLAIN);
    let answers =
        |answered, has_quoted, markdown| f.core.draft_answers_encrypted(answered, has_quoted, markdown, false);
    assert!(answers(Some(doc), false, "Thanks\n"));
    assert!(answers(Some(doc), true, "Thanks\n\n> a line"));
    assert!(!answers(Some(doc), false, "Thanks\n\n> The offer"), "it quotes in its text");
    assert!(!answers(Some(plain), true, ""));
    assert!(!answers(Some(987_654), false, ""), "the message is gone");
    assert!(!answers(None, false, ""));
}

/// The original in a draft that is to be encrypted counts as decrypted text
/// as long as the message it came from is not known to be readable mail.
#[test]
fn an_original_of_unknown_origin_in_an_encrypted_draft_is_protected() {
    let mut f = Fixture::new();
    let doc = f.store(PGP_ENCRYPTED);
    let plain = f.store(PLAIN);
    let answers = |f: &Fixture, answered, has_quoted| f.core.draft_answers_encrypted(answered, has_quoted, "", true);
    for answered in [None, Some(987_654), Some(doc)] {
        assert!(answers(&f, answered, true), "{answered:?}");
    }
    assert!(!answers(&f, Some(plain), true));
    assert!(!answers(&f, None, false), "it carries no original");
    let account = f.core.store().accounts().unwrap()[0].id;
    f.core.set_pgp_secret_key(account, None);
    assert!(!f.core.opens_encrypted(doc).unwrap());
    assert!(answers(&f, Some(doc), true), "the key is gone, the original is not");
}
