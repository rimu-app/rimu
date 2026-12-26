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
    OutboxId, RuleActionKind, RuleCondition, RuleDraft, RuleField, RuleTest, Store, StoredInviteAnswer,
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
fn left(store: &Store) -> Vec<(String, Vec<String>)> {
    let bytes = |file: DraftAttachment| String::from_utf8(file.data).unwrap();
    let drafts = store.left_drafts().unwrap().into_iter();
    drafts.map(|draft| (draft.content.markdown, draft.content.attachments.into_iter().map(bytes).collect())).collect()
}

/// A store with one of everything in a new directory. Returns the
/// directory, which must be kept, the places and the store.
fn start() -> (tempfile::TempDir, RecoveryPlaces, Store) {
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
        sign: None,
        footer: None,
        marks: None,
        files: &[],
    };
    store.enqueue_outgoing(&message, NOW - 10, 0).unwrap()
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
            let content = DraftContent {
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
                adds_signature: None,
            };
            message.item.delivery_doubt().is_none().then_some(content)
        })
        .unwrap();
        assert_eq!(asked, [("waiting".to_string(), false), ("doubtful".to_string(), true)]);
        let without = Counts { accounts: 1, aliases: 1, rules: 1, snoozes: 1, invite_answers: 1, ..Counts::default() };
        assert_eq!(report.without_account, without, "backup: {has_backup}");
        let file = crate::ContentHash::of(&raw("doubtful")).to_hex();
        let lost = [LostFile::OutgoingMessage { account, queued_at: NOW - 10, file }].into_iter().collect::<LostFiles>();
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
