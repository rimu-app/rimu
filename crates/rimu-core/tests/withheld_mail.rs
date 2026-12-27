//! What stored mail may show while "Search encrypted mail" is off: nothing
//! that was read inside an encrypted message, whatever is known of the
//! message, and everything of mail that is not encrypted.

#![cfg(unix)]

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};

use rimu_core::{Core, ENCRYPTED_PREVIEW};
use rimu_model::DocId;
use rimu_store::{ContentHash, ConversationFilter, Flags, Location, MailboxId, MailboxRole, Scope, Store};

const READER: &str = "reader@rimu.example";
const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");
/// An encrypted message about euros.
const ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted.eml");
/// A message that is not encrypted.
const PLAIN: &[u8] =
    b"Message-ID: <plain@x>\r\nFrom: Bob <bob@example.com>\r\nDate: Tue, 1 Dec 2026 10:00:00 +0000\r\n\
    Subject: Lunch plans\r\n\r\nSoup on Friday.\r\n";
/// The name of a file the row of the encrypted message lists.
const FILE_INSIDE: &str = "studio-offer.pdf";
/// What only the inside of [`ENCRYPTED`] says, in its row or in an index.
const INSIDE: [&str; 3] = ["Offer for the studio", "euros", FILE_INSIDE];

/// What is wrong with the encrypted message when search is off.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Trouble {
    /// It is marked as encrypted.
    Marked,
    /// It is marked, and its file cannot be read.
    MarkedUnreadable,
    /// The same, and the text inside begins with what is listed for
    /// encrypted mail.
    MarkedUnreadableAlike,
    /// An earlier version left it without its mark.
    Unmarked,
    /// The same, and its file cannot be read.
    UnmarkedUnreadable,
    /// The same, and its file holds another message, which is not encrypted.
    UnmarkedMismatched,
}

impl Trouble {
    /// Every kind.
    const ALL: [Trouble; 6] = [
        Trouble::Marked,
        Trouble::MarkedUnreadable,
        Trouble::MarkedUnreadableAlike,
        Trouble::Unmarked,
        Trouble::UnmarkedUnreadable,
        Trouble::UnmarkedMismatched,
    ];

    /// Whether the file of the message cannot be used.
    fn has_bad_file(self) -> bool {
        match self {
            Trouble::Marked | Trouble::Unmarked => false,
            Trouble::MarkedUnreadable
            | Trouble::MarkedUnreadableAlike
            | Trouble::UnmarkedUnreadable
            | Trouble::UnmarkedMismatched => true,
        }
    }

    /// Bring it about in a closed data directory. Inputs: the directory and
    /// the encrypted message.
    fn arrange(self, dir: &Path, doc: DocId) {
        let unmark = format!("UPDATE message SET encrypted = 0, encryption_known = 0 WHERE id = {doc}");
        let file = file_of(dir, ENCRYPTED);
        let forbid = || std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o000)).unwrap();
        match self {
            Trouble::Marked => {}
            Trouble::MarkedUnreadable => forbid(),
            Trouble::MarkedUnreadableAlike => {
                forbid();
                change(dir, &format!("UPDATE message SET preview = '{ENCRYPTED_PREVIEW}' WHERE id = {doc}"));
            }
            Trouble::Unmarked => change(dir, &unmark),
            Trouble::UnmarkedUnreadable => {
                forbid();
                change(dir, &unmark);
            }
            Trouble::UnmarkedMismatched => {
                std::fs::copy(file_of(dir, PLAIN), &file).unwrap();
                change(dir, &unmark);
            }
        }
    }
}

/// When search was turned off.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum OptOut {
    /// By the earlier version, which could pass the message over.
    BeforeTheUpgrade,
    /// By this version, before any other look at the message.
    AtOnce,
    /// By this version, after a look at all stored mail.
    AfterALook,
}

/// Where the file of a message lies in a data directory.
fn file_of(dir: &Path, raw: &[u8]) -> PathBuf {
    let hex = ContentHash::of(raw).to_hex();
    dir.join("store").join("messages").join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml.zst"))
}

/// Change the closed store of a data directory behind the core's back.
fn change(dir: &Path, statements: &str) {
    rusqlite::Connection::open(dir.join("store").join("rimu.db")).unwrap().execute_batch(statements).unwrap();
}

/// The step to the version that knows which rows say nothing of the inside of a message.
const UPGRADE: &str = include_str!("../../rimu-store/migrations/0079_outside_only.sql");

/// Upgrade a closed store as one of the version before [`UPGRADE`].
fn upgrade_anew(dir: &Path) {
    change(dir, "DROP INDEX message_may_show_inside; ALTER TABLE message DROP COLUMN outside_only");
    change(dir, UPGRADE);
}

/// Open the core with the reader's key.
fn open(dir: &Path) -> Core {
    let core = Core::open(dir).unwrap();
    if let Some(account) = core.store().accounts().unwrap().first() {
        assert!(core.set_pgp_secret_key(account.id, Some(READER_KEY)));
    }
    core
}

/// Store a message in a mailbox. Returns its id.
fn store(core: &Core, mailbox: MailboxId, uid: u32, raw: &[u8]) -> DocId {
    core.ingest(&Location { mailbox, uid, flags: Flags::FLAGGED, modseq: None }, raw).unwrap().doc_id
}

/// Index everything that waits.
fn settle(core: &Core) {
    while core.index_pending(10).unwrap() > 0 {}
}

/// A store of the earlier version with search on: the encrypted message,
/// listed and found by what is inside, and a plain one, both in the Inbox
/// and in Sent.
struct Mail {
    /// The data directory; the core is closed.
    dir: tempfile::TempDir,
    /// The encrypted message.
    encrypted: DocId,
    /// The other one.
    plain: DocId,
}

impl Mail {
    /// Make the store. Input: whether search is turned on first.
    fn new(searched: bool) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = open(dir.path());
        let account = core.store().add_account(READER, "Reader").unwrap();
        assert!(core.set_pgp_secret_key(account, Some(READER_KEY)));
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let sent = core.store().upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
        if searched {
            core.set_search_encrypted_mail(true).unwrap();
        }
        let (encrypted, plain) = (store(&core, inbox, 1, ENCRYPTED), store(&core, inbox, 2, PLAIN));
        store(&core, sent, 1, ENCRYPTED);
        store(&core, sent, 2, PLAIN);
        settle(&core);
        drop(core);
        if searched {
            // The sample has no named file inside; its row gets one.
            change(
                dir.path(),
                &format!(
                    "UPDATE message SET has_attachments = 1 WHERE id = {encrypted};
                     DELETE FROM attachment WHERE message_id = {encrypted};
                     INSERT INTO attachment (message_id, ord, filename, mime, size, inline)
                         VALUES ({encrypted}, 0, '{FILE_INSIDE}', 'application/pdf', 10, 0);"
                ),
            );
        }
        Self { dir, encrypted, plain }
    }

    /// The path of the data directory.
    fn path(&self) -> &Path {
        self.dir.path()
    }

    /// Put the right file of the encrypted message back.
    fn repair(&self) {
        let other = tempfile::tempdir().unwrap();
        let store = Store::open(other.path()).unwrap();
        let account = store.add_account(READER, "Reader").unwrap();
        let mailbox = store.upsert_mailbox(account, "INBOX", None).unwrap();
        let at = Location { mailbox, uid: 1, flags: Flags::default(), modseq: None };
        store.ingest(&at, ENCRYPTED, &Default::default()).unwrap();
        let hex = ContentHash::of(ENCRYPTED).to_hex();
        let good = other.path().join("messages").join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml.zst"));
        let file = file_of(self.path(), ENCRYPTED);
        std::fs::remove_file(&file).unwrap();
        std::fs::copy(good, file).unwrap();
    }
}

/// Everything that is shown of stored mail without reading its files, and
/// what the system's search is handed, each with where it came from.
fn shown(core: &Core, encrypted: DocId) -> Vec<(&'static str, String)> {
    let store = core.store();
    let account = store.accounts().unwrap()[0].id;
    let inbox = store.mailboxes(account).unwrap().iter().find(|m| m.role == Some(MailboxRole::Inbox)).unwrap().id;
    let thread = store.summaries(&[encrypted]).unwrap()[0].thread;
    let all = ConversationFilter::default();
    let with_files = ConversationFilter { attachments: true, ..all };
    let conversations =
        |filter| format!("{:?}", store.list_conversations_filtered(Scope::Mailbox(inbox), filter, &[], 0, 10).unwrap());
    let mut shown = vec![
        ("row", format!("{:?}", store.summaries(&[encrypted]).unwrap())),
        ("mailbox", format!("{:?}", store.list_mailbox(inbox, 0, 10).unwrap())),
        ("thread", format!("{:?}", store.thread_messages(thread, None, None).unwrap())),
        ("starred", format!("{:?}", store.list_flagged(Flags::FLAGGED, 0, 10).unwrap())),
        ("notifications", format!("{:?}", store.inbox_messages_after(account, 0, 10).unwrap())),
        ("conversations", conversations(all)),
        ("rules", format!("{:?}", store.inbox_messages(account).unwrap())),
        ("rule files", format!("{:?}", store.inbox_attachment_names(account).unwrap())),
        ("system search", format!("{:?}", core.system_search_batch(10).unwrap())),
    ];
    if conversations(with_files) != "[]" {
        shown.push(("with attachments", FILE_INSIDE.to_string()));
    }
    for word in ["euros", "subject:studio"] {
        let page = core.search(word, 10, 0).unwrap();
        assert_eq!(page.total, page.rows.len());
        if page.total > 0 {
            shown.push(("search", format!("euros: {page:?}")));
        }
    }
    // The words a search answers with: what it corrected, completed and marks.
    for typed in ["euroz", "eur", "studii", "subject:studii", "stu", "subject:stu"] {
        let page = core.search(typed, 10, 0).unwrap();
        shown.push(("words of a search", format!("{:?} {:?}", page.corrections, page.highlight)));
    }
    shown
}

/// Check that nothing shown says what is inside the encrypted message.
fn assert_withheld(core: &Core, encrypted: DocId, case: &str) {
    for (place, text) in shown(core, encrypted) {
        for inside in INSIDE {
            assert!(!text.contains(inside), "{case}: {place} says {inside:?}: {text}");
        }
    }
}

/// The system's index as far as it is about the encrypted message.
#[derive(Default)]
struct SystemIndex {
    /// What it has of the message.
    entry: Option<String>,
}

impl SystemIndex {
    /// Run the app's pass: drop what the core names, then take in what waits.
    fn update(&mut self, core: &Core, doc: DocId) {
        let removed = core.system_search_removed(10).unwrap();
        if removed.contains(&doc) {
            self.entry = None;
        }
        core.forget_system_search_removed(&removed).unwrap();
        let batch = core.system_search_batch(10).unwrap();
        if let Some(entry) = batch.iter().find(|entry| entry.doc_id == doc) {
            self.entry = Some(format!("{entry:?}"));
        }
        core.mark_system_search_listed(&batch.iter().map(|entry| entry.doc_id).collect::<Vec<_>>()).unwrap();
    }

    /// Whether it has something from inside the message.
    fn says_the_inside(&self) -> bool {
        self.entry.as_ref().is_some_and(|entry| INSIDE.iter().any(|inside| entry.contains(inside)))
    }
}

/// Look at all stored mail as the app does in the background.
fn look(core: &Core) {
    core.look_through_stored_mail(std::time::Duration::ZERO).unwrap();
}

/// Whatever is known of an encrypted message, and whenever search was
/// turned off: nothing shows what is inside, at once, after the look at all
/// stored mail, after a restart, and once its file is good again. Then it is
/// listed as encrypted mail is. The plain message is there all the time.
#[test]
fn nothing_from_inside_shows_while_search_is_off() {
    for trouble in Trouble::ALL {
        for opt_out in [OptOut::BeforeTheUpgrade, OptOut::AtOnce, OptOut::AfterALook] {
            let case = format!("{trouble:?}, {opt_out:?}");
            let mail = Mail::new(true);
            let doc = mail.encrypted;
            let mut system = SystemIndex::default();
            {
                let core = open(mail.path());
                system.update(&core, doc);
                assert!(system.says_the_inside(), "{case}: search is on");
            }
            trouble.arrange(mail.path(), doc);
            if opt_out == OptOut::BeforeTheUpgrade {
                change(mail.path(), "UPDATE setting SET value = '0' WHERE name = 'search-encrypted-mail'");
            }
            upgrade_anew(mail.path());

            let mut core = open(mail.path());
            if opt_out != OptOut::BeforeTheUpgrade {
                assert!(core.search("euros", 10, 0).unwrap().total == 1, "{case}: search is still on");
                if opt_out == OptOut::AfterALook {
                    look(&core);
                }
                core.set_search_encrypted_mail(false).unwrap();
            }
            for moment in ["at once", "after a look", "after a restart", "after a look then", "relisted"] {
                match moment {
                    "at once" => {}
                    "after a restart" => {
                        drop(core);
                        core = open(mail.path());
                    }
                    "relisted" => {
                        core.relist_encrypted_mail().unwrap();
                    }
                    _ => look(&core),
                }
                assert_withheld(&core, doc, &format!("{case}, {moment}"));
                let plain = core.store().summaries(&[mail.plain]).unwrap().remove(0);
                assert_eq!(
                    (plain.subject.as_str(), plain.preview.as_str()),
                    ("Lunch plans", "Soup on Friday."),
                    "{case}"
                );
                settle(&core);
                assert_eq!(core.search("soup", 10, 0).unwrap().total, 1, "{case}, {moment}: the plain one is found");
                assert_withheld(&core, doc, &format!("{case}, {moment}, indexed"));
                system.update(&core, doc);
                let was_told = moment != "at once" || opt_out != OptOut::BeforeTheUpgrade;
                assert!(!was_told || !system.says_the_inside(), "{case}, {moment}: {:?}", system.entry);
            }

            if trouble.has_bad_file() {
                drop(core);
                mail.repair();
                core = open(mail.path());
                look(&core);
                core.relist_encrypted_mail().unwrap();
            }
            settle(&core);
            assert_withheld(&core, doc, &format!("{case}, at the end"));
            assert_eq!(core.store().encrypted_messages().unwrap(), [doc], "{case}");
            let row = core.store().summaries(&[doc]).unwrap().remove(0);
            assert_eq!((row.subject.as_str(), row.preview.as_str()), ("...", ENCRYPTED_PREVIEW), "{case}");
            assert!(!row.has_attachments, "{case}");
            system.update(&core, doc);
            assert!(system.entry.is_some() && !system.says_the_inside(), "{case}: {:?}", system.entry);
        }
    }
}

/// Who never turned search on has nothing stored from inside a message:
/// after an upgrade every row shows at once what it did, also when no file
/// can be read.
#[test]
fn nothing_is_withheld_from_who_never_turned_search_on() {
    let mail = Mail::new(false);
    upgrade_anew(mail.path());
    let messages = mail.path().join("store").join("messages");
    let set_mode = |mode| std::fs::set_permissions(&messages, std::fs::Permissions::from_mode(mode)).unwrap();
    set_mode(0o000);
    let core = open(mail.path());
    look(&core);
    let rows = core.store().summaries(&[mail.plain, mail.encrypted]).unwrap();
    set_mode(0o700);
    assert_eq!((rows[0].subject.as_str(), rows[0].preview.as_str()), ("Lunch plans", "Soup on Friday."));
    assert_eq!((rows[1].subject.as_str(), rows[1].preview.as_str()), ("...", ENCRYPTED_PREVIEW));
    assert_eq!(core.search("soup", 10, 0).unwrap().total, 1);
}

/// With more mail than is looked at before the core is open, the newest
/// shows from the start and the rest after the look; the rules wait for
/// neither, and take no withheld subject for an empty one. What was indexed
/// before is found again without being indexed anew.
#[test]
fn plain_mail_is_shown_again_newest_first() {
    use rimu_store::{Arrival, MatchMode, RuleAction, RuleCondition, RuleDraft, RuleField, RuleTest};
    const COUNT: u32 = 520;
    let dir = tempfile::tempdir().unwrap();
    let core = open(dir.path());
    let account = core.store().add_account(READER, "Reader").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    core.set_search_encrypted_mail(true).unwrap();
    // The newest is stored first, as at the first sync.
    let docs: Vec<DocId> = (0..COUNT)
        .map(|n| {
            let raw = format!(
                "Message-ID: <{n}@x>\r\nFrom: Bob <bob@example.com>\r\nDate: {} Nov 2026 {:02}:{:02}:00 +0000\r\n\
                 Subject: Parcel {n}\r\n\r\nText\r\n",
                28 - n / 480,
                23 - n % 480 / 60,
                59 - n % 60,
            );
            let at = Location { mailbox: inbox, uid: COUNT - n, flags: Flags::default(), modseq: None };
            core.ingest_as(&at, raw.as_bytes(), Arrival::New).unwrap().doc_id
        })
        .collect();
    settle(&core);
    drop(core);
    change(dir.path(), "UPDATE setting SET value = '0' WHERE name = 'search-encrypted-mail'");
    upgrade_anew(dir.path());

    let core = open(dir.path());
    let subjects = || {
        let rows = core.store().summaries(&docs).unwrap();
        rows.iter().map(|row| row.subject.is_empty()).collect::<Vec<bool>>()
    };
    let waits = |n: usize| n >= 500;
    assert_eq!(subjects(), (0..docs.len()).map(waits).collect::<Vec<_>>());
    assert_eq!(core.search("parcel", 1, 0).unwrap().total, 500);

    let oldest = docs.len() - 1;
    let test = RuleCondition { field: RuleField::Subject, test: RuleTest::Contains, text: format!("Parcel {oldest}") };
    let draft = RuleDraft {
        account,
        name: "Star".into(),
        enabled: true,
        mode: MatchMode::All,
        conditions: vec![test],
        actions: vec![RuleAction::Star],
    };
    assert_eq!(core.count_matching_in_inbox(&draft).unwrap(), 1);
    assert_eq!(subjects(), vec![false; docs.len()], "looked at for the rule");
    look(&core);
    assert!(core.store().messages_to_look_at().unwrap().is_empty());
    assert_eq!(core.store().unindexed(10).unwrap(), [] as [DocId; 0]);
    assert_eq!(core.search("parcel", 1, 0).unwrap().total, docs.len());
}

/// New mail whose text is withheld because its file is bad goes on waiting
/// for the rules, which run on it once it was downloaded again.
#[test]
fn withheld_mail_waits_for_the_rules() {
    use rimu_store::{Arrival, MatchMode, RuleAction, RuleCondition, RuleDraft, RuleField, RuleTest};
    let mail = Mail::new(true);
    change(
        mail.path(),
        "UPDATE message SET rules_state = 2; UPDATE setting SET value = '0' WHERE name = 'search-encrypted-mail'",
    );
    let file = file_of(mail.path(), PLAIN);
    std::fs::write(&file, b"damaged").unwrap();
    upgrade_anew(mail.path());
    let core = open(mail.path());
    let account = core.store().accounts().unwrap()[0].id;
    let test = RuleCondition { field: RuleField::Subject, test: RuleTest::Contains, text: "Lunch".into() };
    core.create_rule(&RuleDraft {
        account,
        name: "Star".into(),
        enabled: true,
        mode: MatchMode::All,
        conditions: vec![test],
        actions: vec![RuleAction::Star],
    })
    .unwrap();
    let matched =
        |core: &Core| core.run_pending_rules(account).unwrap().rules.iter().map(|rule| rule.matched).sum::<usize>();
    assert_eq!(matched(&core), 0);
    let waiting = core.store().rules_pending(account).unwrap();
    assert_eq!(waiting.iter().map(|row| row.doc_id).collect::<Vec<_>>(), [mail.plain]);
    let inbox = waiting[0].mailbox;
    let at = Location { mailbox: inbox, uid: 2, flags: Flags::default(), modseq: None };
    core.ingest_as(&at, PLAIN, Arrival::Existing).unwrap();
    assert_eq!(matched(&core), 1);
}

/// The inside of a message known to be encrypted does not stay in its row
/// when its file cannot be read, whatever the inside says: the subject, the
/// names of its files and even a preview like the one shown for encrypted
/// mail. A row that never had the inside keeps its own subject.
#[test]
fn an_unreadable_encrypted_message_leaves_no_inside_in_its_row() {
    for trouble in [Trouble::MarkedUnreadable, Trouble::MarkedUnreadableAlike] {
        for was_searched in [true, false] {
            let case = format!("{trouble:?}, searched before: {was_searched}");
            let mail = Mail::new(was_searched);
            if was_searched {
                trouble.arrange(mail.path(), mail.encrypted);
            } else {
                std::fs::write(file_of(mail.path(), ENCRYPTED), b"damaged").unwrap();
            }
            let core = open(mail.path());
            let _ = core.set_search_encrypted_mail(false).unwrap();
            core.relist_encrypted_mail().unwrap();
            drop(core);
            let db = rusqlite::Connection::open(mail.path().join("store").join("rimu.db")).unwrap();
            let stored: (String, String, i64, bool) = db
                .query_row(
                    "SELECT subject, preview, (SELECT count(*) FROM attachment WHERE message_id = message.id), outside_only
                     FROM message WHERE id = ?1",
                    [mail.encrypted as i64],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
                )
                .unwrap();
            let subject = if was_searched { "" } else { "..." };
            assert_eq!(stored, (subject.to_string(), ENCRYPTED_PREVIEW.to_string(), 0, true), "{case}");
        }
    }
}
