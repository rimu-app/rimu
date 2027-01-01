//! Tests of backup, import and recovery with whole data directories.

use std::path::PathBuf;
use std::time::Duration;

use rimu_model::{Address, QuotedOriginal};
use rimu_store::{AccountId, DraftContent, DraftId, Flags, Location, MailboxRole, OutboxState, StoreProblem};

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
        encrypt: false,
        may_hold_original: false,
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

/// Overwrite the page that the list of accounts starts at.
fn damage_accounts(dir: &Path) {
    let path = dir.join(STORE_DIR).join("rimu.db");
    let db = rusqlite::Connection::open(&path).unwrap();
    let size: u32 = db.query_row("PRAGMA page_size", [], |row| row.get(0)).unwrap();
    let sql = "SELECT rootpage FROM sqlite_master WHERE name = 'account'";
    let root: u32 = db.query_row(sql, [], |row| row.get(0)).unwrap();
    db.close().unwrap();
    let (size, root) = (size as usize, root as usize);
    let mut bytes = std::fs::read(&path).unwrap();
    bytes[(root - 1) * size..root * size].fill(0xAA);
    std::fs::write(&path, bytes).unwrap();
}

/// Nothing says any more which accounts there were: what was written in them is
/// there as drafts without a sender, a message that waited to be sent as well,
/// and nothing is left that would be sent.
#[test]
fn what_was_written_in_an_unknown_account_stays_as_drafts() {
    let dir = tempfile::tempdir().unwrap();
    let (first, account, _) = core(dir.path());
    let draft = Draft {
        account,
        from: None,
        to: vec![Address { name: None, email: Some("b@example.com".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Out".into(),
        markdown: "On its way".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    first.send(&draft, Duration::from_secs(60)).unwrap();
    let doubtful = first.send(&Draft { subject: "Gone out".into(), ..draft }, Duration::ZERO).unwrap();
    assert!(first.store().claim_outgoing(doubtful).unwrap() && first.store().note_handed_over(doubtful, 0).unwrap());
    drop(first);
    damage_accounts(dir.path());
    let report = recover(dir.path()).unwrap();
    assert_eq!((report.salvaged.added.drafts, report.without_account.accounts), (2, 1));
    assert_eq!(rimu_store::LostParts::of(&report.lost).outgoing_messages, 1, "the server may have it");
    let core = Core::open(dir.path()).unwrap();
    assert!(core.store().accounts().unwrap().is_empty());
    let left = core.store().left_drafts().unwrap().into_iter().map(|draft| draft.content);
    let left: Vec<_> = left.map(|draft| (draft.subject, draft.markdown, draft.to)).collect();
    let expected = [("Re: Parcel", "Thanks", "a@example.com"), ("Out", "On its way", "b@example.com")];
    assert_eq!(left, expected.map(|(subject, text, to)| (subject.into(), text.into(), vec![to.into()])));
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

/// A locked draft comes back whole: its text and the original and files it
/// has from encrypted mail are in the backup, and it is still to be encrypted.
#[test]
fn a_backup_holds_what_a_locked_draft_has_from_encrypted_mail() {
    let (old, new) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let (source, _, draft) = core(old.path());
    assert!(!source.search_encrypted_mail());
    let mut content = source.store().draft(draft).unwrap();
    content.encrypt = true;
    content.may_hold_original = true;
    content.attachments = vec![rimu_store::DraftAttachment {
        filename: "terms.txt".into(),
        mime: "text/plain".into(),
        data: b"4,200 euros".to_vec(),
        inline_cid: None,
        reduce_file_size: false,
    }];
    source.store().save_draft(Some(draft), &content, 6).unwrap();
    let file = old.path().join("mine.rimubackup");
    source.export_backup(&file).unwrap();
    let core = Core::open(new.path()).unwrap();
    core.import_backup(&file, new.path()).unwrap();
    let restored = core.store().draft(core.store().drafts().unwrap()[0].id).unwrap();
    assert!(restored.encrypt && restored.may_hold_original);
    assert_eq!((&restored.markdown, &restored.attachments), (&content.markdown, &content.attachments));
    assert!(restored.quoted.unwrap().html.contains("Hello"));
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
        encrypt: false,
        may_hold_original: false,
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
