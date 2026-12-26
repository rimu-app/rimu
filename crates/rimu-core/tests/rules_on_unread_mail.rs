//! What a rule may decide about a message whose row was not read from the
//! message itself: only what the row truly says. Whatever a stand-in would
//! answer waits, and is decided once, when the message can be read.

use std::path::{Path, PathBuf};

use rimu_core::Core;
use rimu_model::DocId;
use rimu_store::{
    AccountId, Arrival, ContentHash, Flags, Location, MailboxId, MailboxRole, MatchMode, RuleAction, RuleCondition,
    RuleDraft, RuleField, RuleId, RuleTest,
};

const READER: &str = "reader@rimu.example";
const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");
/// An encrypted message whose outer subject is "...".
const ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted.eml");
/// A message that is not encrypted.
const PLAIN: &[u8] = b"Message-ID: <plain@x>\r\nFrom: Bob <bob@example.com>\r\nTo: reader@rimu.example\r\n\
    Date: Tue, 1 Dec 2026 10:00:00 +0000\r\nSubject: Lunch plans\r\n\r\nSoup on Friday.\r\n";

/// What happened to the file of the message.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum File {
    /// Nothing.
    Good,
    /// It is not a file of the store any more.
    Damaged,
    /// It is gone.
    Missing,
    /// It holds another message.
    Foreign,
}

impl File {
    /// Every case.
    const ALL: [File; 4] = [File::Good, File::Damaged, File::Missing, File::Foreign];
}

/// How "Search encrypted mail" was set: when the message came, and after its
/// file went bad.
const SETTINGS: [(bool, &[bool]); 5] =
    [(false, &[]), (true, &[]), (true, &[false]), (true, &[false, true]), (false, &[true, false])];

/// A store with one new message in the Inbox.
struct Mail {
    /// Its directory.
    dir: tempfile::TempDir,
    /// The core, with the reader's key.
    core: Core,
    /// The account.
    account: AccountId,
    /// Its Inbox.
    inbox: MailboxId,
    /// The message.
    message: DocId,
    /// Its bytes.
    raw: &'static [u8],
}

impl Mail {
    /// Store the message as new mail.
    ///
    /// Inputs: its bytes and whether encrypted mail is searched then.
    fn new(raw: &'static [u8], searched: bool) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account(READER, "Reader").unwrap();
        assert!(core.set_pgp_secret_key(account, Some(READER_KEY)));
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        if searched {
            core.set_search_encrypted_mail(true).unwrap();
        }
        let message = core.ingest_as(&at(inbox), raw, Arrival::New).unwrap().doc_id;
        Self { dir, core, account, inbox, message, raw }
    }

    /// Where the file of a message lies.
    fn file_of(&self, raw: &[u8]) -> PathBuf {
        let hex = ContentHash::of(raw).to_hex();
        let messages: &Path = &self.dir.path().join("store").join("messages");
        messages.join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml.zst"))
    }

    /// Bring the file into a state. Input: the state.
    fn spoil(&self, file: File) {
        let path = self.file_of(self.raw);
        match file {
            File::Good => {}
            File::Damaged => std::fs::write(&path, b"damaged").unwrap(),
            File::Missing => std::fs::remove_file(&path).unwrap(),
            File::Foreign => {
                let other = Mail::new(if self.raw == PLAIN { ENCRYPTED } else { PLAIN }, false);
                std::fs::remove_file(&path).unwrap();
                std::fs::copy(other.file_of(other.raw), &path).unwrap();
            }
        }
    }

    /// Download the message again, as sync does with one whose file is bad.
    fn download(&self) {
        let again = self.core.ingest_as(&at(self.inbox), self.raw, Arrival::Existing).unwrap();
        assert_eq!((again.doc_id, again.is_new), (self.message, false));
    }

    /// Add a rule that stars mail. Input: its condition.
    fn rule(&self, condition: &RuleCondition) -> RuleId {
        self.core.create_rule(&self.draft(condition)).unwrap()
    }

    /// The rule of [`Mail::rule`], as it is edited.
    fn draft(&self, condition: &RuleCondition) -> RuleDraft {
        RuleDraft {
            account: self.account,
            name: "Star".into(),
            enabled: true,
            mode: MatchMode::All,
            conditions: vec![condition.clone()],
            actions: vec![RuleAction::Star],
        }
    }

    /// Run the rules on waiting mail. Returns how many messages matched.
    fn run(&self) -> usize {
        self.core.run_pending_rules(self.account).unwrap().rules.iter().map(|rule| rule.matched).sum()
    }

    /// What each way to run a rule says of the message, which waits for the
    /// rules before and after this.
    ///
    /// Input: the rule's condition. Returns how many messages match, or `None`
    /// when the message goes on waiting.
    fn answer(&self, condition: &RuleCondition) -> Option<usize> {
        let counted = self.core.count_matching_in_inbox(&self.draft(condition)).unwrap();
        let rule = self.rule(condition);
        let now = self.core.apply_rule_to_inbox(rule).unwrap().rules.iter().map(|rule| rule.matched).sum::<usize>();
        let on_arrival = self.run();
        let answer = (!self.waits()).then_some(on_arrival);
        assert_eq!((counted, now), (on_arrival, on_arrival), "{condition:?}");
        if answer.is_some() {
            assert_eq!(self.run(), 0, "a second time: {condition:?}");
            let db = rusqlite::Connection::open(self.dir.path().join("store").join("rimu.db")).unwrap();
            db.execute("UPDATE message SET rules_state = 2", []).unwrap();
        }
        self.core.remove_rule(rule).unwrap();
        answer
    }

    /// Whether the message waits for the rules.
    fn waits(&self) -> bool {
        !self.core.store().rules_pending(self.account).unwrap().is_empty()
    }

    /// The subject the list shows.
    fn subject(&self) -> String {
        self.core.store().summaries(&[self.message]).unwrap()[0].subject.clone()
    }
}

/// Where the message is on the server.
fn at(inbox: MailboxId) -> Location {
    Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None }
}

/// A condition for every field and test, about something no message says:
/// what "does not contain" and "no" ask is true of every stand-in.
fn conditions() -> Vec<RuleCondition> {
    let every = RuleField::ALL.into_iter().flat_map(|field| field.tests().iter().map(move |test| (field, *test)));
    let mut all: Vec<RuleCondition> =
        every.map(|(field, test)| RuleCondition { field, test, text: "zebra".into() }).collect();
    // And what the outer header truly says.
    all.push(RuleCondition { field: RuleField::Subject, test: RuleTest::DoesNotContain, text: "...".into() });
    all.push(RuleCondition { field: RuleField::Subject, test: RuleTest::Contains, text: "...".into() });
    all.push(RuleCondition { field: RuleField::ToOrCc, test: RuleTest::DoesNotContain, text: READER.into() });
    all
}

/// For every condition, state of the file, history of the setting and way to
/// run a rule: the answer is the one the readable message gives, or there is
/// none yet; and it is given once, when the message was downloaded again.
#[test]
fn a_rule_never_decides_by_a_stand_in() {
    for raw in [ENCRYPTED, PLAIN] {
        for (searched, then) in SETTINGS {
            let truth = Mail::new(raw, then.last().copied().unwrap_or(searched));
            let truly: Vec<usize> = conditions().iter().map(|condition| truth.answer(condition).unwrap()).collect();
            for file in File::ALL {
                let mail = Mail::new(raw, searched);
                mail.spoil(file);
                for on in then {
                    mail.core.set_search_encrypted_mail(*on).unwrap();
                }
                let state = format!("encrypted: {}, searched: {searched}, then {then:?}, {file:?}", raw == ENCRYPTED);
                for (condition, matches) in conditions().iter().zip(&truly) {
                    let answer = mail.answer(condition);
                    assert!(answer == Some(*matches) || answer.is_none(), "{answer:?}: {state}, {condition:?}");
                    assert!(answer.is_some() || file != File::Good, "waits: {state}, {condition:?}");
                }
                mail.download();
                assert_eq!(mail.subject(), truth.subject(), "listed: {state}");
                for (condition, matches) in conditions().iter().zip(&truly) {
                    assert_eq!(mail.answer(condition), Some(*matches), "in the end: {state}, {condition:?}");
                }
            }
        }
    }
}

/// The reported case: a rule that asks what the subject does not say, tried
/// on a message that has lost its subject.
#[test]
fn a_waiting_rule_runs_once_when_the_message_is_there_again() {
    for (text, matches) in [("...", 0), ("zebra", 1)] {
        let mail = Mail::new(ENCRYPTED, true);
        mail.rule(&RuleCondition { field: RuleField::Subject, test: RuleTest::DoesNotContain, text: text.into() });
        mail.spoil(File::Damaged);
        mail.core.set_search_encrypted_mail(false).unwrap();
        assert_eq!((mail.run(), mail.run(), mail.waits()), (0, 0, true), "{text}");
        mail.download();
        assert_eq!((mail.subject().as_str(), mail.waits()), ("...", true), "{text}");
        assert_eq!((mail.run(), mail.run(), mail.waits()), (matches, 0, false), "{text}");
    }
}

/// What a row truly has is enough for a rule that asks for nothing else: the
/// sender of a message of which nothing more can be read.
#[test]
fn a_rule_about_the_sender_need_not_wait() {
    let mail = Mail::new(ENCRYPTED, true);
    mail.spoil(File::Damaged);
    mail.core.set_search_encrypted_mail(false).unwrap();
    let sender = mail.core.store().summaries(&[mail.message]).unwrap()[0].from_email.clone().unwrap();
    let from = RuleCondition { field: RuleField::From, test: RuleTest::Is, text: sender };
    let subject = RuleCondition { field: RuleField::Subject, test: RuleTest::Contains, text: "zebra".into() };
    assert_eq!(mail.core.count_matching_in_inbox(&mail.draft(&from)).unwrap(), 1);
    let other = mail.rule(&subject);
    mail.rule(&from);
    assert_eq!(mail.run(), 0, "the rules run on a message together");
    assert!(mail.waits());
    mail.core.remove_rule(other).unwrap();
    assert_eq!((mail.run(), mail.waits()), (1, false));
}

/// Mail from a blocked sender goes to Junk by its sender, which its row has
/// from the message however bad the file is.
#[test]
fn a_blocked_sender_is_known_without_the_file() {
    let mail = Mail::new(ENCRYPTED, true);
    mail.core.store().upsert_mailbox(mail.account, "Junk", Some(MailboxRole::Junk)).unwrap();
    mail.spoil(File::Damaged);
    mail.core.set_search_encrypted_mail(false).unwrap();
    let sender = mail.core.store().summaries(&[mail.message]).unwrap()[0].from_email.clone().unwrap();
    mail.core.store().block_sender(&sender, 1).unwrap();
    let report = mail.core.run_pending_rules(mail.account).unwrap();
    assert_eq!((report.blocked, mail.waits()), (1, false));
    assert!(mail.core.store().inbox_messages_after(mail.account, 0, 10).unwrap().is_empty(), "not announced");
}

/// A stand-in is replaced at the next start when the file is good by then,
/// and its rules run after that.
#[test]
fn a_stand_in_is_looked_at_again_at_the_next_start() {
    let mail = Mail::new(ENCRYPTED, true);
    let good = std::fs::read(mail.file_of(ENCRYPTED)).unwrap();
    let outside = RuleCondition { field: RuleField::Subject, test: RuleTest::Contains, text: "...".into() };
    mail.rule(&outside);
    mail.spoil(File::Damaged);
    mail.core.set_search_encrypted_mail(false).unwrap();
    assert_eq!((mail.run(), mail.subject()), (0, String::new()));
    std::fs::remove_file(mail.file_of(ENCRYPTED)).unwrap();
    std::fs::write(mail.file_of(ENCRYPTED), good).unwrap();
    let Mail { dir, core, account, message, .. } = mail;
    drop(core);
    let core = Core::open(dir.path()).unwrap();
    core.look_through_stored_mail(std::time::Duration::ZERO).unwrap();
    assert_eq!(core.store().summaries(&[message]).unwrap()[0].subject, "...");
    let report = core.run_pending_rules(account).unwrap();
    assert_eq!(report.rules.iter().map(|rule| rule.matched).sum::<usize>(), 1);
}

/// An earlier version stored a stand-in as if it had been read from the
/// message. After the upgrade no rule goes by it: the rules wait until the
/// message was read, at a look or once it was downloaded again, and run once.
#[test]
fn a_stand_in_of_an_earlier_version_is_no_answer_either() {
    let upgrade = include_str!("../../rimu-store/migrations/0088_stored_stand_ins.sql");
    for (text, matches) in [("...", 0), ("zebra", 1)] {
        for is_downloaded in [false, true] {
            let case = format!("{text}, downloaded: {is_downloaded}");
            let mail = Mail::new(ENCRYPTED, true);
            mail.rule(&RuleCondition { field: RuleField::Subject, test: RuleTest::DoesNotContain, text: text.into() });
            let good = std::fs::read(mail.file_of(ENCRYPTED)).unwrap();
            mail.spoil(File::Damaged);
            mail.core.set_search_encrypted_mail(false).unwrap();
            let before = rusqlite::Connection::open(mail.dir.path().join("store").join("rimu.db")).unwrap();
            assert_eq!(before.execute("UPDATE message SET encryption_known = 1", []).unwrap(), 1);
            before.execute_batch(upgrade).unwrap();
            drop(before);

            mail.core.look_through_stored_mail(std::time::Duration::ZERO).unwrap();
            assert_eq!((mail.run(), mail.waits(), mail.subject().as_str()), (0, true, ""), "{case}");
            if is_downloaded {
                mail.download();
            } else {
                std::fs::write(mail.file_of(ENCRYPTED), good).unwrap();
                mail.core.look_through_stored_mail(std::time::Duration::ZERO).unwrap();
            }
            assert_eq!((mail.subject().as_str(), mail.waits()), ("...", true), "{case}");
            assert_eq!((mail.run(), mail.run(), mail.waits()), (matches, 0, false), "{case}");
        }
    }
}
