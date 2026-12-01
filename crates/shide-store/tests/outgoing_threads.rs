//! Outgoing mail inside its conversation: the thread's waiting rows, the
//! conversation list while a reply waits, and the delivered message filed
//! locally and merged with the server's copy.

use shide_model::{Address, ParsedMessage};
use shide_store::{AccountId, Flags, Location, MailboxId, MailboxRole, NewOutgoing, OutboxId, Scope, Store, ThreadId};

/// A store with one account, its inbox and its Sent mailbox, and one
/// unread inbox message `a@x` (date 100) from Anna.
struct Fixture {
    _dir: tempfile::TempDir,
    store: Store,
    account: AccountId,
    inbox: MailboxId,
    sent: MailboxId,
    thread: ThreadId,
}

/// Build a parsed message.
///
/// Inputs: its Message-ID, the ids it refers to, its date and preview. Returns the message.
fn parsed(message_id: &str, references: &[&str], date: i64, preview: &str) -> ParsedMessage {
    ParsedMessage {
        message_id: message_id.into(),
        references: references.iter().map(|r| r.to_string()).collect(),
        date: Some(date),
        subject: "Plans".into(),
        from: vec![Address { name: Some("Anna".into()), email: Some("anna@example.com".into()) }],
        preview: preview.into(),
        ..Default::default()
    }
}

/// Open the fixture.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let sent = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    let thread = store.ingest(&location, b"anna's mail", &parsed("a@x", &[], 100, "Shall we?")).unwrap().thread;
    Fixture { _dir: dir, store, account, inbox, sent, thread }
}

impl Fixture {
    /// Queue a reply to `a@x` (or new mail with no anchor) at time `now`.
    ///
    /// Inputs: the raw bytes, the anchor and the time. Returns the outbox id.
    fn queue(&self, raw: &[u8], anchor: Option<&str>, now: i64) -> OutboxId {
        let rcpt = vec!["anna@example.com".to_string()];
        let outgoing = NewOutgoing {
            account: self.account,
            raw,
            mail_from: "me@example.com",
            rcpt_to: &rcpt,
            subject: "Re: Plans",
            thread_anchor: anchor,
            preview: "Yes, Friday works.",
        };
        self.store.enqueue_outgoing(&outgoing, now, 5).unwrap()
    }
}

#[test]
fn a_waiting_reply_belongs_to_its_thread() {
    let f = fixture();
    let reply = f.queue(b"my reply", Some("a@x"), 500);
    let _new = f.queue(b"new mail", None, 501);
    let rows = f.store.outgoing_in_thread(f.thread).unwrap();
    assert_eq!(rows.iter().map(|r| r.id).collect::<Vec<_>>(), vec![reply]);
    assert_eq!(rows[0].preview, "Yes, Friday works.");
    assert_eq!(f.store.outgoing_thread(reply).unwrap(), Some(f.thread));
    assert_eq!(f.store.outgoing_thread(_new).unwrap(), None);

    // A failed one still shows; an accepted one does not.
    f.store.fail_outgoing(reply, "550 no", true).unwrap();
    assert_eq!(f.store.outgoing_in_thread(f.thread).unwrap().len(), 1);
    f.store.mark_outgoing_sent(reply, true).unwrap();
    assert!(f.store.outgoing_in_thread(f.thread).unwrap().is_empty());
}

#[test]
fn the_list_row_takes_the_waiting_reply_and_reverts_on_cancel() {
    let f = fixture();
    // Another, newer conversation sits above at first.
    let other = Location { mailbox: f.inbox, uid: 2, flags: Flags::SEEN, modseq: None };
    f.store.ingest(&other, b"newer", &parsed("b@x", &[], 300, "Other")).unwrap();
    let before = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();
    assert_eq!(before[0].newest.preview, "Other");

    let reply = f.queue(b"my reply", Some("a@x"), 500);
    let rows = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();
    let top = &rows[0];
    assert_eq!(top.newest.thread, f.thread, "moves to the top by the send time");
    assert_eq!(top.newest.date, Some(500));
    assert_eq!(top.newest.preview, "Yes, Friday works.");
    assert_eq!(top.count, 2);
    assert!(!top.newest.flags.contains(Flags::SEEN), "still unread, as before");

    assert!(f.store.cancel_outgoing(reply).unwrap());
    let after = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();
    assert_eq!(after, before);
}

#[test]
fn a_delivered_reply_keeps_its_conversation_on_top() {
    let f = fixture();
    let other = Location { mailbox: f.inbox, uid: 2, flags: Flags::SEEN, modseq: None };
    f.store.ingest(&other, b"newer", &parsed("b@x", &[], 300, "Other")).unwrap();
    let reply = f.queue(b"my reply", Some("a@x"), 500);
    let waiting = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();

    let mine = parsed("r@me", &["a@x"], 500, "Yes, Friday works.");
    f.store.file_sent_locally(f.account, reply, b"my reply", &mine).unwrap().unwrap();
    f.store.mark_outgoing_sent(reply, true).unwrap();
    let delivered = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();
    assert_eq!(delivered[0].newest.thread, f.thread, "stays on top by the sent time");
    assert_eq!(delivered[0].newest.date, Some(500));
    assert_eq!(delivered[0].newest.preview, "Yes, Friday works.");
    assert_eq!(delivered[0].count, 2);
    assert!(!delivered[0].newest.flags.contains(Flags::SEEN), "read state is the inbox message's");
    assert_eq!(delivered[0].mailbox, f.inbox);
    assert_eq!(delivered[0].newest.doc_id, waiting[0].newest.doc_id, "the row is still the inbox message");

    // The server's copy changes nothing; a newer received message takes over again.
    let copy = Location { mailbox: f.sent, uid: 9, flags: Flags::SEEN, modseq: None };
    f.store.ingest(&copy, b"my reply", &mine).unwrap();
    assert_eq!(f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap(), delivered);
    let answer = Location { mailbox: f.inbox, uid: 3, flags: Flags::default(), modseq: None };
    f.store.ingest(&answer, b"anna again", &parsed("c@x", &["a@x", "r@me"], 700, "Great.")).unwrap();
    let rows = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();
    assert_eq!((rows[0].newest.date, rows[0].newest.preview.as_str(), rows[0].count), (Some(700), "Great.", 3));

    // Sent mail in a thread with nothing in the list's scope adds no row there.
    let lone = Location { mailbox: f.sent, uid: 10, flags: Flags::SEEN, modseq: None };
    f.store.ingest(&lone, b"new mail", &parsed("n@me", &[], 900, "Hello")).unwrap();
    assert_eq!(f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap().len(), 2);
}

#[test]
fn delivered_mail_is_filed_locally_and_merges_with_the_same_bytes() {
    let f = fixture();
    let reply = f.queue(b"my reply", Some("a@x"), 500);
    let mine = parsed("r@me", &["a@x"], 500, "Yes, Friday works.");
    let filed = f.store.file_sent_locally(f.account, reply, b"my reply", &mine).unwrap().unwrap();
    f.store.mark_outgoing_sent(reply, true).unwrap();
    assert_eq!(filed.thread, f.thread);

    let thread = f.store.thread_messages(f.thread).unwrap();
    assert_eq!(thread.len(), 2);
    assert!(thread[1].flags.contains(Flags::SEEN));
    assert!(f.store.outgoing_in_thread(f.thread).unwrap().is_empty());
    let rows = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();
    assert_eq!(rows[0].count, 2, "counted once: as a message, no longer as outgoing");
    assert!(f.store.mailbox_copies(f.sent).unwrap().is_empty(), "sync never sees the placeholder");

    // The server's copy in Sent (same bytes) joins the same message.
    let copy = Location { mailbox: f.sent, uid: 9, flags: Flags::SEEN, modseq: None };
    let merged = f.store.ingest(&copy, b"my reply", &mine).unwrap();
    assert_eq!((merged.doc_id, merged.is_new), (filed.doc_id, false));
    assert_eq!(f.store.thread_messages(f.thread).unwrap().len(), 2);
    assert_eq!(f.store.mailbox_copies(f.sent).unwrap().len(), 1);
    assert!(f.store.purge_orphans().unwrap().is_empty());
}

#[test]
fn a_server_copy_with_other_bytes_merges_by_message_id() {
    let f = fixture();
    let reply = f.queue(b"my reply", Some("a@x"), 500);
    let mine = parsed("r@me", &["a@x"], 500, "Yes, Friday works.");
    let filed = f.store.file_sent_locally(f.account, reply, b"my reply", &mine).unwrap().unwrap();
    f.store.mark_outgoing_sent(reply, false).unwrap();

    // Gmail files its own copy, whose bytes may differ.
    let copy = Location { mailbox: f.sent, uid: 3, flags: Flags::SEEN, modseq: None };
    let merged = f.store.ingest(&copy, b"my reply, as gmail keeps it", &mine).unwrap();
    assert_eq!((merged.doc_id, merged.is_new), (filed.doc_id, false));
    assert_eq!(f.store.thread_messages(f.thread).unwrap().len(), 2, "never shown twice");
    assert_eq!(f.store.raw_message(filed.doc_id).unwrap(), b"my reply, as gmail keeps it");
}

#[test]
fn no_sent_mailbox_files_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let mine = parsed("r@me", &[], 500, "Hi");
    assert_eq!(store.file_sent_locally(account, OutboxId(1), b"x", &mine).unwrap(), None);
}
