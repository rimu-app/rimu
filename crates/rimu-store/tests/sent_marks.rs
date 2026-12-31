//! Answered and forwarded marks: which messages a sent reply or forward
//! marks, what is queued for the server, and what the lists show.

use rimu_model::{Address, DocId, ParsedMessage};
use rimu_store::{
    AccountId, ActionKind, Flags, Location, MailboxId, MailboxRole, NewOutgoing, OriginalMark, OutboxItem, Scope,
    SentMark, Store,
};

/// A store with one account and its Inbox, Archive and Sent mailboxes.
struct Fixture {
    _dir: tempfile::TempDir,
    store: Store,
    account: AccountId,
    inbox: MailboxId,
    archive: MailboxId,
    sent: MailboxId,
}

/// Open the fixture.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    let sent = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    Fixture { _dir: dir, store, account, inbox, archive, sent }
}

/// A copy at a place on the server, unread.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::default(), modseq: None }
}

impl Fixture {
    /// Store a message.
    ///
    /// Inputs: where its copy is, its Message-ID, the ids it refers to and
    /// its date. Returns the message id.
    fn put(&self, location: Location, message_id: &str, references: &[&str], date: i64) -> DocId {
        self.put_bytes(location, &format!("{message_id} at {date}"), message_id, references, date)
    }

    /// As [`Fixture::put`], with the raw bytes given.
    fn put_bytes(&self, location: Location, raw: &str, message_id: &str, references: &[&str], date: i64) -> DocId {
        let parsed = ParsedMessage {
            message_id: message_id.into(),
            references: references.iter().map(|r| r.to_string()).collect(),
            date: Some(date),
            subject: "Plans".into(),
            from: vec![Address { name: None, email: Some("anna@example.com".into()) }],
            ..Default::default()
        };
        self.store.ingest(&location, raw.as_bytes(), &parsed).unwrap().doc_id
    }

    /// An outgoing message as it is read from the outbox for sending.
    ///
    /// Inputs: the Message-ID it is anchored to and the mark it sets.
    fn outgoing(&self, anchor: Option<&str>, marks: Option<OriginalMark>) -> OutboxItem {
        let to = vec!["anna@example.com".to_string()];
        let message = NewOutgoing {
            account: self.account,
            raw: b"my mail",
            mail_from: "me@example.com",
            rcpt_to: &to,
            subject: "Re: Plans",
            thread_anchor: anchor,
            preview: "",
            encrypt: None,
            sign: None,
            footer: None,
            marks,
            files: &[],
        };
        let id = self.store.enqueue_outgoing(&message, 0, 0).unwrap();
        self.store.outgoing(id).unwrap().unwrap()
    }

    /// Mark a message as a sent reply or forward does. Returns how many messages were marked.
    fn mark(&self, original: DocId, mark: SentMark) -> usize {
        let item = self.outgoing(None, Some(OriginalMark { original: Some(original), mark }));
        self.store.mark_original(&item, 0).unwrap()
    }

    /// The queued flag changes as (mailbox, UID, flags added).
    fn queued(&self) -> Vec<(MailboxId, u32, Flags)> {
        let actions = self.store.due_actions(self.account, i64::MAX).unwrap();
        actions
            .into_iter()
            .filter_map(|action| match action.kind {
                ActionKind::SetFlags { add, .. } => Some((action.mailbox, action.uid, add)),
                ActionKind::Move { .. }
                | ActionKind::AddLabel { .. }
                | ActionKind::RemoveLabel
                | ActionKind::Delete => None,
            })
            .collect()
    }

    /// The marks a message shows, by its summary.
    fn marks(&self, doc: DocId) -> (bool, bool) {
        shown(self.store.summaries(&[doc]).unwrap()[0].flags)
    }

    /// The marks of the first conversation of a scope.
    fn row(&self, scope: Scope<'_>) -> (bool, bool) {
        shown(self.store.list_conversations(scope, 0, 10).unwrap()[0].newest.flags)
    }
}

/// Flags as (answered, forwarded).
fn shown(flags: Flags) -> (bool, bool) {
    (flags.contains(Flags::ANSWERED), flags.contains(Flags::FORWARDED))
}

/// Every mark has a name that is read back.
#[test]
fn every_mark_is_stored_under_its_name() {
    for mark in SentMark::ALL {
        assert_eq!(SentMark::parse(mark.as_str()).unwrap(), mark);
    }
    assert!(SentMark::parse("read").is_err());
}

/// The mark is on every copy and queued for each, and other flags stay.
#[test]
fn a_mark_is_on_every_copy_and_queued_for_the_server() {
    let f = fixture();
    let doc = f.put(Location { flags: Flags::SEEN, ..at(f.inbox, 1) }, "a@x", &[], 100);
    assert_eq!(f.put(at(f.archive, 7), "a@x", &[], 100), doc, "the same message in another folder");

    assert_eq!(f.mark(doc, SentMark::Answered), 1);
    assert_eq!(f.queued(), [(f.inbox, 1, Flags::ANSWERED), (f.archive, 7, Flags::ANSWERED)]);
    assert_eq!(f.store.mailbox_copies(f.inbox).unwrap(), [(1, Flags::SEEN.with(Flags::ANSWERED))]);
    assert_eq!(f.marks(doc), (true, false));

    // A second reply has nothing left to tell the server; a forward adds its own.
    f.mark(doc, SentMark::Answered);
    assert_eq!(f.queued().len(), 2);
    f.mark(doc, SentMark::Forwarded);
    assert_eq!(f.marks(doc), (true, true));
    assert_eq!(f.queued().len(), 4);
}

/// On Gmail one change stands for all labels.
#[test]
fn a_gmail_message_is_marked_with_one_change() {
    let f = fixture();
    let doc = f.put(at(f.inbox, 1), "a@x", &[], 100);
    f.store.set_gmail_id(doc, 99).unwrap();
    f.store.link_copy(&at(f.archive, 7), doc).unwrap();
    f.mark(doc, SentMark::Forwarded);
    assert_eq!(f.queued(), [(f.inbox, 1, Flags::FORWARDED)]);
    assert_eq!(f.store.mailbox_copies(f.archive).unwrap(), [(7, Flags::FORWARDED)]);
}

/// Two messages with one Message-ID (one's own copy and the list's) agree.
#[test]
fn every_message_with_the_originals_id_is_marked() {
    let f = fixture();
    let own = f.put_bytes(at(f.inbox, 1), "own", "a@x", &[], 100);
    let from_list = f.put_bytes(at(f.archive, 1), "via the list", "a@x", &[], 100);
    let other = f.put(at(f.inbox, 2), "b@x", &[], 100);
    assert_ne!(own, from_list);
    assert_eq!(f.mark(own, SentMark::Answered), 2);
    assert_eq!((f.marks(from_list), f.marks(other)), ((true, false), (false, false)));
}

/// The original may be in another account, or deleted and downloaded again
/// since the reply was queued.
#[test]
fn the_original_is_found_in_its_account_and_by_its_message_id() {
    let f = fixture();
    let work = f.store.add_account("me@work.example", "Me").unwrap();
    let work_inbox = f.store.upsert_mailbox(work, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let there = f.put(at(work_inbox, 1), "w@x", &[], 100);
    f.mark(there, SentMark::Answered);
    assert_eq!(f.marks(there), (true, false));
    assert_eq!(f.store.due_actions(work, i64::MAX).unwrap().len(), 1, "queued for the original's account");

    let gone = f.put(at(f.inbox, 1), "a@x", &[], 100);
    let marks = Some(OriginalMark { original: Some(gone), mark: SentMark::Answered });
    let reply = f.outgoing(Some("a@x"), marks);
    f.store.remove_copy(f.inbox, 1).unwrap();
    assert_eq!(f.store.purge_orphans(f.account).unwrap(), [gone]);
    let reply = f.store.outgoing(reply.id).unwrap().unwrap();
    assert_eq!(reply.marks, Some(OriginalMark { original: None, mark: SentMark::Answered }));
    assert_eq!(f.store.mark_original(&reply, 0).unwrap(), 0, "nothing is stored to mark");
    let again = f.put(at(f.inbox, 2), "a@x", &[], 100);
    assert_eq!(f.store.mark_original(&reply, 0).unwrap(), 1);
    assert_eq!(f.marks(again), (true, false));

    // Mail that answers nothing marks nothing, also in a conversation.
    assert_eq!(f.store.mark_original(&f.outgoing(Some("a@x"), None), 0).unwrap(), 0);
}

/// Neither a refusal, a sync that reports no such flag, nor a renumbered
/// mailbox takes a mark away.
#[test]
fn a_mark_stays_whatever_the_server_says() {
    let f = fixture();
    let doc = f.put(at(f.inbox, 1), "a@x", &[], 100);
    f.mark(doc, SentMark::Forwarded);
    let action = f.store.due_actions(f.account, i64::MAX).unwrap()[0].id;
    f.store.reject_action(action).unwrap();
    assert_eq!(f.store.mailbox_copies(f.inbox).unwrap(), [(1, Flags::default())], "the copy is as the server has it");
    f.store.set_flags(f.inbox, 1, Flags::SEEN, None).unwrap();
    f.store.remove_copy(f.inbox, 1).unwrap();
    assert_eq!(f.put(at(f.inbox, 30), "a@x", &[], 100), doc);

    assert_eq!(f.marks(doc), (false, true));
    assert_eq!(f.row(Scope::Mailbox(f.inbox)), (false, true));
    assert_eq!(shown(f.store.list_mailbox(f.inbox, 0, 10).unwrap()[0].flags), (false, true));
    let thread = f.store.summaries(&[doc]).unwrap()[0].thread;
    assert_eq!(shown(f.store.thread_messages(thread, None, None).unwrap()[0].flags), (false, true));
    assert_eq!(f.store.queue_waiting_marks(f.account, 0).unwrap(), 0, "a refused mark is not sent over and over");
}

/// A message archived while the reply was still in the outbox is told to
/// the server once its copy is known there.
#[test]
fn a_mark_waits_for_a_message_that_is_being_moved() {
    let f = fixture();
    let doc = f.put(at(f.inbox, 1), "a@x", &[], 100);
    let moved = f.store.enqueue_move(f.inbox, doc, f.archive, 0, 0).unwrap();
    f.mark(doc, SentMark::Answered);
    assert_eq!(f.marks(doc), (true, false), "shown at once");
    assert!(f.queued().is_empty());
    assert_eq!(f.store.queue_waiting_marks(f.account, 0).unwrap(), 1, "it still waits");
    assert!(f.queued().is_empty());

    f.store.complete_action(moved, Some(12)).unwrap();
    assert_eq!(f.store.queue_waiting_marks(f.account, 0).unwrap(), 1);
    assert_eq!(f.queued(), [(f.archive, 12, Flags::ANSWERED)]);
    assert_eq!(f.store.queue_waiting_marks(f.account, 0).unwrap(), 0, "queued once");
}

/// A mark another mail program set is shown for every copy, and goes when
/// it is taken back there.
#[test]
fn the_servers_marks_are_shown_and_taken_back() {
    let f = fixture();
    let doc = f.put(at(f.inbox, 1), "a@x", &[], 100);
    f.put(Location { flags: Flags::ANSWERED.with(Flags::FORWARDED), ..at(f.archive, 7) }, "a@x", &[], 100);
    assert_eq!(f.marks(doc), (true, true));
    assert_eq!(f.row(Scope::Mailbox(f.inbox)), (true, true), "the copies agree");
    f.store.set_flags(f.archive, 7, Flags::default(), None).unwrap();
    assert_eq!(f.marks(doc), (false, false));
}

/// A conversation shows the marks of the newest message received in the
/// list, not of the user's own reply, and a new message starts unmarked.
#[test]
fn a_conversation_shows_the_marks_of_its_newest_received_message() {
    let f = fixture();
    let all = f.store.upsert_mailbox(f.account, "All", Some(MailboxRole::All)).unwrap();
    let first = f.put(at(f.inbox, 1), "a@x", &[], 100);
    f.put(at(all, 1), "a@x", &[], 100);
    f.mark(first, SentMark::Answered);
    let reply = f.put(at(f.sent, 1), "r@x", &["a@x"], 200);
    f.put(at(all, 2), "r@x", &["a@x"], 200);
    assert_eq!(f.row(Scope::Mailbox(f.inbox)), (true, false));
    assert_eq!(f.row(Scope::Mailbox(all)), (true, false), "one's own reply is passed over");
    assert_eq!(f.row(Scope::Mailbox(f.sent)), (false, false), "Sent shows the marks of what was sent");
    f.mark(reply, SentMark::Forwarded);
    assert_eq!(f.row(Scope::Mailbox(f.sent)), (false, true));

    f.put(at(f.inbox, 2), "c@x", &["a@x", "r@x"], 300);
    assert_eq!(f.row(Scope::Mailbox(f.inbox)), (false, false), "nobody answered the new message");
}

/// The sets behind `is:answered`, `is:forwarded` and `is:snoozed` hold what
/// the lists show.
#[test]
fn the_search_sets_agree_with_the_lists() {
    let f = fixture();
    let here = f.put(at(f.inbox, 1), "a@x", &[], 10);
    let elsewhere = f.put(Location { flags: Flags::ANSWERED, ..at(f.archive, 1) }, "b@x", &[], 20);
    let both = f.put(at(f.inbox, 2), "c@x", &[], 30);
    f.mark(here, SentMark::Answered);
    f.mark(both, SentMark::Answered);
    f.mark(both, SentMark::Forwarded);
    // The server knows nothing of it.
    f.store.set_flags(f.inbox, 1, Flags::default(), None).unwrap();
    let docs = |mark: SentMark| f.store.marked_docs(mark).unwrap().iter().collect::<Vec<_>>();
    assert_eq!(docs(SentMark::Answered), [here, elsewhere, both]);
    assert_eq!(docs(SentMark::Forwarded), [both]);

    assert!(f.store.snoozed_docs().unwrap().is_empty());
    let thread = f.store.summaries(&[here]).unwrap()[0].thread;
    assert!(f.store.snooze_thread(thread, 1_000).unwrap());
    assert_eq!(f.store.snoozed_docs().unwrap().iter().collect::<Vec<_>>(), [here]);
}
