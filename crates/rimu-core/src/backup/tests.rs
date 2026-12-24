//! Tests of backup, import and recovery with whole data directories.

use std::path::PathBuf;
use std::time::Duration;

use rimu_store::{
    AccountId, DraftContent, DraftId, Flags, Location, MailboxRole, OutboxState, StoreProblem,
};
use rimu_model::{Address, QuotedOriginal};

use super::*;
use crate::{CoreError, Draft};

/// A core with an account, a message in its Inbox and a saved reply to it.
///
/// Input: the data directory. Returns the core, the account and the draft.
fn core(dir: &Path) -> (Core, AccountId, DraftId) {
    let core = Core::open(dir).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    let raw = b"Message-ID: <first@x.example>\r\nFrom: a@example.com\r\nSubject: Parcel\r\n\r\nHello\r\n";
    let message = core.ingest(&location, raw).unwrap().doc_id;
    core.index_pending(10).unwrap();
    let content = DraftContent {
        account,
        from: None,
        to: vec!["a@example.com".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Re: Parcel".into(),
        markdown: "Thanks".into(),
        in_reply_to: Some(message),
        quoted: Some(QuotedOriginal { html: "<p>Hello</p><script>x()</script>".into(), text: "> Hello".into() }),
        attachments: Vec::new(),
        adds_signature: None,
    };
    let draft = core.store().save_draft(None, &content, 5).unwrap();
    (core, account, draft)
}

/// Overwrite the start of a data directory's database, and its log.
fn damage(dir: &Path) {
    let path = dir.join(STORE_DIR).join("rimu.db");
    let mut bytes = std::fs::read(&path).unwrap();
    bytes[..4096].fill(0x55);
    std::fs::write(&path, bytes).unwrap();
    // The log would put the first page right again.
    std::fs::write(path.with_extension("db-wal"), [0x55; 4096]).unwrap();
}

/// Why a data directory does not open.
fn problem(dir: &Path) -> Option<StoreProblem> {
    Core::open(dir).err().and_then(|error| error.problem())
}

#[test]
fn a_damaged_data_directory_is_recovered() {
    let dir = tempfile::tempdir().unwrap();
    let (first, _, draft) = core(dir.path());
    let written = first.back_up_if_due(dir.path()).unwrap();
    assert!(matches!(written, AutomaticBackup::Written(_)), "{written:?}");
    assert_eq!(first.back_up_if_due(dir.path()).unwrap(), AutomaticBackup::NotDue);
    assert_eq!(Core::automatic_backups(dir.path()).len(), 1);
    let subject = first.store().draft(draft).unwrap().subject;
    // While it is open nothing is recovered.
    let BackupError::Store(error) = recover(dir.path()).unwrap_err() else { panic!("another error") };
    assert_eq!(error.problem(), Some(StoreProblem::InUse));
    drop(first);
    assert!(matches!(recover(dir.path()), Err(BackupError::NotDamaged)));

    damage(dir.path());
    assert_eq!(problem(dir.path()), Some(StoreProblem::Damaged));
    let report = recover(dir.path()).unwrap();
    assert_eq!(report.from_backup.unwrap().added.drafts, 1);
    assert_eq!(report.kept_files, 1);
    assert!(report.damaged_files.starts_with(dir.path().join("damaged")));
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.store().drafts().unwrap()[0].subject, subject);
    assert_eq!(core.search("hello", 10, 0).unwrap().total, 0, "the index named messages that are gone");
}

/// Two processes cannot use one data directory, and that is no damage.
#[test]
fn a_directory_in_use_is_told_apart() {
    let dir = tempfile::tempdir().unwrap();
    let _first = Core::open(dir.path()).unwrap();
    assert_eq!(problem(dir.path()), Some(StoreProblem::InUse));
}

/// A reply restored before its original is downloaded is sent as a reply.
#[test]
fn a_restored_reply_is_sent_as_one() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let (source, _, _) = core(old.path());
    let file = old.path().join("mine.rimubackup");
    source.export_backup(&file).unwrap();
    let core = Core::open(new.path()).unwrap();
    let report = core.import_backup(&file, new.path()).unwrap();
    assert_eq!((report.restored.added.accounts, report.restored.added.drafts), (1, 1));
    let saved = core.store().drafts().unwrap()[0].id;
    let html = core.store().draft(saved).unwrap().quoted.unwrap().html;
    assert!(html.contains("Hello") && !html.contains("script"), "{html}");
    let queued = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
    let raw = String::from_utf8(core.store().outgoing_raw(queued).unwrap()).unwrap();
    assert!(raw.contains("In-Reply-To: <first@x.example>"), "{raw}");
}

/// Importing makes a backup of what was there before, and a message whose
/// copy is in the mailbox is not held again.
#[test]
fn an_import_leaves_sent_mail_alone() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let (source, account, _) = core(old.path());
    let draft = Draft {
        account,
        from: None,
        to: vec![Address { name: None, email: Some("a@example.com".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Out".into(),
        markdown: "Text".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        adds_signature: None,
    };
    let queued = source.send(&draft, Duration::from_secs(60)).unwrap();
    let raw = source.store().outgoing_raw(queued).unwrap();
    let file = old.path().join("mine.rimubackup");
    source.export_backup(&file).unwrap();

    let core = Core::open(new.path()).unwrap();
    let me = core.store().add_account("me@example.com", "Me").unwrap();
    let sent = core.store().upsert_mailbox(me, "Sent", Some(MailboxRole::Sent)).unwrap();
    let location = Location { mailbox: sent, uid: 1, flags: Flags::default(), modseq: None };
    // The server's copy differs by a line, so it is known by its id.
    core.ingest(&location, &[b"X-Received: x\r\n".as_slice(), &raw].concat()).unwrap();
    let report = core.import_backup(&file, new.path()).unwrap().restored;
    assert_eq!((report.added.outbox, report.already_there.outbox), (0, 1));
    assert_eq!(Core::automatic_backups(new.path()).len(), 1);

    // Into a directory without the copy it comes, held.
    let other: PathBuf = new.path().join("other");
    let core = Core::open(&other).unwrap();
    let report = core.import_backup(&file, &other).unwrap().restored;
    let held = core.store().outbox(report.accounts_to_sign_in[0].id).unwrap();
    assert_eq!(held.iter().map(|item| item.state).collect::<Vec<_>>(), [OutboxState::Failed]);
}

#[test]
fn trouble_with_the_search_index_is_no_damage() {
    let full = anyhow::Error::from(std::io::Error::from_raw_os_error(28)).context("opening the search index");
    assert_eq!(CoreError::Search(full).problem(), Some(StoreProblem::DiskFull));
    assert_eq!(CoreError::Search(anyhow::anyhow!("x")).problem(), None);
    assert_eq!(CoreError::NoRecipients.problem(), None);
}
