//! Deleting for good from Trash and Spam: what is asked, queued, undone and
//! kept.

use rimu_model::{DocId, ParsedMessage};
use rimu_store::{
    AccountId, ActionId, ActionKind, BatchKind, BatchUndo, DeletionPart, DeletionPlan, DeletionScope, Flags, Location,
    MailboxId, MailboxRole, Scope, Store, StoreError,
};

/// A store with one account.
struct Fixture {
    /// Keeps the store's directory alive.
    dir: tempfile::TempDir,
    /// The store.
    store: Store,
    /// The account.
    account: AccountId,
    /// Its inbox.
    inbox: MailboxId,
    /// Its Trash.
    trash: MailboxId,
    /// Its Spam.
    spam: MailboxId,
}

/// Open a store with one account, an inbox, Trash and Spam under
/// UIDVALIDITY 1.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let trash = store.upsert_mailbox(account, "Trash", Some(MailboxRole::Trash)).unwrap();
    let spam = store.upsert_mailbox(account, "Spam", Some(MailboxRole::Junk)).unwrap();
    for mailbox in [inbox, trash, spam] {
        assert!(store.begin_mailbox_generation(mailbox, 1, false).unwrap());
    }
    Fixture { dir, store, account, inbox, trash, spam }
}

impl Fixture {
    /// Store a message with one copy. Inputs: the mailbox, the UID and the
    /// Message-ID; the raw message is `raw <id>`. Returns the message.
    fn add(&self, mailbox: MailboxId, uid: u32, id: &str) -> DocId {
        let parsed = ParsedMessage { message_id: id.into(), date: Some(i64::from(uid)), ..Default::default() };
        let at = Location { mailbox, uid, flags: Flags::FLAGGED, modseq: None };
        self.store.ingest(&at, format!("raw {id}").as_bytes(), &parsed).unwrap().doc_id
    }

    /// Record another copy of a stored message.
    fn link(&self, mailbox: MailboxId, uid: u32, doc: DocId) {
        self.store.link_copy(&Location { mailbox, uid, flags: Flags::default(), modseq: None }, doc).unwrap();
    }

    /// The UIDs in a mailbox.
    fn uids(&self, mailbox: MailboxId) -> Vec<u32> {
        self.store.mailbox_copies(mailbox).unwrap().into_iter().map(|(uid, _)| uid).collect()
    }

    /// What emptying mailboxes would delete.
    fn plan(&self, mailboxes: &[MailboxId]) -> DeletionPlan {
        self.store.deletion_plan(DeletionScope::Mailboxes(mailboxes)).unwrap()
    }

    /// The ids of the actions due now.
    fn due(&self) -> Vec<ActionId> {
        self.store.due_actions(self.account, 1_000).unwrap().into_iter().map(|action| action.id).collect()
    }

    /// How many messages are stored, with copies or without.
    fn stored(&self) -> u64 {
        self.store.message_counts().unwrap().0
    }
}

#[test]
fn trash_is_emptied_of_what_the_user_was_asked_about() {
    let f = fixture();
    f.add(f.trash, 1, "1@x");
    f.add(f.trash, 2, "22@x");
    f.add(f.inbox, 3, "3@x");
    let plan = f.plan(&[f.trash]);
    assert_eq!((plan.messages, plan.bytes, plan.skipped), (2, "raw 1@xraw 22@x".len() as u64, 0));
    assert_eq!(plan.parts, vec![DeletionPart { mailbox: f.trash, uidvalidity: 1, uids: vec![1, 2] }]);
    assert_eq!(f.uids(f.trash), vec![1, 2], "asking changes nothing");

    // Mail that came between the question and the answer stays, also with a
    // UID below the others.
    f.add(f.trash, 9, "9@x");
    let queued = f.store.enqueue_deletion(&plan.parts, 100, 10).unwrap();
    assert_eq!((queued.messages, queued.skipped), (2, 0));
    assert_eq!(f.uids(f.trash), vec![9]);
    assert_eq!(f.store.mailbox_counts(f.trash).unwrap(), (1, 1));
    assert_eq!(f.store.recount_counts().unwrap(), 0);
    assert_eq!(f.store.due_actions(f.account, 109).unwrap(), vec![], "the undo window");
    let due = f.store.due_actions(f.account, 110).unwrap();
    assert!(due.iter().all(|a| a.kind == ActionKind::Delete && a.uidvalidity == Some(1)));
    assert_eq!(due.iter().map(|a| a.uid).collect::<Vec<_>>(), vec![1, 2]);
    assert_eq!(f.store.pending_uids(f.trash).unwrap(), [1, 2].into(), "sync does not download them again");
    assert_eq!(f.store.batch_status(queued.batch.unwrap()).unwrap().unwrap().kind, BatchKind::Delete);
}

#[test]
fn only_trash_and_spam_can_be_deleted_from() {
    let f = fixture();
    let mut refused = vec![f.inbox];
    for role in MailboxRole::ALL {
        let mailbox = f.store.upsert_mailbox(f.account, role.as_str(), Some(role)).unwrap();
        f.store.begin_mailbox_generation(mailbox, 1, false).unwrap();
        f.add(mailbox, 1, &format!("{}@x", role.as_str()));
        match role {
            MailboxRole::Trash | MailboxRole::Junk => assert_eq!(f.plan(&[mailbox]).messages, 1),
            MailboxRole::Inbox | MailboxRole::Sent | MailboxRole::Drafts | MailboxRole::Archive | MailboxRole::All => {
                refused.push(mailbox);
            }
        }
    }
    refused.push(f.store.upsert_mailbox(f.account, "Work", None).unwrap());
    let doc = f.add(f.trash, 5, "5@x");
    for mailbox in refused {
        let plan = f.store.deletion_plan(DeletionScope::Mailboxes(&[mailbox]));
        assert!(matches!(plan, Err(StoreError::NotDeletable)));
        assert!(matches!(
            f.store.deletion_plan(DeletionScope::Messages(&[(mailbox, doc)])),
            Err(StoreError::NotDeletable)
        ));
        // Also when the app hands in copies of its own making, and then
        // nothing of the rest is deleted either.
        let parts = [
            DeletionPart { mailbox: f.trash, uidvalidity: 1, uids: vec![5] },
            DeletionPart { mailbox, uidvalidity: 1, uids: vec![1] },
        ];
        assert!(matches!(f.store.enqueue_deletion(&parts, 0, 0), Err(StoreError::NotDeletable)));
        assert_eq!(f.uids(f.trash), vec![5]);
    }
    assert!(f.due().is_empty());
}

#[test]
fn a_mailbox_renumbered_since_the_question_loses_nothing() {
    let f = fixture();
    f.add(f.trash, 1, "1@x");
    let plan = f.plan(&[f.trash]);
    f.store.reset_mailbox(f.trash).unwrap();
    f.store.begin_mailbox_generation(f.trash, 2, false).unwrap();
    f.add(f.trash, 1, "other@x");
    let queued = f.store.enqueue_deletion(&plan.parts, 0, 0).unwrap();
    assert_eq!((queued.batch, queued.skipped), (None, 1));
    assert_eq!(f.uids(f.trash), vec![1]);
}

#[test]
fn listed_messages_and_conversations_are_deleted_only_from_their_mailbox() {
    let f = fixture();
    let first = f.add(f.trash, 1, "1@x");
    f.link(f.trash, 4, first);
    f.link(f.inbox, 7, first);
    let second = f.add(f.spam, 2, "2@x");
    f.add(f.trash, 3, "3@x");
    let thread = f.store.summaries(&[second]).unwrap()[0].thread;
    let messages = f.store.deletion_plan(DeletionScope::Messages(&[(f.trash, first)])).unwrap();
    assert_eq!((messages.messages, messages.parts[0].uids.clone()), (1, vec![1, 4]), "both copies there");
    let threads = f.store.deletion_plan(DeletionScope::Threads(&[(f.spam, thread), (f.trash, thread)])).unwrap();
    assert_eq!(threads.parts, vec![DeletionPart { mailbox: f.spam, uidvalidity: 1, uids: vec![2] }]);
    f.store.enqueue_deletion(&messages.parts, 0, 0).unwrap();
    f.store.enqueue_deletion(&threads.parts, 0, 0).unwrap();
    assert_eq!((f.uids(f.trash), f.uids(f.spam), f.uids(f.inbox)), (vec![3], vec![], vec![7]));
    // The one also in the inbox is still a message like any other.
    assert_eq!(f.store.docs_being_deleted().unwrap().iter().collect::<Vec<_>>(), vec![second]);
    f.store.complete_batch(&f.due()).unwrap();
    assert_eq!(f.store.purge_orphans(f.account).unwrap(), vec![second]);
    assert_eq!(f.uids(f.inbox), vec![7]);
}

#[test]
fn a_deletion_is_cancelled_until_it_is_sent() {
    let f = fixture();
    for uid in 1..=4 {
        f.add(f.trash, uid, &format!("{uid}@x"));
    }
    let batch = f.store.enqueue_deletion(&f.plan(&[f.trash]).parts, 0, 0).unwrap().batch.unwrap();
    assert_eq!(f.store.purge_orphans(f.account).unwrap(), Vec::<DocId>::new(), "kept for undo");
    let due = f.due();
    f.store.claim_batch(&due[..2]).unwrap();
    f.store.complete_batch(&due[..1]).unwrap();
    let status = f.store.batch_status(batch).unwrap().unwrap();
    assert_eq!((status.total, status.waiting, status.unsent), (4, 3, 2));
    // The one deleted is purged with its action before the user asks.
    assert_eq!(f.store.purge_orphans(f.account).unwrap().len(), 1);

    assert_eq!(f.store.undo_batch(batch, 0).unwrap(), BatchUndo { undone: 2, too_late: 2 });
    assert_eq!(f.uids(f.trash), vec![3, 4]);
    let copies = f.store.mailbox_copies(f.trash).unwrap();
    assert!(copies.iter().all(|(_, flags)| *flags == Flags::FLAGGED), "as they were");
    assert_eq!(f.store.recount_counts().unwrap(), 0);
    assert_eq!(f.due(), due[1..2], "the one being sent goes on");
    assert_eq!(f.store.undo_batch(batch, 0).unwrap(), BatchUndo { undone: 0, too_late: 2 });
}

#[test]
fn a_refused_deletion_comes_back_with_its_reason() {
    let f = fixture();
    f.add(f.trash, 1, "1@x");
    let batch = f.store.enqueue_deletion(&f.plan(&[f.trash]).parts, 0, 0).unwrap().batch.unwrap();
    f.store.claim_batch(&f.due()).unwrap();
    f.store.reject_batch(&f.due(), "read-only").unwrap();
    assert_eq!(f.uids(f.trash), vec![1]);
    let status = f.store.batch_status(batch).unwrap().unwrap();
    assert_eq!((status.waiting, status.refused, status.last_error.as_deref()), (0, 1, Some("read-only")));
    assert_eq!(f.store.undo_batch(batch, 0).unwrap(), BatchUndo::default());
}

/// Gone from conversations and the system's search at once, and for good
/// with everything stored once the server has deleted it.
#[test]
fn a_message_being_deleted_is_hidden_and_then_purged() {
    let f = fixture();
    let doc = f.add(f.trash, 1, "1@x");
    let thread = f.store.summaries(&[doc]).unwrap()[0].thread;
    f.store.reset_system_search(Some("token")).unwrap();
    f.store.mark_system_search_listed(&[doc]).unwrap();
    let batch = f.store.enqueue_deletion(&f.plan(&[f.trash]).parts, 0, 0).unwrap().batch.unwrap();
    assert!(f.store.thread_messages(thread, None, Some(f.trash)).unwrap().is_empty());
    assert!(f.store.list_conversations(Scope::Mailbox(f.trash), 0, 10).unwrap().is_empty());
    assert_eq!(f.store.withdraw_hidden_from_system_search().unwrap(), 1);
    assert!(f.store.system_search_waiting(10).unwrap().is_empty());
    assert!(f.store.docs_being_deleted().unwrap().contains(doc));

    f.store.undo_batch(batch, 0).unwrap();
    assert!(f.store.docs_being_deleted().unwrap().is_empty());
    f.store.enqueue_deletion(&f.plan(&[f.trash]).parts, 0, 0).unwrap();
    f.store.complete_batch(&f.due()).unwrap();
    assert!(f.store.docs_being_deleted().unwrap().contains(doc), "until the purge");
    assert_eq!(f.store.purge_orphans(f.account).unwrap(), vec![doc]);
    assert_eq!(f.stored(), 0);
    assert!(f.store.docs_being_deleted().unwrap().is_empty());
    let files = walk(&f.dir.path().join("messages"));
    assert_eq!(files, 0, "the message's file went with it");
}

/// How many files are under a directory.
fn walk(dir: &std::path::Path) -> usize {
    let Ok(entries) = std::fs::read_dir(dir) else { return 0 };
    entries
        .map(|entry| entry.unwrap().path())
        .map(|path| if path.is_dir() { walk(&path) } else { 1 })
        .sum()
}

/// A Gmail message that is being labelled or moved may be about to be
/// elsewhere; so is a message on its way into the Trash. Both are left out.
#[test]
fn messages_with_an_unconfirmed_move_or_label_are_left_out() {
    let f = fixture();
    let label = f.store.upsert_mailbox(f.account, "Work", None).unwrap();
    let labelled = f.add(f.trash, 1, "1@x");
    f.store.set_gmail_id(labelled, 11).unwrap();
    f.store.enqueue_add_label(f.trash, labelled, label, 0, 0).unwrap().unwrap();
    let moving = f.add(f.inbox, 2, "2@x");
    f.store.enqueue_move(f.inbox, moving, f.trash, 0, 0).unwrap();
    f.add(f.trash, 3, "3@x");
    let plan = f.plan(&[f.trash]);
    assert_eq!((plan.messages, plan.skipped, plan.parts[0].uids.clone()), (1, 2, vec![3]));
    // Also when the label came between the question and the answer.
    let part = DeletionPart { mailbox: f.trash, uidvalidity: 1, uids: vec![1, 3] };
    let queued = f.store.enqueue_deletion(&[part], 0, 0).unwrap();
    assert_eq!((queued.messages, queued.skipped), (1, 1));
}

#[test]
fn removing_an_account_takes_the_messages_waiting_to_be_deleted() {
    let f = fixture();
    let doc = f.add(f.trash, 1, "1@x");
    f.store.enqueue_deletion(&f.plan(&[f.trash]).parts, 0, 0).unwrap();
    assert_eq!(f.store.remove_account(f.account).unwrap(), vec![doc]);
    assert_eq!(walk(&f.dir.path().join("messages")), 0);
}
