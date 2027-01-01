//! Mail without a `Message-ID` keeps its identity when an earlier version
//! gave it an id with another first word.

use std::path::Path;

use rimu_core::Core;
use rimu_mime::{no_extract, parse_message};
use rimu_store::{AccountId, Backup, DraftContent, Flags, Location, MailboxId, MailboxRole, Origin, ThreadId};

/// Mail as the server has it, without a `Message-ID`.
const PLAIN: &[u8] = b"From: Cron <cron@example.org>\r\nTo: me@example.com\r\nSubject: Report\r\n\
    Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nAll jobs ran.\r\n";

/// An account with an Inbox. Input: the core. Returns both.
fn account(core: &Core) -> (AccountId, MailboxId) {
    let me = core.store().add_account("me@example.com", "Me").unwrap();
    (me, core.store().upsert_mailbox(me, "INBOX", Some(MailboxRole::Inbox)).unwrap())
}

/// Store a message as sync does.
///
/// Inputs: the core, the mailbox, the UID and the raw message. Returns its
/// row id and its conversation.
fn receive(core: &Core, mailbox: MailboxId, uid: u32, raw: &[u8]) -> (u64, ThreadId) {
    let parsed = parse_message(raw, &no_extract).unwrap();
    let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
    let stored = core.store().ingest(&location, raw, &parsed).unwrap();
    (stored.doc_id, stored.thread)
}

/// Give every stored synthetic id the form an earlier version wrote.
///
/// Input: the data directory. The ids are changed behind the store's back.
fn age_ids(dir: &Path) {
    let conn = rusqlite::Connection::open(dir.join("store").join("rimu.db")).unwrap();
    for (table, column) in [("message", "message_id"), ("thread_ref", "ref"), ("draft", "message_id")] {
        let sql = format!(
            "UPDATE {table} SET {column} = 'former' || substr({column}, 5) WHERE {column} GLOB 'rimu-*@synthetic'"
        );
        conn.execute(&sql, []).unwrap();
    }
}

/// A backup an earlier version made finds the mail it names when that is
/// downloaded again: the snooze and what a draft answers come back.
#[test]
fn a_backup_with_former_ids_finds_its_mail_again() {
    for origin in [Origin::Own, Origin::ChosenFile] {
        let old = tempfile::tempdir().unwrap();
        let core = Core::open(old.path()).unwrap();
        let (me, inbox) = account(&core);
        let (message, thread) = receive(&core, inbox, 1, PLAIN);
        // Far enough ahead for whatever time the test runs at.
        let until = 4_000_000_000;
        assert!(core.store().snooze_thread(thread, until).unwrap());
        let reply = DraftContent {
            account: me,
            from: None,
            to: vec!["cron@example.org".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Re: Report".into(),
            markdown: "Thanks".into(),
            in_reply_to: Some(message),
            quoted: None,
            attachments: Vec::new(),
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        };
        core.save_draft(None, &reply, 0).unwrap();
        age_ids(old.path());
        let file = old.path().join("export.rimubackup");
        core.export_backup(&file).unwrap();

        let new = tempfile::tempdir().unwrap();
        let core = Core::open(new.path()).unwrap();
        match origin {
            Origin::Own => {
                let backup = Backup::read(&file).unwrap();
                core.store().restore_backup(&backup, origin, 0).unwrap();
            }
            Origin::ChosenFile => {
                core.import_backup(&file, new.path()).unwrap();
            }
        }
        let me = core.store().accounts().unwrap()[0].id;
        let inbox = core.store().upsert_mailbox(me, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let (message, thread) = receive(&core, inbox, 7, PLAIN);
        assert_eq!(core.store().snooze_state(thread).unwrap().0, Some(until), "{origin:?}");
        let draft = core.store().drafts().unwrap()[0].id;
        assert_eq!(core.store().draft(draft).unwrap().in_reply_to, Some(message), "{origin:?}");
    }
}

/// A reply sent by an earlier version names the message by the id it had
/// then. It is in one conversation with it, whichever arrives first.
#[test]
fn a_reply_that_names_a_former_id_joins_the_conversation() {
    let id = parse_message(PLAIN, &no_extract).unwrap().message_id;
    let former = id.replacen("rimu-", "former-", 1);
    let reply = format!(
        "Message-ID: <reply@example.com>\r\nIn-Reply-To: <{former}>\r\nReferences: <{former}>\r\n\
         Subject: Re: Report\r\n\r\nThanks\r\n"
    );
    for order in [[PLAIN, reply.as_bytes()], [reply.as_bytes(), PLAIN]] {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let (_, inbox) = account(&core);
        let (_, first) = receive(&core, inbox, 1, order[0]);
        let (_, second) = receive(&core, inbox, 2, order[1]);
        assert_eq!(first, second);
    }
}
