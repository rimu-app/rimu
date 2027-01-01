//! Tests of what a recovery does with things of an account of which nothing
//! says any more which one it was: its row cannot be read, and no backup has it.

use super::fixture::{full_store, raw, receive, thread_of, NOW};
use super::omissions::{LostFile, LostFiles, LostParts};
use super::recovery::tests::{places, spoil_tables};
use super::recovery::{recover_keeping_unsent, RecoveryPlaces};
use super::recovery_row_tests::recovered;
use super::summary::Counts;
use crate::{
    AccountId, DraftAttachment, DraftContent, DraftId, InviteAnswer, InviteKey, MailboxRole, MatchMode, NewOutgoing,
    OutboxId, RemovedOutgoing, RuleActionKind, RuleCondition, RuleDraft, RuleField, RuleTest, Store,
    StoredInviteAnswer,
};

/// The saved reply of [`full_store`], moved to an account made just now, with
/// another text and other bytes in its file.
///
/// Input: the store. Returns the account and the draft.
fn move_reply(store: &Store) -> (AccountId, DraftId) {
    let account = store.add_account("new@example.com", "New").unwrap();
    let draft = store.drafts().unwrap()[0].id;
    let content = DraftContent {
        account,
        markdown: "The answer as it is now".into(),
        attachments: vec![DraftAttachment {
            filename: "plan.txt".into(),
            mime: "text/plain".into(),
            data: b"the plan as it is now".to_vec(),
            ..DraftAttachment::default()
        }],
        ..store.draft(draft).unwrap()
    };
    (account, store.save_draft(Some(draft), &content, NOW - 20).unwrap())
}

/// The drafts without an account: the text of each with the bytes of its files.
pub(super) fn left(store: &Store) -> Vec<(String, Vec<String>)> {
    let bytes = |file: DraftAttachment| String::from_utf8(file.data).unwrap();
    let drafts = store.left_drafts().unwrap().into_iter();
    drafts.map(|draft| (draft.content.markdown, draft.content.attachments.into_iter().map(bytes).collect())).collect()
}

/// A store with one of everything in a new directory. Returns the
/// directory, which must be kept, the places and the store.
pub(super) fn start() -> (tempfile::TempDir, RecoveryPlaces, Store) {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    (dir, places, store)
}

/// A draft was moved to an account that is newer than the backup, and the
/// list of accounts cannot be read: it is there as it was left, without an
/// account, and the version of the backup is not.
#[test]
fn a_draft_of_an_account_that_no_backup_has_stays_without_one() {
    let (_dir, places, store) = start();
    store.back_up_now(&places.backups, NOW - 40).unwrap();
    move_reply(&store);
    let (store, report) = recovered(&places, store, &["account"]);
    assert!(!report.salvaged_all && report.lost.is_empty(), "{report:?}");
    assert_eq!(store.accounts().unwrap().len(), 2, "those of the backup");
    assert!(store.drafts().unwrap().is_empty(), "nobody knows from which account it was to go");
    let expected = [
        ("Written before it went".to_string(), vec!["left behind".to_string()]),
        ("The answer as it is now".to_string(), vec!["the plan as it is now".to_string()]),
    ];
    assert_eq!(left(&store), expected);
}

/// The same without any backup, for the drafts of every account.
#[test]
fn drafts_stay_when_no_account_is_known_at_all() {
    let (_dir, places, store) = start();
    move_reply(&store);
    let (store, report) = recovered(&places, store, &["account"]);
    assert!(!report.salvaged_all && report.from_backup.is_none(), "{report:?}");
    assert_eq!(LostParts::of(&report.lost), LostParts { outgoing_messages: 1, ..LostParts::default() });
    assert_eq!((store.accounts().unwrap().len(), report.salvaged.added.drafts), (0, 2));
    let texts: Vec<String> = left(&store).into_iter().map(|(text, _)| text).collect();
    assert_eq!(texts, ["Written before it went", "The answer as it is now"]);
}

/// What was read of an account whose own row could not be has the ids of messages
/// in the form an earlier version wrote. They are as the store keeps them now,
/// or the mail that comes would not be recognised.
#[test]
fn ids_of_an_unread_account_get_the_present_form() {
    let (_dir, places, store) = start();
    store.back_up_now(&places.backups, NOW - 40).unwrap();
    let (former, current) = (format!("former-{0:032}@synthetic", 1), format!("rimu-{0:032}@synthetic", 1));
    let sql = "UPDATE message SET message_id = ?1";
    store.write(|tx| Ok(tx.execute(&format!("{sql} WHERE message_id = 'one@x.example'"), [&former])?)).unwrap();
    let (store, _) = recovered(&places, store, &["account"]);
    let sql = "SELECT message_id FROM waiting_snooze_message";
    let id: String = store.read(|conn| Ok(conn.query_row(sql, [], |row| row.get(0))?)).unwrap();
    assert_eq!(id, current);
}

/// Queue a message. Inputs: the store, its account and whom it is for.
fn queue(store: &Store, account: AccountId, to: &str) -> OutboxId {
    let message = NewOutgoing {
        account,
        raw: &raw(to),
        mail_from: "new@example.com",
        rcpt_to: &[format!("{to}@example.org")],
        subject: to,
        thread_anchor: None,
        preview: "",
        encrypt: None,
        sign: None,
        footer: None,
        marks: None,
        files: &[],
    };
    store.enqueue_outgoing(&message, NOW - 10, 0).unwrap()
}

/// A draft made of an unsent message, as the core makes one.
pub(super) fn unsent(message: &RemovedOutgoing) -> DraftContent {
    DraftContent {
        account: message.item.account,
        from: Some(message.item.mail_from.clone()),
        to: message.item.rcpt_to.clone(),
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: message.item.subject.clone(),
        markdown: "Unsent".into(),
        in_reply_to: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

/// Everything else of such an account: an unsent message becomes a draft if
/// the server cannot have it, and nothing waits to be sent. What makes no sense
/// without the account is counted in the report.
#[test]
fn the_report_says_what_an_unknown_account_had() {
    for has_backup in [true, false] {
        let (_dir, places, store) = start();
        let old: Vec<AccountId> = store.accounts().unwrap().into_iter().map(|account| account.id).collect();
        if has_backup {
            store.back_up_now(&places.backups, NOW - 40).unwrap();
        } else {
            old.into_iter().for_each(|account| drop(store.remove_account(account).unwrap()));
        }
        let account = store.add_account("new@example.com", "New").unwrap();
        store.add_sender_address(account, "other@example.com", "Other").unwrap();
        let inbox = store.upsert_listed_mailbox(account, "INBOX", Some(MailboxRole::Inbox), Some('/')).unwrap();
        let message = receive(&store, inbox, 1, "three");
        assert!(store.snooze_thread(thread_of(&store, message), NOW + 86_400).unwrap());
        let rule = RuleDraft {
            account,
            name: "Stars".into(),
            enabled: true,
            mode: MatchMode::All,
            conditions: vec![RuleCondition { field: RuleField::Subject, test: RuleTest::Contains, text: "x".into() }],
            actions: vec![RuleActionKind::Star.with_mailbox(None)],
        };
        store.create_rule(&rule).unwrap();
        let key = InviteKey { account, uid: "new@example.org", recurrence_id: "" };
        let answer = StoredInviteAnswer { sequence: 1, answer: InviteAnswer::Declined, answered_at: NOW - 3 };
        store.set_invite_answer(&key, &answer).unwrap();
        queue(&store, account, "waiting");
        let (doubtful, sent) = (queue(&store, account, "doubtful"), queue(&store, account, "sent"));
        assert!(store.claim_outgoing(doubtful).unwrap() && store.note_handed_over(doubtful, 0).unwrap());
        store.write(|tx| Ok(tx.execute("UPDATE outbox SET state = 'sent' WHERE id = ?1", [sent.0])?)).unwrap();

        spoil_tables(store, &places.store, &["account"]);
        let mut asked = Vec::new();
        let report = recover_keeping_unsent(&places, NOW, &mut |message| {
            asked.push((message.item.subject.clone(), message.item.delivery_doubt().is_some()));
            assert_eq!(message.raw.as_deref(), Some(&raw(&message.item.subject)[..]));
            message.item.delivery_doubt().is_none().then(|| unsent(message))
        })
        .unwrap();
        assert_eq!(asked, [("waiting".to_string(), false), ("doubtful".to_string(), true)]);
        let without = Counts { accounts: 1, aliases: 1, rules: 1, snoozes: 1, invite_answers: 1, ..Counts::default() };
        assert_eq!(report.without_account, without, "backup: {has_backup}");
        let file = crate::ContentHash::of(&raw("doubtful")).to_hex();
        let lost =
            [LostFile::OutgoingMessage { account, queued_at: NOW - 10, file }].into_iter().collect::<LostFiles>();
        assert_eq!(report.lost, lost);
        let store = Store::open(&places.store).unwrap();
        assert!(left(&store).contains(&("Unsent".to_string(), vec![])));
        let of_backup = if has_backup { 1 } else { 0 };
        assert_eq!(store.rules(None).unwrap().len(), of_backup);
        let subjects: Vec<String> = store
            .accounts()
            .unwrap()
            .into_iter()
            .flat_map(|account| store.outbox(account.id).unwrap())
            .map(|message| message.subject)
            .collect();
        assert_eq!(subjects, vec!["On its way"; of_backup], "held, of an account of the backup");
    }
}

/// Write a value into the store as damage may leave it. Inputs: the store and
/// a statement that changes one row.
fn damage(store: &Store, sql: &str) {
    assert_eq!(store.write(|tx| Ok(tx.execute(sql, [])?)).unwrap(), 1, "{sql}");
}

/// The subjects of the messages in all outboxes.
pub(super) fn waiting(store: &Store) -> Vec<String> {
    let accounts = store.accounts().unwrap().into_iter();
    accounts.flat_map(|account| store.outbox(account.id).unwrap()).map(|message| message.subject).collect()
}

/// An account can be read, but what it has for an address is none, so it is not
/// put back: what was written in it stays, without an account.
#[test]
fn drafts_of_an_account_whose_address_is_none_stay_without_one() {
    for address in ["'broken'", "''", "'me@example.com\nRCPT'", "'@example.com'", "X'FF'", "7"] {
        let (_dir, places, store) = start();
        damage(&store, &format!("UPDATE account SET email = {address} WHERE email = 'me@example.com'"));
        spoil_tables(store, &places.store, &["mailbox_message"]);
        let report = recover_keeping_unsent(&places, NOW, &mut |message| Some(unsent(message))).unwrap();
        assert!(report.lost.is_empty(), "{address:?}: {report:?}");
        let without = Counts {
            accounts: 1,
            signatures: 1,
            aliases: 1,
            rules: 1,
            snoozes: 1,
            invite_answers: 1,
            ..Counts::default()
        };
        assert_eq!(report.without_account, without, "{address:?}");
        let store = Store::open(&places.store).unwrap();
        assert_eq!(store.accounts().unwrap().len(), 1, "{address:?}");
        let expected = [
            ("Written before it went".to_string(), vec!["left behind".to_string()]),
            ("An unsent answer".to_string(), vec!["the plan".to_string()]),
            ("Unsent".to_string(), vec![]),
        ];
        assert_eq!(left(&store), expected, "{address:?}");
    }
}

/// A backup knows the address of such an account, so nothing is without one,
/// whether or not the list of accounts has gaps besides.
#[test]
fn a_backup_gives_an_account_its_address_back() {
    for table in ["mailbox_message", "account_address"] {
        let (_dir, places, store) = start();
        store.back_up_now(&places.backups, NOW - 40).unwrap();
        damage(&store, "UPDATE account SET email = 'broken', label = 'Mine' WHERE email = 'me@example.com'");
        let (store, report) = recovered(&places, store, &[table]);
        assert!(report.lost.is_empty() && report.without_account == Counts::default(), "{table}: {report:?}");
        let accounts: Vec<_> = store.accounts().unwrap().into_iter().map(|one| (one.email, one.label)).collect();
        let expected = [("me@example.com", "Mine"), ("me@work.example", "")];
        assert_eq!(accounts, expected.map(|(email, label)| (email.to_string(), label.to_string())), "{table}");
        let drafts: Vec<String> = store.drafts().unwrap().into_iter().map(|draft| draft.subject).collect();
        assert_eq!((drafts, left(&store).len()), (vec!["Re: two".to_string()], 1), "{table}");
        assert_eq!(waiting(&store), ["On its way"], "{table}");
        assert_eq!(store.rules(None).unwrap().len(), 1, "{table}");
    }
}

/// The newest backup was made after the damage and has no address either: an
/// older one knows it.
#[test]
fn an_older_backup_gives_an_account_its_address_back() {
    for tables in [&["mailbox_message"][..], &["draft", "outbox"]] {
        let (_dir, places, store) = start();
        store.back_up_now(&places.backups, NOW - 50).unwrap();
        damage(&store, "UPDATE account SET email = X'FF' WHERE email = 'me@example.com'");
        store.back_up_now(&places.backups, NOW - 40).unwrap();
        let (store, report) = recovered(&places, store, tables);
        assert!(report.lost.is_empty() && report.without_account == Counts::default(), "{tables:?}: {report:?}");
        let drafts: Vec<String> = store.drafts().unwrap().into_iter().map(|draft| draft.subject).collect();
        assert_eq!((drafts, waiting(&store)), (vec!["Re: two".to_string()], vec!["On its way".to_string()]));
    }
}

/// The address of an account in a backup may be none as well, as it was made
/// after the damage: what the backup alone has of it stays all the same.
#[test]
fn a_backup_gives_drafts_of_an_account_whose_address_is_none() {
    let (_dir, places, store) = start();
    damage(&store, "UPDATE account SET email = 'broken' WHERE email = 'me@example.com'");
    store.back_up_now(&places.backups, NOW - 40).unwrap();
    spoil_tables(store, &places.store, &["draft", "outbox"]);
    let report = recover_keeping_unsent(&places, NOW, &mut |message| Some(unsent(message))).unwrap();
    assert_eq!(report.without_account.accounts, 1);
    let store = Store::open(&places.store).unwrap();
    let texts: Vec<String> = left(&store).into_iter().map(|(text, _)| text).collect();
    assert_eq!(texts, ["Written before it went", "An unsent answer", "Unsent"]);
}

/// Two accounts with one address in two spellings become one, which has what
/// was written in both.
#[test]
fn accounts_with_one_address_keep_what_was_written_in_both() {
    for has_backup in [false, true] {
        let (_dir, places, store) = start();
        let me = store.accounts().unwrap()[0].id;
        let (other, _) = move_reply(&store);
        damage(&store, "UPDATE account SET email = 'me@b\u{fc}cher.example' WHERE email = 'me@example.com'");
        damage(&store, "UPDATE account SET email = 'me@xn--bcher-kva.example' WHERE email = 'new@example.com'");
        let content = DraftContent {
            account: me,
            markdown: "Of the first".into(),
            attachments: Vec::new(),
            ..store.draft(store.drafts().unwrap()[0].id).unwrap()
        };
        store.save_draft(None, &content, NOW - 10).unwrap();
        queue(&store, other, "second");
        if has_backup {
            store.back_up_now(&places.backups, NOW - 5).unwrap();
        }
        let (store, report) = recovered(&places, store, &["mailbox_message", "outbox_file"]);
        assert_eq!(report.without_account, Counts::default());
        assert_eq!(store.accounts().unwrap().len(), 2, "with the one at work");
        let texts = |draft: crate::DraftSummary| store.draft(draft.id).unwrap().markdown;
        let mut texts: Vec<String> = store.drafts().unwrap().into_iter().map(texts).collect();
        texts.sort();
        assert_eq!(texts, ["Of the first", "The answer as it is now"], "backup: {has_backup}");
        let mut subjects = waiting(&store);
        subjects.sort();
        assert_eq!(subjects, ["On its way", "second"], "backup: {has_backup}");
    }
}

/// A message in the outbox of a good account that cannot be sent, as its own
/// addresses are none: it becomes a draft instead of going.
#[test]
fn an_unsent_message_with_a_damaged_envelope_becomes_a_draft() {
    for damaged in ["mail_from = 'broken'", "rcpt_to = '[]'"] {
        let (_dir, places, store) = start();
        damage(&store, &format!("UPDATE outbox SET {damaged}"));
        spoil_tables(store, &places.store, &["mailbox_message"]);
        let report = recover_keeping_unsent(&places, NOW, &mut |message| Some(unsent(message))).unwrap();
        assert_eq!((report.without_account, report.salvaged.unusable), (Counts::default(), 0), "{damaged}");
        let store = Store::open(&places.store).unwrap();
        assert_eq!(waiting(&store), Vec::<String>::new());
        assert!(left(&store).contains(&("Unsent".to_string(), vec![])), "{damaged}");
        assert_eq!(store.drafts().unwrap().len(), 1);
    }
}

/// The files of a message that becomes a draft are looked for in the backups like
/// those of any other: the raw message and the original of its picture, whether
/// the message was read or is one that only the backup has.
#[test]
fn an_unsent_message_that_becomes_a_draft_has_its_files_from_a_backup() {
    let (raw, photo) = (raw("outgoing"), b"the whole photo".to_vec());
    let (sender, account) = ("UPDATE outbox SET mail_from = 'broken'", "UPDATE outbox SET account_id = 3");
    // The database has it, or only the newest backup, which lacks the files.
    for (damaged, table) in [(sender, "mailbox_message"), (account, "mailbox_message"), (sender, "outbox")] {
        for gone in [&[&raw, &photo][..], &[&photo], &[&raw]] {
            let case = format!("{damaged}, {table}, {} gone", gone.len());
            let (_dir, places, store) = start();
            store.back_up_now(&places.backups, NOW - 50).unwrap();
            let files: Vec<_> = gone.iter().map(|bytes| crate::ContentHash::of(bytes)).collect();
            files.iter().for_each(|hash| std::fs::remove_file(store.blobs.path_of(hash)).unwrap());
            if damaged == account {
                // No backup says which one this is.
                assert_eq!(store.add_account("new@example.com", "New").unwrap(), AccountId(3));
                damage(&store, "UPDATE account SET email = 'broken' WHERE id = 3");
            }
            damage(&store, damaged);
            if table == "outbox" {
                store.back_up_now(&places.backups, NOW - 40).unwrap();
            }
            spoil_tables(store, &places.store, &[table]);
            let mut asked = Vec::new();
            let report = recover_keeping_unsent(&places, NOW, &mut |message| {
                let files: Vec<_> = message.files.iter().map(|file| file.data.clone()).collect();
                asked.push((message.raw.clone(), files));
                Some(unsent(message))
            })
            .unwrap();
            assert_eq!(asked, [(Some(raw.clone()), vec![Some(photo.clone())])], "{case}");
            assert!(report.lost.is_empty(), "{case}: {report:?}");
            let store = Store::open(&places.store).unwrap();
            assert_eq!(waiting(&store), Vec::<String>::new(), "{case}: never sent by itself");
            assert!(left(&store).contains(&("Unsent".to_string(), vec![])), "{case}");
            for hash in &files {
                assert!(!store.blobs.path_of(hash).exists(), "{case}: nothing needs it now");
            }
        }
    }
}
