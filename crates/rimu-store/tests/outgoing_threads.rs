//! Outgoing mail inside its conversation: the thread's waiting rows, the
//! conversation list while a reply waits, and the delivered message filed
//! locally and merged with the server's copy.

use rimu_model::{Address, ParsedMessage};
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole, NewOutgoing, OutboxId, Scope, Store, ThreadId};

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
            encrypt: None,
            sign: None,
            footer: None,
            marks: None,
            files: &[],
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

    // One being sent or failed still shows; an accepted one does not.
    assert!(f.store.claim_outgoing(reply).unwrap());
    assert_eq!(f.store.outgoing_in_thread(f.thread).unwrap().len(), 1);
    assert!(f.store.fail_outgoing(reply, "550 no", true).unwrap());
    assert_eq!(f.store.outgoing_in_thread(f.thread).unwrap().len(), 1);
    assert!(f.store.retry_outgoing(reply).unwrap());
    assert!(f.store.claim_outgoing(reply).unwrap());
    assert!(f.store.mark_outgoing_sent(reply, true).unwrap());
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
    assert!(f.store.claim_outgoing(reply).unwrap());
    assert!(f.store.mark_outgoing_sent(reply, true).unwrap());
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
    assert!(f.store.claim_outgoing(reply).unwrap());
    assert!(f.store.mark_outgoing_sent(reply, true).unwrap());
    assert_eq!(filed.thread, f.thread);

    let thread = f.store.thread_messages(f.thread, None, None).unwrap();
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
    assert_eq!(f.store.thread_messages(f.thread, None, None).unwrap().len(), 2);
    assert_eq!(f.store.mailbox_copies(f.sent).unwrap().len(), 1);
    assert!(f.store.purge_orphans(f.account).unwrap().is_empty());
}

#[test]
fn a_server_copy_with_other_bytes_merges_by_message_id() {
    let f = fixture();
    let reply = f.queue(b"my reply", Some("a@x"), 500);
    let mine = parsed("r@me", &["a@x"], 500, "Yes, Friday works.");
    let filed = f.store.file_sent_locally(f.account, reply, b"my reply", &mine).unwrap().unwrap();
    assert!(f.store.claim_outgoing(reply).unwrap());
    assert!(f.store.mark_outgoing_sent(reply, false).unwrap());

    // Gmail files its own copy, whose bytes may differ.
    let copy = Location { mailbox: f.sent, uid: 3, flags: Flags::SEEN, modseq: None };
    let merged = f.store.ingest(&copy, b"my reply, as gmail keeps it", &mine).unwrap();
    assert_eq!((merged.doc_id, merged.is_new), (filed.doc_id, false));
    assert_eq!(f.store.thread_messages(f.thread, None, None).unwrap().len(), 2, "never shown twice");
    assert_eq!(f.store.raw_message(filed.doc_id).unwrap(), b"my reply, as gmail keeps it");
}

#[test]
fn a_server_copy_with_a_new_message_id_merges_by_the_original_one() {
    let f = fixture();
    let reply = f.queue(b"my reply", Some("a@x"), 500);
    let mine = parsed("r@me", &["a@x"], 500, "Yes, Friday works.");
    let filed = f.store.file_sent_locally(f.account, reply, b"my reply", &mine).unwrap().unwrap();
    assert!(f.store.claim_outgoing(reply).unwrap());
    assert!(f.store.mark_outgoing_sent(reply, false).unwrap());

    // Outlook files its own copy under a Message-ID of its own and names ours in a header.
    let theirs = parsed("srv@outlook", &["a@x"], 500, "Yes, Friday works.");
    let raw = b"Message-ID: <srv@outlook>\r\nSubject: Re: Plans\r\nX-Microsoft-Original-Message-ID:\r\n <r@me>\r\n\r\nmy reply";
    let copy = Location { mailbox: f.sent, uid: 3, flags: Flags::SEEN, modseq: None };
    let merged = f.store.ingest(&copy, raw, &theirs).unwrap();
    assert_eq!((merged.doc_id, merged.is_new, merged.thread), (filed.doc_id, false, f.thread));
    assert_eq!(f.store.thread_messages(f.thread, None, None).unwrap().len(), 2, "never shown twice");
    assert_eq!(f.store.mailbox_copies(f.sent).unwrap().len(), 1);
    assert_eq!(f.store.raw_message(filed.doc_id).unwrap(), raw);

    // An answer names the server's id and joins the conversation.
    let answer = Location { mailbox: f.inbox, uid: 2, flags: Flags::default(), modseq: None };
    let joined = f.store.ingest(&answer, b"anna's answer", &parsed("b@x", &["srv@outlook"], 600, "Great")).unwrap();
    assert_eq!(joined.thread, f.thread);
}

#[test]
fn an_original_message_id_in_the_body_or_of_other_mail_adopts_nothing() {
    let f = fixture();
    let reply = f.queue(b"my reply", Some("a@x"), 500);
    let mine = parsed("r@me", &["a@x"], 500, "Yes, Friday works.");
    let filed = f.store.file_sent_locally(f.account, reply, b"my reply", &mine).unwrap().unwrap();

    let body = b"Message-ID: <o@x>\r\n\r\nX-Microsoft-Original-Message-ID: <r@me>\r\n";
    let other = Location { mailbox: f.inbox, uid: 2, flags: Flags::default(), modseq: None };
    let stored = f.store.ingest(&other, body, &parsed("o@x", &[], 600, "Other")).unwrap();
    assert!(stored.is_new && stored.doc_id != filed.doc_id);

    let unknown = b"Message-ID: <p@x>\r\nX-Microsoft-Original-Message-ID: <nobody@me>\r\n\r\nhello";
    let third = Location { mailbox: f.inbox, uid: 3, flags: Flags::default(), modseq: None };
    assert!(f.store.ingest(&third, unknown, &parsed("p@x", &[], 700, "Third")).unwrap().is_new);
}

#[test]
fn no_sent_mailbox_files_nothing() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let mine = parsed("r@me", &[], 500, "Hi");
    assert_eq!(store.file_sent_locally(account, OutboxId(1), b"x", &mine).unwrap(), None);
}

/// Old versions of a draft that another mail program left in Trash, and a
/// draft still in Drafts, are not part of the conversation: not in the
/// thread, not in its count. Opened from Trash or Drafts they are shown.
#[test]
fn discarded_copies_and_drafts_stay_out_of_the_conversation() {
    let f = fixture();
    let trash = f.store.upsert_mailbox(f.account, "Trash", Some(MailboxRole::Trash)).unwrap();
    let junk = f.store.upsert_mailbox(f.account, "Junk", Some(MailboxRole::Junk)).unwrap();
    let drafts = f.store.upsert_mailbox(f.account, "Drafts", Some(MailboxRole::Drafts)).unwrap();
    let all = f.store.upsert_mailbox(f.account, "All Mail", Some(MailboxRole::All)).unwrap();
    let put = |mailbox: MailboxId, uid: u32, id: &str, date: i64| {
        let location = Location { mailbox, uid, flags: Flags::SEEN, modseq: None };
        f.store
            .ingest(&location, id.as_bytes(), &parsed(id, &["a@x"], date, "Hi, apologies for the delay"))
            .unwrap()
            .doc_id
    };
    // Three discarded versions in Trash, one in Junk, the draft in Drafts (and, as on Gmail, in All Mail).
    let old: Vec<_> = (0..3u32).map(|i| put(trash, 10 + i, &format!("v{i}@me"), 200 + i64::from(i))).collect();
    let spam = put(junk, 1, "spam@x", 210);
    let draft = put(drafts, 1, "draft@me", 220);
    let location = Location { mailbox: all, uid: 5, flags: Flags::SEEN, modseq: None };
    f.store.ingest(&location, b"draft@me", &parsed("draft@me", &["a@x"], 220, "Hi, apologies for the delay")).unwrap();
    // On Gmail the received message is in All Mail too: sharing that mailbox must not show the draft.
    let location = Location { mailbox: all, uid: 4, flags: Flags::SEEN, modseq: None };
    f.store.ingest(&location, b"anna's mail", &parsed("a@x", &[], 100, "Shall we?")).unwrap();
    // A draft that was sent: its copy in Drafts is gone, the one in All Mail (flagged \Draft) is not yet.
    let location = Location { mailbox: all, uid: 6, flags: Flags::SEEN.with(Flags::DRAFT), modseq: None };
    f.store.ingest(&location, b"gone@me", &parsed("gone@me", &["a@x"], 225, "Hi, apologies for the delay")).unwrap();
    // The reply that was really sent.
    let sent = put(f.sent, 3, "sent@me", 230);

    let ids = |opened: Option<u64>| -> Vec<u64> {
        f.store.thread_messages(f.thread, opened, None).unwrap().into_iter().map(|m| m.doc_id).collect()
    };
    let first = ids(None)[0];
    assert_eq!(ids(None), vec![first, sent], "only what was received and what was sent");
    assert_eq!(ids(Some(first)), vec![first, sent]);
    let rows = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();
    assert_eq!(rows[0].count, 2);
    assert_eq!(rows[0].newest.date, Some(230), "the sent reply still leads the row");
    let in_all = f.store.list_conversations(Scope::Mailbox(all), 0, 10).unwrap();
    assert_eq!(in_all[0].count, 2, "drafts in All Mail are not counted");

    // From Trash: the discarded versions are shown, with the kept messages.
    assert_eq!(ids(Some(old[1])), vec![first, old[0], old[1], old[2], sent]);
    let in_trash = f.store.list_conversations(Scope::Mailbox(trash), 0, 10).unwrap();
    assert_eq!(in_trash[0].count, 5);
    // From Junk and from Drafts: that message and the kept ones.
    assert_eq!(ids(Some(spam)), vec![first, spam, sent]);
    assert_eq!(ids(Some(draft)), vec![first, draft, sent]);
    // All Mail lists a draft another program wrote: opened from there it is shown, and beside other mail it is not.
    let from_all = |opened: u64| -> Vec<u64> {
        let rows = f.store.thread_messages(f.thread, Some(opened), Some(all)).unwrap();
        rows.into_iter().map(|m| m.doc_id).collect()
    };
    assert_eq!(from_all(draft), vec![first, draft, sent]);
    assert_eq!(from_all(first), vec![first, sent]);

    // A draft written here whose server copy was just removed (it waits to be purged) stays out too.
    put(drafts, 2, "rimu-draft-0123@example.com", 226);
    f.store.remove_copy(drafts, 2).unwrap();
    assert_eq!(ids(Some(first)), vec![first, sent]);
}

/// A draft written here and then sent stays out of the conversation and out
/// of the lists while its copies go one mailbox at a time. On Gmail the
/// draft is in Drafts (flagged `\Draft`) and in All Mail (not flagged), and
/// Drafts is synced first: the copy left in All Mail alone is still a draft.
#[test]
fn a_sent_draft_left_in_all_mail_alone_stays_out_of_the_conversation() {
    let f = fixture();
    let drafts = f.store.upsert_mailbox(f.account, "[Gmail]/Drafts", Some(MailboxRole::Drafts)).unwrap();
    let all = f.store.upsert_mailbox(f.account, "[Gmail]/All Mail", Some(MailboxRole::All)).unwrap();
    let label = f.store.upsert_mailbox(f.account, "Work", None).unwrap();
    let put = |mailbox: MailboxId, uid: u32, flags: Flags, id: &str, date: i64| {
        let location = Location { mailbox, uid, flags, modseq: None };
        f.store.ingest(&location, id.as_bytes(), &parsed(id, &["a@x"], date, "Yes, Friday")).unwrap().doc_id
    };
    // Anna's mail is in All Mail too, as everything is on Gmail.
    let location = Location { mailbox: all, uid: 4, flags: Flags::SEEN, modseq: None };
    let first = f.store.ingest(&location, b"anna's mail", &parsed("a@x", &[], 100, "Shall we?")).unwrap().doc_id;
    let id = "rimu-draft-0123@example.com";
    let draft = put(drafts, 1, Flags::SEEN.with(Flags::DRAFT), id, 220);
    assert_eq!(put(all, 5, Flags::SEEN, id, 220), draft, "one message, two copies");
    let sent = put(f.sent, 3, Flags::SEEN, "sent@me", 230);
    let ids = |opened: u64| -> Vec<u64> {
        f.store.thread_messages(f.thread, Some(opened), None).unwrap().into_iter().map(|m| m.doc_id).collect()
    };
    assert_eq!(ids(first), vec![first, sent]);

    // The Drafts copy was removed on the server and here; All Mail is not synced yet.
    f.store.remove_copy(drafts, 1).unwrap();
    assert_eq!(ids(first), vec![first, sent], "the All Mail copy alone is still a draft");
    assert_eq!(ids(sent), vec![first, sent]);
    let in_all = f.store.list_conversations(Scope::Mailbox(all), 0, 10).unwrap();
    assert_eq!(in_all.len(), 1);
    assert_eq!(in_all[0].newest.doc_id, first, "the list does not show the draft either");
    assert_eq!(in_all[0].count, 2);

    // A copy anywhere else means it was really filed or sent under that id: shown.
    put(label, 9, Flags::SEEN, id, 220);
    assert_eq!(ids(first), vec![first, draft, sent]);
    f.store.remove_copy(label, 9).unwrap();
    f.store.remove_copy(all, 5).unwrap();
    f.store.remove_copy(f.sent, 3).unwrap();
    f.store.purge_orphans(f.account).unwrap();
    // Any other message with only an All Mail copy is shown as before.
    let archived = put(all, 6, Flags::SEEN, "archived@x", 240);
    let shown: Vec<u64> =
        f.store.thread_messages(f.thread, None, None).unwrap().into_iter().map(|m| m.doc_id).collect();
    assert_eq!(shown, vec![first, archived]);
}

/// The mailbox a conversation was opened from decides what it shows of
/// Trash and Junk, not the other copies of its messages. Anna's mail is in
/// the inbox and the archive, Ben's answer only in the inbox; their inbox
/// copies are thrown away, waiting for the server and confirmed by it.
#[test]
fn another_copy_in_trash_does_not_open_trash() {
    for role in [MailboxRole::Trash, MailboxRole::Junk] {
        for confirmed in [false, true] {
            let f = fixture();
            let archive = f.store.upsert_mailbox(f.account, "Archive", Some(MailboxRole::Archive)).unwrap();
            let thrown = f.store.upsert_mailbox(f.account, "Thrown away", Some(role)).unwrap();
            let put = |mailbox: MailboxId, uid: u32, id: &str, refs: &[&str], date: i64| {
                let location = Location { mailbox, uid, flags: Flags::SEEN, modseq: None };
                f.store.ingest(&location, id.as_bytes(), &parsed(id, refs, date, "Text")).unwrap().doc_id
            };
            let anna = f.store.thread_messages(f.thread, None, None).unwrap()[0].doc_id;
            let ben = put(f.inbox, 50, "ben@x", &["a@x"], 200);
            let copy = Location { mailbox: archive, uid: 9, flags: Flags::SEEN, modseq: None };
            f.store.ingest(&copy, b"anna's mail", &parsed("a@x", &[], 100, "Shall we?")).unwrap();
            let ids = |opened: u64, from: MailboxId| -> Vec<u64> {
                let rows = f.store.thread_messages(f.thread, Some(opened), Some(from)).unwrap();
                rows.into_iter().map(|m| m.doc_id).collect()
            };
            assert_eq!(ids(anna, archive), vec![anna, ben]);

            for doc in [anna, ben] {
                f.store.enqueue_move(f.inbox, doc, thrown, 1_000, 0).unwrap();
            }
            if confirmed {
                put(thrown, 1, "ben@x", &["a@x"], 200);
                let copy = Location { mailbox: thrown, uid: 2, flags: Flags::SEEN, modseq: None };
                f.store.ingest(&copy, b"anna's mail", &parsed("a@x", &[], 100, "Shall we?")).unwrap();
            }
            let name = format!("{role:?}, confirmed: {confirmed}");
            assert_eq!(ids(anna, archive), vec![anna], "{name}");
            assert_eq!(ids(ben, f.inbox), vec![anna], "{name}");
            assert_eq!(ids(anna, thrown), vec![anna, ben], "{name}");
            assert_eq!(ids(ben, thrown), vec![anna, ben], "{name}");
        }
    }
}

/// Before the first sync there is no Sent mailbox to file a message in: who
/// got a blind copy is known only here, and counted with the server's copy.
#[test]
fn a_blind_copy_is_counted_when_there_was_no_sent_mailbox_yet() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let rcpt = ["anna@example.com".to_string(), "olga@example.com".to_string()];
    let outgoing = NewOutgoing {
        account,
        raw: b"mine",
        mail_from: "me@example.com",
        rcpt_to: &rcpt,
        subject: "Plans",
        thread_anchor: None,
        preview: "",
        encrypt: None,
        sign: None,
        footer: None,
        marks: None,
        files: &[],
    };
    let to = |email: &str| vec![Address { name: None, email: Some(email.into()) }];
    let mine =
        |id: &str| ParsedMessage { from: to("me@example.com"), to: to("anna@example.com"), ..parsed(id, &[], 5, "") };
    let sent = |email: &str| store.contact(email).unwrap().map(|who| who.sent);
    let send = |id: &str| {
        let entry = store.enqueue_outgoing(&outgoing, 0, 0).unwrap();
        assert!(store.claim_outgoing(entry).unwrap());
        assert_eq!(store.file_sent_locally(account, entry, b"mine", &mine(id)).unwrap(), None);
        assert!(store.mark_outgoing_sent(entry, false).unwrap());
    };
    // A copy among the drafts is not the message sent.
    let drafts = store.upsert_mailbox(account, "Drafts", Some(MailboxRole::Drafts)).unwrap();
    let copy = |mailbox: MailboxId, uid: u32| Location { mailbox, uid, flags: Flags::SEEN, modseq: None };
    store.ingest(&copy(drafts, 1), b"mine 1", &mine("1@me")).unwrap();
    send("1@me");
    assert_eq!((sent("anna@example.com"), sent("olga@example.com")), (None, None));

    let folder = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    for _ in 0..2 {
        store.ingest(&copy(folder, 1), b"mine 1", &mine("1@me")).unwrap();
        assert_eq!((sent("anna@example.com"), sent("olga@example.com")), (Some(1), Some(1)));
    }
}

/// Who a message went to is still known when the server gave its copy another
/// Message-ID, and when the user stopped using the address it was sent from.
/// Somebody else's message with that Message-ID gets nobody counted.
#[test]
fn a_blind_copy_is_counted_with_the_servers_copy_whatever_changed_since() {
    for (renamed, removed, by_other) in
        [(true, false, false), (false, true, false), (true, true, false), (false, false, true), (true, false, true)]
    {
        let name = format!("renamed {renamed}, address removed {removed}, by another {by_other}");
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        store.add_sender_address(account, "sales@example.com", "Sales").unwrap();
        let rcpt = ["anna@example.com".to_string(), "olga@example.com".to_string()];
        let outgoing = NewOutgoing {
            account,
            raw: b"mine",
            mail_from: "sales@example.com",
            rcpt_to: &rcpt,
            subject: "Plans",
            thread_anchor: None,
            preview: "",
            encrypt: None,
            sign: None,
            footer: None,
            marks: None,
            files: &[],
        };
        let to = |email: &str| vec![Address { name: None, email: Some(email.into()) }];
        let from = |email: &str, id: &str| ParsedMessage {
            from: to(email),
            to: to("anna@example.com"),
            ..parsed(id, &[], 5, "")
        };
        let entry = store.enqueue_outgoing(&outgoing, 0, 0).unwrap();
        assert!(store.claim_outgoing(entry).unwrap());
        store.file_sent_locally(account, entry, b"mine", &from("sales@example.com", "1@me")).unwrap();
        assert!(store.mark_outgoing_sent(entry, false).unwrap());
        if removed {
            store.remove_sender_address(account, "sales@example.com").unwrap();
        }

        let folder = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
        let location = Location { mailbox: folder, uid: 1, flags: Flags::SEEN, modseq: None };
        let author = if by_other { "eve@example.net" } else { "sales@example.com" };
        let (raw, id): (&[u8], &str) = if renamed {
            (b"X-Microsoft-Original-Message-ID: <1@me>\r\n\r\nmine", "server@outlook")
        } else {
            (b"mine 1", "1@me")
        };
        store.ingest(&location, raw, &from(author, id)).unwrap();
        let sent = |email: &str| store.contact(email).unwrap().map_or(0, |who| who.sent);
        let counted = u32::from(!by_other);
        assert_eq!((sent("anna@example.com"), sent("olga@example.com")), (counted, counted), "{name}");
        let received = store.contact("sales@example.com").unwrap().map_or(0, |who| who.received);
        assert_eq!(received, 0, "{name}");
    }
}

/// The server's copy, under a Message-ID of its own, may be stored before the
/// message is filed here; so may somebody else's message with the first one.
#[test]
fn a_blind_copy_is_counted_when_the_servers_copy_was_first() {
    for (by_other, sent_known) in [(false, false), (true, false), (false, true), (true, true)] {
        let name = format!("by another: {by_other}, Sent known: {sent_known}");
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let rcpt = ["anna@example.com".to_string(), "olga@example.com".to_string()];
        let outgoing = NewOutgoing {
            account,
            raw: b"mine",
            mail_from: "me@example.com",
            rcpt_to: &rcpt,
            subject: "Plans",
            thread_anchor: None,
            preview: "",
            encrypt: None,
            sign: None,
            footer: None,
            marks: None,
            files: &[],
        };
        let to = |email: &str| vec![Address { name: None, email: Some(email.into()) }];
        let from = |email: &str, id: &str| ParsedMessage {
            from: to(email),
            to: to("anna@example.com"),
            ..parsed(id, &[], 5, "")
        };
        let entry = store.enqueue_outgoing(&outgoing, 0, 0).unwrap();
        assert!(store.claim_outgoing(entry).unwrap());
        let sent_folder = || store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
        if sent_known {
            sent_folder();
        }
        let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
        let copy = |mailbox: MailboxId| Location { mailbox, uid: 1, flags: Flags::SEEN, modseq: None };
        let renamed = b"X-Microsoft-Original-Message-ID: <1@me>\r\n\r\nmine";
        if by_other {
            store.ingest(&copy(archive), b"theirs", &from("eve@example.net", "1@me")).unwrap();
        } else {
            store.ingest(&copy(archive), renamed, &from("me@example.com", "server@outlook")).unwrap();
        }
        store.file_sent_locally(account, entry, b"mine", &from("me@example.com", "1@me")).unwrap();
        assert!(store.mark_outgoing_sent(entry, false).unwrap());
        let folder = sent_folder();
        store.ingest(&copy(folder), renamed, &from("me@example.com", "server@outlook")).unwrap();
        let sent = |email: &str| store.contact(email).unwrap().map_or(0, |who| who.sent);
        assert_eq!((sent("anna@example.com"), sent("olga@example.com")), (1, 1), "{name}");
        assert_eq!(store.list_mailbox(folder, 0, 10).unwrap().len(), 1, "{name}");
    }
}

/// Where the server's copies of a sent message are before it is filed here.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum First {
    /// In Sent already.
    Sent,
    /// In Archive, with the bytes the one in Sent has.
    Archive,
    /// In Archive, with other headers and another Message-ID than in Sent.
    OtherArchive,
}

/// The server's copy may be stored before the message is filed here. It is
/// in Sent once then, counts once, and leaves when the server deletes it.
#[test]
fn a_sent_message_is_in_sent_once_when_the_servers_copy_was_first() {
    let copies = [
        (First::Sent, true),
        (First::Sent, false),
        (First::Archive, true),
        (First::Archive, false),
        (First::OtherArchive, true),
        (First::OtherArchive, false),
    ];
    for (first, renamed) in copies {
        let name = format!("{first:?}, renamed: {renamed}");
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let sent = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
        let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
        let rcpt = ["anna@example.com".to_string(), "olga@example.com".to_string()];
        let outgoing = NewOutgoing {
            account,
            raw: b"mine",
            mail_from: "me@example.com",
            rcpt_to: &rcpt,
            subject: "Plans",
            thread_anchor: None,
            preview: "",
            encrypt: None,
            sign: None,
            footer: None,
            marks: None,
            files: &[],
        };
        let to = |email: &str| vec![Address { name: None, email: Some(email.into()) }];
        let mine = |id: &str| ParsedMessage {
            from: to("me@example.com"),
            to: to("anna@example.com"),
            ..parsed(id, &[], 5, "")
        };
        let on_server = |mailbox: MailboxId, version: &str| {
            let location = Location { mailbox, uid: 2, flags: Flags::SEEN, modseq: None };
            let (header, id) = if renamed {
                ("X-Microsoft-Original-Message-ID: <1@me>", format!("{version}@outlook"))
            } else {
                ("X-Kept: yes", "1@me".to_string())
            };
            let raw = format!("{header}\r\nX-Version: {version}\r\n\r\nmine");
            store.ingest(&location, raw.as_bytes(), &mine(&id)).unwrap();
        };
        let entry = store.enqueue_outgoing(&outgoing, 0, 0).unwrap();
        assert!(store.claim_outgoing(entry).unwrap());
        match first {
            First::Sent => on_server(sent, "a"),
            First::Archive => on_server(archive, "a"),
            First::OtherArchive => on_server(archive, "b"),
        }
        store.file_sent_locally(account, entry, b"mine", &mine("1@me")).unwrap().unwrap();
        assert!(store.mark_outgoing_sent(entry, false).unwrap());
        assert_eq!(store.list_mailbox(sent, 0, 10).unwrap().len(), 1, "{name}: filed");
        on_server(sent, "a");
        assert_eq!(store.list_mailbox(sent, 0, 10).unwrap().len(), 1, "{name}: synced");
        let counted = |email: &str| store.contact(email).unwrap().map_or(0, |who| who.sent);
        assert_eq!((counted("anna@example.com"), counted("olga@example.com")), (1, 1), "{name}");

        store.remove_copy(sent, 2).unwrap();
        store.purge_orphans(account).unwrap();
        assert!(store.list_mailbox(sent, 0, 10).unwrap().is_empty(), "{name}: deleted");
        let kept = usize::from(first != First::Sent);
        assert_eq!(store.list_mailbox(archive, 0, 10).unwrap().len(), kept, "{name}: elsewhere");
    }
}

/// The server's copy may name the blind copy, or leave recipients out. Each
/// person counts once, and the sender's address is no contact, also when it
/// is not the user's any more as the next copy comes.
#[test]
fn everybody_counts_once_whatever_the_servers_copy_names() {
    let to = |emails: &[&str]| -> Vec<Address> {
        emails.iter().map(|email| Address { name: None, email: Some((*email).into()) }).collect()
    };
    let anna: &[&str] = &["anna@example.com"];
    let olga: &[&str] = &["olga@example.com"];
    let myself: &[&str] = &["me@example.com"];
    for (named, blind) in [(anna, olga), (anna, &[][..]), (&[], &[]), (&[], olga), (myself, &[])] {
        for alias_removed in [false, true] {
            let name = format!("To {named:?}, Bcc {blind:?}, alias removed: {alias_removed}");
            let dir = tempfile::tempdir().unwrap();
            let store = Store::open(dir.path()).unwrap();
            let account = store.add_account("me@example.com", "Me").unwrap();
            store.add_sender_address(account, "sales@example.com", "Sales").unwrap();
            let sent = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
            let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
            let to_myself = named == myself;
            let written_to = if to_myself { myself } else { anna };
            let rcpt = if to_myself { &[myself[0]][..] } else { &[anna[0], olga[0]] };
            let rcpt: Vec<String> = rcpt.iter().map(|email| email.to_string()).collect();
            let outgoing = NewOutgoing {
                account,
                raw: b"mine",
                mail_from: "sales@example.com",
                rcpt_to: &rcpt,
                subject: "Plans",
                thread_anchor: None,
                preview: "",
                encrypt: None,
                sign: None,
                footer: None,
                marks: None,
                files: &[],
            };
            let mine = |to_list: &[&str], bcc: &[&str]| ParsedMessage {
                from: to(&["sales@example.com"]),
                to: to(to_list),
                bcc: to(bcc),
                ..parsed("1@me", &[], 5, "")
            };
            let copy = |mailbox: MailboxId| Location { mailbox, uid: 1, flags: Flags::SEEN, modseq: None };
            let entry = store.enqueue_outgoing(&outgoing, 0, 0).unwrap();
            assert!(store.claim_outgoing(entry).unwrap());
            store.ingest(&copy(archive), b"X-Kept: yes\r\n\r\nmine", &mine(named, blind)).unwrap();
            store.file_sent_locally(account, entry, b"mine", &mine(written_to, &[])).unwrap();
            assert!(store.mark_outgoing_sent(entry, false).unwrap());
            if alias_removed {
                store.remove_sender_address(account, "sales@example.com").unwrap();
            }
            store.ingest(&copy(sent), b"mine", &mine(written_to, &[])).unwrap();
            let counted = |email: &str| store.contact(email).unwrap().map_or(0, |who| who.sent);
            let each = u32::from(!to_myself);
            assert_eq!((counted("anna@example.com"), counted("olga@example.com")), (each, each), "{name}");
            assert_eq!(store.contact("sales@example.com").unwrap(), None, "{name}");
        }
    }
}

/// Gmail shows the same message in All Mail and Sent, and sync links the
/// second copy without its bytes.
#[test]
fn a_linked_copy_takes_the_place_of_the_one_filed_here() {
    for all_mail_first in [false, true] {
        let name = format!("All Mail first: {all_mail_first}");
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let sent = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
        let all = store.upsert_mailbox(account, "All Mail", Some(MailboxRole::All)).unwrap();
        let rcpt = ["anna@example.com".to_string()];
        let outgoing = NewOutgoing {
            account,
            raw: b"mine",
            mail_from: "me@example.com",
            rcpt_to: &rcpt,
            subject: "Plans",
            thread_anchor: None,
            preview: "",
            encrypt: None,
            sign: None,
            footer: None,
            marks: None,
            files: &[],
        };
        let person = |email: &str| vec![Address { name: None, email: Some(email.into()) }];
        let mine = ParsedMessage {
            from: person("me@example.com"),
            to: person("anna@example.com"),
            ..parsed("1@me", &[], 5, "")
        };
        let copy = |mailbox: MailboxId| Location { mailbox, uid: 9, flags: Flags::SEEN, modseq: None };
        let entry = store.enqueue_outgoing(&outgoing, 0, 0).unwrap();
        assert!(store.claim_outgoing(entry).unwrap());
        let file = || store.file_sent_locally(account, entry, b"mine", &mine).unwrap();
        let (first, second) = if all_mail_first { (all, sent) } else { (sent, all) };
        if !all_mail_first {
            file();
        }
        let stored = store.ingest(&copy(first), b"X-Kept: yes\r\n\r\nmine", &mine).unwrap().doc_id;
        if all_mail_first {
            file();
        }
        assert!(store.mark_outgoing_sent(entry, false).unwrap());
        store.link_copy(&copy(second), stored).unwrap();
        for mailbox in [sent, all] {
            assert_eq!(store.list_mailbox(mailbox, 0, 10).unwrap().len(), 1, "{name}: in {mailbox:?}");
        }
        store.remove_copy(sent, 9).unwrap();
        store.purge_orphans(account).unwrap();
        assert!(store.list_mailbox(sent, 0, 10).unwrap().is_empty(), "{name}: deleted");
        assert_eq!(store.list_mailbox(all, 0, 10).unwrap().len(), 1, "{name}: kept");
    }
}
