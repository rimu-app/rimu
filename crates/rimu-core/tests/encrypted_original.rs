//! Replies to and forwards of encrypted mail give nothing away of what was
//! inside the encryption until the user asks for it.

use rimu_core::{AnswerKind, Core, Draft};
use rimu_model::DocId;
use rimu_store::{AccountId, DraftAttachment, DraftContent, Flags, Location, MailboxId, MailboxRole};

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
    /// The reader's account.
    account: AccountId,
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
        Self { _dir: dir, core, account, inbox, next_uid: 1 }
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
    let readable = |has_quoted| f.core.draft_answers_encrypted(Some(doc), has_quoted, "", false);
    assert!(readable(true), "with an open lock too");
    assert!(!readable(false), "it carries nothing");
}

/// A draft that is to be encrypted and answers the sample message with
/// everything that came with it.
///
/// Inputs: the core that has the message, the message, how it is answered
/// and what the user wrote. Returns the draft as the editor saves it.
fn with_original(f: &Fixture, doc: DocId, kind: AnswerKind, markdown: &str) -> DraftContent {
    let original = f.core.encrypted_original(doc, kind).unwrap().unwrap();
    DraftContent {
        account: f.account,
        from: None,
        to: vec!["anna@petrova.example".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: original.subject,
        markdown: markdown.into(),
        in_reply_to: (kind == AnswerKind::Reply).then_some(doc),
        quoted: Some(original.quoted),
        attachments: original
            .attachments
            .into_iter()
            .map(|file| DraftAttachment {
                filename: file.filename,
                mime: file.mime,
                inline_cid: file.inline_cid,
                reduce_file_size: false,
                data: file.data,
            })
            .collect(),
        encrypt: true,
        may_hold_original: false,
        adds_signature: None,
    }
}

/// Save a draft and open its server copy on another Mac with the same key.
///
/// Inputs: the Mac it is saved on, the other Mac and the draft. Returns the
/// draft as the other Mac has it.
fn on_another_mac(f: &Fixture, other: &mut Fixture, content: &DraftContent) -> DraftContent {
    let saved = f.core.store().save_draft(None, content, 1).unwrap();
    let (raw, _) = f.core.saved_draft_message(saved, f.account, "rimu-draft-7@rimu.example").unwrap().unwrap();
    open_server_draft(other, &raw)
}

/// Open a message of the server's Drafts mailbox to go on writing it.
///
/// Inputs: the core and the raw message. Returns the draft.
fn open_server_draft(f: &mut Fixture, raw: &[u8]) -> DraftContent {
    let drafts = f.core.store().upsert_mailbox(f.account, "Drafts", Some(MailboxRole::Drafts)).unwrap();
    let location = Location { mailbox: drafts, uid: f.next_uid, flags: Flags::default(), modseq: None };
    f.next_uid += 1;
    let doc = f.core.ingest(&location, raw).unwrap().doc_id;
    let draft = f.core.edit_draft_message(doc).unwrap().unwrap();
    f.core.store().draft(draft).unwrap()
}

#[test]
fn an_original_stays_apart_in_an_encrypted_draft_opened_on_another_mac() {
    for sample in [PGP_ENCRYPTED, PGP_HTML] {
        for kind in [AnswerKind::Reply, AnswerKind::Forward] {
            for written in ["Thank you.\n\n> as you said", "\n\n"] {
                for has_the_message in [true, false] {
                    let (mut here, mut there) = (Fixture::new(), Fixture::new());
                    let doc = here.store(sample);
                    if has_the_message {
                        there.store(sample);
                    }
                    let content = with_original(&here, doc, kind, written);
                    let opened = on_another_mac(&here, &mut there, &content);
                    let case = format!("{kind:?} {written:?} {has_the_message}");
                    assert_eq!(opened.markdown.trim(), written.trim(), "{case}");
                    let quoted = opened.quoted.clone().expect(&case);
                    let original = content.quoted.clone().unwrap();
                    assert_eq!(quoted.html.trim(), original.html.replace("\r\n", "\n").trim(), "{case}");
                    assert_eq!(quoted.text.trim(), original.text.replace("\r\n", "\n").trim(), "{case}");
                    let files = |draft: &DraftContent| {
                        let mut files: Vec<_> = draft
                            .attachments
                            .iter()
                            .map(|file| (file.filename.clone(), file.mime.clone(), file.data.clone()))
                            .collect();
                        files.sort();
                        files
                    };
                    assert_eq!(files(&opened), files(&content), "{case}");
                    assert!(opened.encrypt && !opened.may_hold_original, "{case}");
                    // So opening the lock takes the original out there too.
                    let answers = |draft: &DraftContent| {
                        there.core.draft_answers_encrypted(draft.in_reply_to, true, &draft.markdown, true)
                    };
                    assert!(answers(&opened), "{case}");
                    // And so it does on a third one, after it was saved there.
                    let third = on_another_mac(&there, &mut Fixture::new(), &opened);
                    assert_eq!((third.markdown.trim(), third.quoted.is_some()), (written.trim(), true), "{case}");
                }
            }
        }
    }
}

#[test]
fn an_encrypted_draft_that_may_hold_an_original_is_marked_until_the_lock_is_opened() {
    let (mut here, mut there) = (Fixture::new(), Fixture::new());
    let doc = here.store(PGP_ENCRYPTED);
    let apart = with_original(&here, doc, AnswerKind::Reply, "Thank you.");
    // As another mail program leaves it: the original is part of the text.
    let quoted = apart.quoted.as_ref().unwrap();
    let mixed = DraftContent { markdown: format!("Thank you.\n\n{}", quoted.text), quoted: None, ..apart.clone() };
    let mixed = DraftContent { may_hold_original: true, ..mixed };
    let opened = on_another_mac(&here, &mut there, &mixed);
    assert!(opened.encrypt && opened.may_hold_original && opened.quoted.is_none());
    // One that does not say where its original is is such a draft too.
    assert!(open_server_draft(&mut there, PGP_HTML).may_hold_original);
    let id = there.core.store().save_draft(None, &opened, 2).unwrap();
    assert!(there.core.store().draft(id).unwrap().may_hold_original);
    // The editor ends it when the lock is opened. A readable draft can have
    // it too, when its original was taken out without knowing its files.
    for may_hold_original in [true, false] {
        let readable = DraftContent { encrypt: false, may_hold_original, ..opened.clone() };
        there.core.store().save_draft(Some(id), &readable, 3).unwrap();
        assert_eq!(there.core.store().draft(id).unwrap().may_hold_original, may_hold_original);
    }
    // Mail that was never encrypted is not marked.
    let plain = b"From: reader@rimu.example\r\nTo: a@x.io\r\nMessage-ID: <p@x.io>\r\n\r\n> Lunch?\r\n\r\nYes\r\n";
    let opened = open_server_draft(&mut there, plain);
    assert!(!opened.encrypt && !opened.may_hold_original);
}

#[test]
fn what_a_draft_may_hold_of_an_original_is_known_on_every_mac_it_goes_to() {
    let mut here = Fixture::new();
    let doc = here.store(PGP_ENCRYPTED);
    let apart = with_original(&here, doc, AnswerKind::Forward, "See below.");
    // The original is apart again, but one of the files may be from another one.
    let marked = DraftContent { may_hold_original: true, ..apart.clone() };
    let alone = DraftContent { quoted: None, attachments: Vec::new(), ..apart.clone() };
    for (content, is_marked) in [(&marked, true), (&apart, false), (&alone, false)] {
        let mut there = Fixture::new();
        let second = on_another_mac(&here, &mut there, content);
        let third = on_another_mac(&there, &mut Fixture::new(), &second);
        for opened in [&second, &third] {
            assert_eq!(opened.may_hold_original, is_marked);
            assert_eq!(opened.quoted.is_some(), content.quoted.is_some());
            assert_eq!(opened.attachments.len(), content.attachments.len());
        }
    }
}

#[test]
fn a_server_cannot_say_where_the_original_of_a_draft_is() {
    let mut f = Fixture::new();
    let planted = [b"X-Rimu-Original: none\r\n", PGP_HTML].concat();
    assert!(open_server_draft(&mut f, &planted).may_hold_original);
}
