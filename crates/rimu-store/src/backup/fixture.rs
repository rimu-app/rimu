//! A made-up store with one of everything a backup holds, for the tests.

use std::path::Path;

use rimu_model::ParsedMessage;

use crate::db::Store;
use crate::types::*;
use crate::*;

/// The time the tests take place at, Unix seconds.
pub(super) const NOW: i64 = 1_798_000_000;

/// A message of the fixture as a server has it. Input: the part of its id
/// before the `@`. Returns the raw message.
pub(super) fn raw(id: &str) -> Vec<u8> {
    format!("Message-ID: <{id}@x.example>\r\nSubject: {id}\r\n\r\nText of {id}\r\n").into_bytes()
}

/// Store a message as sync does. Inputs: the store, its mailbox, its UID and
/// its id as for [`raw`]. Returns its row id.
pub(super) fn receive(store: &Store, mailbox: MailboxId, uid: u32, id: &str) -> u64 {
    let parsed = ParsedMessage {
        message_id: format!("{id}@x.example"),
        subject: id.into(),
        date: Some(NOW),
        ..ParsedMessage::default()
    };
    let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
    store.ingest(&location, &raw(id), &parsed).unwrap().doc_id
}

/// The thread of a message.
pub(super) fn thread_of(store: &Store, message: u64) -> ThreadId {
    store
        .read(|conn| Ok(conn.query_row("SELECT thread_id FROM message WHERE id = ?1", [message as i64], |r| r.get(0))?))
        .map(ThreadId)
        .unwrap()
}

/// Make a store with one of everything.
///
/// Input: the store directory. The account `me@example.com` has mail
/// (`one`, `two` in the Inbox), an alias, a rule, a snooze on `one`, an
/// answer to `two` as a draft with a file, and a queued message with a
/// picture that it has smaller; there are
/// also a second account, a draft without one that has a file, a template with a file, and an entry in each
/// global list.
pub(super) fn full_store(dir: &Path) -> Store {
    let store = Store::open(dir).unwrap();
    let me = store.add_account("me@example.com", "Me").unwrap();
    let work = store.add_account("me@work.example", "Me at work").unwrap();
    store.set_secured_imap_server(me, "imap.example.com", 993, crate::ImapSecurity::StartTls).unwrap();
    store.set_smtp_server(me, "smtp.example.com", 465).unwrap();
    store.set_label(me, "Private").unwrap();
    store.set_signature(me, "Best,\nMe").unwrap();
    store.set_username(work, Some("worker")).unwrap();
    store.add_sender_address(me, "alias@example.com", "Alias").unwrap();
    store.set_default_sender(me, "alias@example.com").unwrap();
    let inbox = store.upsert_listed_mailbox(me, "INBOX", Some(MailboxRole::Inbox), Some('/')).unwrap();
    let bills = store.upsert_listed_mailbox(me, "Work/Bills", None, Some('/')).unwrap();
    let one = receive(&store, inbox, 1, "one");
    let two = receive(&store, inbox, 2, "two");
    assert!(store.snooze_thread(thread_of(&store, one), NOW + 86_400).unwrap());
    let rule = RuleDraft {
        account: me,
        name: "Bills".into(),
        enabled: true,
        mode: MatchMode::All,
        conditions: vec![RuleCondition { field: RuleField::Subject, test: RuleTest::Contains, text: "invoice".into() }],
        actions: vec![RuleActionKind::MoveTo.with_mailbox(Some(bills))],
    };
    store.create_rule(&rule).unwrap();
    let draft = DraftContent {
        account: me,
        from: None,
        to: vec!["friend@example.org".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Re: two".into(),
        markdown: "An unsent answer".into(),
        in_reply_to: Some(two),
        quoted: None,
        attachments: vec![DraftAttachment {
            filename: "plan.txt".into(),
            mime: "text/plain".into(),
            data: b"the plan".to_vec(),
            ..DraftAttachment::default()
        }],
        adds_signature: Some(false),
        encrypt: true,
        may_hold_original: true,
    };
    store.save_draft(None, &draft, NOW - 50).unwrap();
    let left = DraftContent {
        account: NO_ACCOUNT,
        subject: "Of a removed account".into(),
        markdown: "Written before it went".into(),
        in_reply_to: None,
        attachments: vec![DraftAttachment {
            filename: "left.txt".into(),
            mime: "text/plain".into(),
            data: b"left behind".to_vec(),
            ..DraftAttachment::default()
        }],
        ..draft
    };
    store.keep_left_draft(None, &left, None, NOW - 40).unwrap();
    let outgoing = NewOutgoing {
        account: me,
        raw: &raw("outgoing"),
        mail_from: "me@example.com",
        rcpt_to: &["friend@example.org".to_string()],
        subject: "On its way",
        thread_anchor: Some("two@x.example"),
        preview: "Text",
        encrypt: Some(crate::OutgoingEncryption::Pgp),
        sign: None,
        footer: None,
        marks: None,
        files: &[AttachedFile {
            inline_cid: None,
            place: 0,
            filename: "photo.heic".into(),
            mime: "image/heic".into(),
            reduce_file_size: true,
            data: Some(b"the whole photo".to_vec()),
        }],
    };
    store.enqueue_outgoing(&outgoing, NOW - 5, 0).unwrap();
    let file = store.store_template_file("price.pdf", "application/pdf", b"prices").unwrap();
    store.save_template(None, "Offer", "Our offer", "Hello, *you*", &[file]).unwrap();
    store.save_search("Unread bills", "is:unread bill", SavedSearchSort::NewestFirst).unwrap();
    store.block_sender("spam@example.net", NOW - 9).unwrap();
    store.allow_remote_sender("news@example.org", NOW - 8).unwrap();
    store.add_unsubscribe_request("shop@example.org", NOW - 7).unwrap();
    store.set_setting("search-encrypted-mail", "1").unwrap();
    let key = InviteKey { account: me, uid: "event@example.org", recurrence_id: "" };
    let answer = StoredInviteAnswer { sequence: 2, answer: InviteAnswer::Accepted, answered_at: NOW - 6 };
    store.set_invite_answer(&key, &answer).unwrap();
    let pgp = NewPgpKey {
        fingerprint: "ABCDEF0123456789ABCDEF0123456789ABCDEF01",
        key_ids: &["ABCDEF0123456789".to_string()],
        email: "friend@example.org",
        key: b"made-up key",
        announced_at: 5,
        source: PgpKeySource::File,
    };
    store.save_pgp_key(&pgp, NOW - 4, &|_| None).unwrap();
    store
}

/// The local-only data of a store without what differs by design between a
/// store and one it was restored into: account ids, the outbox's state and
/// the random keys of drafts, unsent messages, rules, snoozes, templates and
/// their files.
pub(super) fn comparable(store: &Store) -> super::data::LocalData {
    let snapshot = store.read(|conn| Ok(super::snapshot::Snapshot::read(conn, &store.template_files))).unwrap();
    assert!(snapshot.incomplete.is_empty(), "{:?}", snapshot.incomplete);
    let mut data = snapshot.data;
    for account in &mut data.accounts {
        account.id = 0;
        for rule in &mut account.rules {
            rule.key.clear();
            rule.revision.clear();
        }
        account.snoozes.iter_mut().for_each(|snooze| snooze.key.clear());
        for message in &mut account.outbox {
            message.state.clear();
            message.last_error = None;
            message.in_doubt = false;
            message.key.clear();
        }
    }
    data.all_drafts_mut().for_each(|draft| draft.key.clear());
    for template in &mut data.templates {
        template.key.clear();
        template.files.iter_mut().for_each(|file| file.key.clear());
    }
    data
}
