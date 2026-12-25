//! Actions on many messages at once: queued, sent and undone as one.

use rimu_model::{DocId, ParsedMessage};
use rimu_store::{
    AccountId, Action, ActionId, ActionKind, BatchKind, BatchStatus, BatchUndo, Flags, Location, MailboxId,
    MailboxRole, Scope, Store, ThreadId,
};

/// A store with one account.
struct Fixture {
    /// Keeps the store's directory alive.
    _dir: tempfile::TempDir,
    /// The store.
    store: Store,
    /// The account.
    account: AccountId,
    /// Its inbox.
    inbox: MailboxId,
    /// Its All Mail.
    all: MailboxId,
    /// Its Trash.
    trash: MailboxId,
}

/// Open a store with one account, an inbox, All Mail and Trash, each with a
/// known UIDVALIDITY of 1.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let all = store.upsert_mailbox(account, "All", Some(MailboxRole::All)).unwrap();
    let trash = store.upsert_mailbox(account, "Trash", Some(MailboxRole::Trash)).unwrap();
    for mailbox in [inbox, all, trash] {
        assert!(store.begin_mailbox_generation(mailbox, 1, false).unwrap());
    }
    Fixture { _dir: dir, store, account, inbox, all, trash }
}

impl Fixture {
    /// Store a message with one copy. Inputs: the mailbox, the UID, the
    /// flags and the Message-ID. Returns the message.
    fn add(&self, mailbox: MailboxId, uid: u32, flags: Flags, id: &str) -> DocId {
        let parsed = ParsedMessage { message_id: id.into(), date: Some(i64::from(uid)), ..Default::default() };
        let at = Location { mailbox, uid, flags, modseq: None };
        self.store.ingest(&at, format!("raw {id}").as_bytes(), &parsed).unwrap().doc_id
    }

    /// Record another copy of a stored message.
    fn link(&self, mailbox: MailboxId, uid: u32, flags: Flags, doc: DocId) {
        self.store.link_copy(&Location { mailbox, uid, flags, modseq: None }, doc).unwrap();
    }

    /// The UIDs in a mailbox that are unread.
    fn unread(&self, mailbox: MailboxId) -> Vec<u32> {
        let copies = self.store.mailbox_copies(mailbox).unwrap();
        copies.into_iter().filter(|(_, flags)| !flags.contains(Flags::SEEN)).map(|(uid, _)| uid).collect()
    }

    /// The due actions of the account, long after any undo window.
    fn due(&self) -> Vec<Action> {
        self.store.due_actions(self.account, i64::MAX / 2).unwrap()
    }

    /// Assert that the sidebar's counters are what a full count gives.
    fn assert_counted(&self) {
        assert_eq!(self.store.recount_counts().unwrap(), 0, "counters drifted");
    }
}

/// Unread.
const UNREAD: Flags = Flags(0);

/// The ids of actions.
fn ids(actions: &[Action]) -> Vec<ActionId> {
    actions.iter().map(|action| action.id).collect()
}

#[test]
fn every_unread_message_of_a_mailbox_is_marked_read_at_once_and_mail_that_comes_later_is_not() {
    let f = fixture();
    f.add(f.inbox, 1, UNREAD, "1@x");
    f.add(f.inbox, 2, Flags::FLAGGED, "2@x");
    f.add(f.inbox, 3, Flags::SEEN, "3@x");
    f.add(f.all, 9, UNREAD, "9@x");
    let queued = f.store.enqueue_mark_all_read(Scope::Mailbox(f.inbox), 1_000, 5).unwrap();
    let batch = queued.batch.unwrap();
    assert_eq!((queued.messages, queued.skipped), (2, 0));
    assert!(f.unread(f.inbox).is_empty());
    assert_eq!(f.store.mailbox_copies(f.inbox).unwrap()[1].1, Flags::FLAGGED.with(Flags::SEEN), "the star stays");
    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (3, 0));
    assert_eq!(f.unread(f.all), vec![9], "another mailbox is left alone");
    f.assert_counted();

    // New mail after the user asked is not covered, nor sent.
    f.add(f.inbox, 4, UNREAD, "4@x");
    assert!(f.store.due_actions(f.account, 1_004).unwrap().is_empty(), "inside the undo window");
    let due = f.due();
    assert_eq!(due.iter().map(|a| (a.uid, a.batch)).collect::<Vec<_>>(), vec![(1, Some(batch)), (2, Some(batch))]);
    assert!(due.iter().all(|a| a.kind == ActionKind::SetFlags { add: Flags::SEEN, remove: Flags::default() }));
    let status =
        BatchStatus { kind: BatchKind::MarkRead, total: 2, waiting: 2, unsent: 2, refused: 0, last_error: None };
    assert_eq!(f.store.batch_status(batch).unwrap(), Some(status));

    let undone = f.store.undo_batch(batch, 1_001).unwrap();
    assert_eq!(undone, BatchUndo { undone: 2, too_late: 0 });
    assert_eq!(f.unread(f.inbox), vec![1, 2, 4]);
    assert_eq!(f.store.mailbox_copies(f.inbox).unwrap()[1].1, Flags::FLAGGED);
    assert!(f.due().is_empty());
    f.assert_counted();
    assert_eq!(f.store.undo_batch(batch, 1_001).unwrap(), BatchUndo::default(), "only once");
}

#[test]
fn with_nothing_unread_there_is_no_batch() {
    let f = fixture();
    f.add(f.inbox, 1, Flags::SEEN, "1@x");
    assert_eq!(f.store.enqueue_mark_all_read(Scope::Mailbox(f.inbox), 0, 0).unwrap(), Default::default());
    assert_eq!(f.store.enqueue_mark_all_read(Scope::Mailboxes(&[]), 0, 0).unwrap(), Default::default());
}

/// A Gmail message is sent once and changes under every label; elsewhere
/// each copy in the list is a message of its own on the server.
#[test]
fn copies_in_several_mailboxes_stay_consistent() {
    for gmail in [true, false] {
        let f = fixture();
        let doc = f.add(f.inbox, 1, UNREAD, "1@x");
        f.link(f.all, 7, UNREAD, doc);
        f.link(f.trash, 8, UNREAD, doc);
        if gmail {
            f.store.set_gmail_id(doc, 77).unwrap();
        }
        let queued = f.store.enqueue_mark_all_read(Scope::Mailboxes(&[f.inbox, f.all]), 0, 0).unwrap();
        assert_eq!(queued.messages, 1);
        assert_eq!(f.due().len(), if gmail { 1 } else { 2 });
        assert!(f.unread(f.inbox).is_empty() && f.unread(f.all).is_empty());
        assert_eq!(f.unread(f.trash), if gmail { vec![] } else { vec![8] });
        assert_eq!(f.store.pending_uids(f.trash).unwrap().contains(&8), gmail, "sync leaves it alone meanwhile");
        f.assert_counted();
        f.store.undo_batch(queued.batch.unwrap(), 0).unwrap();
        assert_eq!((f.unread(f.inbox), f.unread(f.all), f.unread(f.trash)), (vec![1], vec![7], vec![8]));
        f.assert_counted();
    }
}

/// A role covers every account; Inbox lists leave snoozed conversations
/// alone, as they do not show them, and Snoozed covers just those.
#[test]
fn a_smart_mailbox_covers_what_its_list_shows() {
    let f = fixture();
    let other = f.store.add_account("other@example.com", "Other").unwrap();
    let other_inbox = f.store.upsert_mailbox(other, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let snoozed = f.add(f.inbox, 1, UNREAD, "1@x");
    f.add(f.inbox, 2, UNREAD, "2@x");
    f.add(other_inbox, 3, UNREAD, "3@x");
    let thread: ThreadId = f.store.summaries(&[snoozed]).unwrap()[0].thread;
    assert!(f.store.snooze_thread(thread, 9_999).unwrap());
    let queued = f.store.enqueue_mark_all_read(Scope::Roles(&[MailboxRole::Inbox]), 0, 0).unwrap();
    assert_eq!(queued.messages, 2);
    assert_eq!((f.unread(f.inbox), f.unread(other_inbox)), (vec![1], vec![]));
    assert_eq!(f.store.role_counts(&[MailboxRole::Inbox]).unwrap(), (2, 0));
    assert_eq!((f.due().len(), f.store.due_actions(other, 0).unwrap().len()), (1, 1), "each account sends its own");
    assert_eq!(f.store.enqueue_mark_all_read(Scope::Snoozed, 0, 0).unwrap().messages, 1);
    f.assert_counted();
}

#[test]
fn a_message_still_being_moved_is_left_out_and_counted() {
    let f = fixture();
    let doc = f.add(f.inbox, 1, UNREAD, "1@x");
    f.add(f.all, 2, UNREAD, "2@x");
    f.store.enqueue_move(f.inbox, doc, f.all, 0, 0).unwrap();
    let queued = f.store.enqueue_mark_all_read(Scope::Mailbox(f.all), 0, 0).unwrap();
    assert_eq!((queued.messages, queued.skipped), (1, 1));
}

/// What was sent is undone by a batch the other way, what was not is taken
/// back, and an action being sent right now counts as sent.
#[test]
fn a_batch_sent_in_part_is_undone_as_a_whole() {
    let f = fixture();
    for uid in 1..=4 {
        f.add(f.inbox, uid, UNREAD, &format!("{uid}@x"));
    }
    let batch = f.store.enqueue_mark_all_read(Scope::Mailbox(f.inbox), 0, 0).unwrap().batch.unwrap();
    let due = ids(&f.due());
    assert_eq!(f.store.claim_batch(&due[..2]).unwrap(), vec![(due[0], 1), (due[1], 2)]);
    assert_eq!(f.store.complete_batch(&due[..1]).unwrap(), 1);
    assert_eq!(f.store.batch_status(batch).unwrap().unwrap().waiting, 3);

    assert_eq!(f.store.undo_batch(batch, 10).unwrap(), BatchUndo { undone: 4, too_late: 0 });
    assert_eq!(f.unread(f.inbox), vec![1, 2, 3, 4]);
    f.assert_counted();
    let left = f.due();
    let unread = ActionKind::SetFlags { add: Flags::default(), remove: Flags::SEEN };
    let read = ActionKind::SetFlags { add: Flags::SEEN, remove: Flags::default() };
    assert_eq!(
        left.iter().map(|a| (a.uid, a.kind)).collect::<Vec<_>>(),
        vec![(2, read), (1, unread), (2, unread)],
        "the one being sent, then the opposites"
    );
    assert!(f.store.claim_batch(&due[2..]).unwrap().is_empty(), "undone: not sent any more");
}

#[test]
fn a_refusal_brings_the_messages_back_with_its_reason() {
    let f = fixture();
    for uid in 1..=3 {
        f.add(f.inbox, uid, UNREAD, &format!("{uid}@x"));
    }
    let batch = f.store.enqueue_mark_all_read(Scope::Mailbox(f.inbox), 0, 0).unwrap().batch.unwrap();
    let due = ids(&f.due());
    f.store.claim_batch(&due).unwrap();
    f.store.complete_batch(&due[..1]).unwrap();
    assert_eq!(f.store.reject_batch(&due[1..2], "no access").unwrap(), 1);
    assert_eq!(f.unread(f.inbox), vec![2]);
    let status = f.store.batch_status(batch).unwrap().unwrap();
    assert_eq!((status.total, status.waiting, status.refused), (3, 1, 1));
    assert_eq!(status.last_error.as_deref(), Some("no access"));

    // A refusal that may pass: sent again after a pause, for a day at most.
    assert!(f.store.postpone_batch(&due[2..], "busy", true, 100).unwrap());
    assert!(f.store.due_actions(f.account, 159).unwrap().is_empty());
    assert_eq!(f.store.due_actions(f.account, 160).unwrap().len(), 1);
    assert!(!f.store.postpone_batch(&due[2..], "busy", true, 100 + 86_400).unwrap());
    assert_eq!(f.store.batch_status(batch).unwrap().unwrap().last_error.as_deref(), Some("busy"));
}

/// After a renumbering nothing of a batch may be sent.
#[test]
fn a_renumbered_mailbox_drops_its_part_of_a_batch() {
    let f = fixture();
    f.add(f.inbox, 1, UNREAD, "1@x");
    f.add(f.all, 2, UNREAD, "2@x");
    let batch =
        f.store.enqueue_mark_all_read(Scope::Mailboxes(&[f.inbox, f.all]), 0, 0).unwrap().batch.unwrap();
    f.store.reset_mailbox(f.inbox).unwrap();
    let due = f.due();
    assert_eq!(due.iter().map(|a| a.uid).collect::<Vec<_>>(), vec![2]);
    let status = f.store.batch_status(batch).unwrap().unwrap();
    assert_eq!((status.waiting, status.refused), (1, 1));
    assert_eq!(status.last_error.as_deref(), Some("the mailbox was renumbered on the server"));
}

/// Actions of a batch have ids of their own, but are undone only together.
#[test]
fn an_action_of_a_batch_is_not_undone_alone_and_a_batch_survives_a_restart() {
    let f = fixture();
    f.add(f.inbox, 1, UNREAD, "1@x");
    let batch = f.store.enqueue_mark_all_read(Scope::Mailbox(f.inbox), 0, 0).unwrap().batch.unwrap();
    let id = f.due()[0].id;
    assert!(!f.store.undo_action(id).unwrap());
    let Fixture { _dir: dir, store, inbox, .. } = f;
    drop(store);
    let store = Store::open(dir.path()).unwrap();
    assert_eq!(store.batch_status(batch).unwrap().unwrap().waiting, 1);
    let target = store.batch_to_send(&[id]).unwrap().unwrap();
    assert_eq!((target.mailbox, target.mailbox_name.as_str(), target.uidvalidity), (inbox, "INBOX", Some(1)));
    assert_eq!(store.undo_batch(batch, 0).unwrap().undone, 1);
    assert!(store.batch_to_send(&[id]).unwrap().is_none());
}
