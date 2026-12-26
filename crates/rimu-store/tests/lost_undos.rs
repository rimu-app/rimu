//! What is kept about an accepted undo that had to be given up, for how long,
//! and what of it is told.

use rimu_model::ParsedMessage;
use rimu_store::{
    AccountId, ActionId, Flags, Location, LostUndo, LostUndoKind, MailboxId, MailboxRole, Refused, Store, SyncCursor,
};

/// An account with message 1 in the Inbox (UID 5), read to its end like the
/// empty Archive and Trash.
struct Fixture {
    /// The store's directory.
    dir: tempfile::TempDir,
    /// The store.
    store: Store,
    /// The account.
    account: AccountId,
    /// Its mailboxes.
    inbox: MailboxId,
    archive: MailboxId,
    trash: MailboxId,
}

impl Fixture {
    /// Make the account.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let mailbox = |name: &str, role| store.upsert_mailbox(account, name, Some(role)).unwrap();
        let inbox = mailbox("INBOX", MailboxRole::Inbox);
        let archive = mailbox("Archive", MailboxRole::Archive);
        let trash = mailbox("Trash", MailboxRole::Trash);
        let f = Self { dir, store, account, inbox, archive, trash };
        for mailbox in [inbox, archive, trash] {
            let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(100), highestmodseq: None };
            f.store.set_sync_cursor(mailbox, cursor).unwrap();
        }
        let parsed = ParsedMessage { message_id: "a@x".into(), subject: "Hello".into(), ..Default::default() };
        f.store.ingest(&at(inbox, 5), b"raw", &parsed).unwrap();
        f.read();
        f
    }

    /// Record that every mailbox was read to its end just now.
    fn read(&self) {
        let start = self.store.start_reading().unwrap();
        for mailbox in self.store.mailboxes(self.account).unwrap() {
            self.store.mailbox_was_read(mailbox.id, start, mailbox.uidvalidity).unwrap();
        }
    }

    /// Archive the message, have the server do that and undo it. Returns the
    /// opposite, which is due.
    fn undone(&self) -> ActionId {
        let archived = self.store.enqueue_move(self.inbox, 1, self.archive, 0, 0).unwrap();
        self.store.complete_copied_action(archived, 1, 8).unwrap();
        self.store.reverse_action(archived, 0).unwrap().unwrap()
    }

    /// What is told now.
    fn take(&self) -> Vec<LostUndo> {
        self.store.take_lost_undos(self.account).unwrap()
    }

    /// What is told when the message stays in Archive.
    fn lost(&self) -> LostUndo {
        LostUndo {
            message: 1,
            subject: "Hello".into(),
            kind: LostUndoKind::MoveBack,
            found_in: Some(self.archive),
            target: Some(self.inbox),
            target_name: "INBOX".into(),
        }
    }
}

/// An unread copy at a UID.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::default(), modseq: None }
}

/// A lost undo waits in the store until it is taken, also when the app quits,
/// and is handed out once.
#[test]
fn a_lost_undo_is_told_once_also_after_a_restart() {
    let f = Fixture::new();
    f.store.reject_action(f.undone()).unwrap();
    let expected = vec![f.lost()];
    let Fixture { dir, store, account, .. } = f;
    drop(store);
    let store = Store::open(dir.path()).unwrap();
    assert_eq!(store.take_lost_undos(account).unwrap(), expected);
    drop(store);
    let store = Store::open(dir.path()).unwrap();
    assert_eq!(store.take_lost_undos(account).unwrap(), []);
}

/// It goes with its account, and is not told for another one.
#[test]
fn a_lost_undo_belongs_to_its_account() {
    let f = Fixture::new();
    f.store.reject_action(f.undone()).unwrap();
    let other = f.store.add_account("other@example.com", "Other").unwrap();
    assert_eq!(f.store.take_lost_undos(other).unwrap(), []);
    f.store.remove_account(f.account).unwrap();
    assert_eq!(f.take(), []);
}

/// When the opposite is dropped because its mailbox was numbered anew, the
/// message has to be found again before anything is told: it may have been moved
/// back already if the opposite was on its way. Until then it is not deleted.
#[test]
fn an_undo_dropped_with_a_renumbered_mailbox_waits_for_the_next_reading() {
    for claimed in [false, true] {
        for back in [false, true] {
            let case = format!("claimed: {claimed}, back: {back}");
            let f = Fixture::new();
            let opposite = f.undone();
            if claimed {
                assert!(f.store.claim_action(opposite).unwrap());
            }
            f.store.reset_mailbox(f.archive).unwrap();
            assert_eq!(f.take(), [], "{case}: not read again yet");
            assert!(f.store.purge_orphans_so_far(f.account).unwrap().is_empty(), "{case}: still needed");
            let found = if back { f.inbox } else { f.archive };
            assert!(f.store.begin_mailbox_generation(f.archive, 2, true).unwrap(), "{case}");
            f.store.link_copy(&at(found, 9), 1).unwrap();
            f.read();
            assert_eq!(f.take(), if back { vec![] } else { vec![f.lost()] }, "{case}");
            assert_eq!(f.take(), [], "{case}: once");
        }
    }
}

/// The message is found nowhere after that. It is lost for the undo if the
/// opposite was never sent; otherwise nobody knows what became of it.
#[test]
fn a_message_that_is_nowhere_is_told_only_when_the_undo_was_not_sent() {
    for claimed in [false, true] {
        let f = Fixture::new();
        let opposite = f.undone();
        if claimed {
            assert!(f.store.claim_action(opposite).unwrap());
        }
        f.store.reset_mailbox(f.archive).unwrap();
        assert!(f.store.begin_mailbox_generation(f.archive, 2, true).unwrap());
        f.read();
        f.store.purge_orphans(f.account).unwrap();
        let expected = if claimed { vec![] } else { vec![LostUndo { found_in: None, ..f.lost() }] };
        assert_eq!(f.take(), expected, "claimed: {claimed}");
    }
}

/// A mailbox that is gone from the server has no id to name it by any more, but
/// still a name.
#[test]
fn a_deleted_target_is_told_by_its_name() {
    let f = Fixture::new();
    let work = f.store.upsert_mailbox(f.account, "Work/Offers", None).unwrap();
    f.store.set_sync_cursor(work, SyncCursor { uidvalidity: Some(1), uidnext: Some(2), highestmodseq: None }).unwrap();
    f.store.link_copy(&at(work, 1), 1).unwrap();
    let archived = f.store.enqueue_move(work, 1, f.trash, 0, 0).unwrap();
    f.store.complete_copied_action(archived, 1, 3).unwrap();
    let opposite = f.store.reverse_action(archived, 0).unwrap().unwrap();
    f.store.reject_action(opposite).unwrap();
    assert_eq!(f.store.retire_mailboxes(&[work]).unwrap(), [work]);
    let expected =
        LostUndo { found_in: Some(f.trash), target: None, target_name: "Work/Offers".into(), ..f.lost() };
    assert_eq!(f.take(), [expected]);
}

/// What the user does with the message after the undo decides where it belongs,
/// but reading or starring it does not.
#[test]
fn a_later_action_of_the_user_makes_a_lost_undo_pointless() {
    for (name, tells) in [("moved on", false), ("marked read", true)] {
        let f = Fixture::new();
        f.store.reject_action(f.undone()).unwrap();
        match name {
            "moved on" => drop(f.store.enqueue_move(f.archive, 1, f.trash, 0, 0).unwrap()),
            "marked read" => {
                assert!(f.store.enqueue_set_flags(f.archive, 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().is_some());
            }
            other => unreachable!("{other}"),
        }
        assert_eq!(f.take(), if tells { vec![f.lost()] } else { vec![] }, "{name}");
    }
}

/// A refusal after an attempt without an answer leaves open whether the undo
/// was done, a refusal of the only attempt does not.
#[test]
fn a_refused_undo_that_may_have_been_done_waits_for_a_reading() {
    for attempts in [1, 2] {
        let f = Fixture::new();
        let opposite = f.undone();
        for _ in 0..attempts {
            assert!(f.store.claim_action(opposite).unwrap());
        }
        f.store.reject_sent_action(opposite, Refused::First).unwrap();
        let at_once = f.take();
        f.read();
        let (first, later) = if attempts == 1 { (vec![f.lost()], vec![]) } else { (vec![], vec![f.lost()]) };
        assert_eq!((at_once, f.take()), (first, later), "attempts: {attempts}");
    }
}
