//! Which of the copies noted for a move without `MOVE` can go after a sync.

use rimu_model::ParsedMessage;
use rimu_store::{AccountId, CopiedMoveId, Flags, Location, MailboxId, MailboxRole, Store, SyncCursor};

/// A store with message 1 in the Inbox (UID 5) and in Archive (UID 42), both
/// mailboxes numbered 1. Returns it with the account, the Inbox and Archive.
fn fixture() -> (tempfile::TempDir, Store, AccountId, MailboxId, MailboxId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    for mailbox in [inbox, archive] {
        number(&store, mailbox, 1);
    }
    let parsed = ParsedMessage { message_id: "a@x".into(), ..Default::default() };
    store.ingest(&at(inbox, 5), b"raw", &parsed).unwrap();
    store.link_copy(&at(archive, 42), 1).unwrap();
    (dir, store, account, inbox, archive)
}

/// Set a mailbox's UIDVALIDITY.
fn number(store: &Store, mailbox: MailboxId, uidvalidity: u32) {
    let cursor = SyncCursor { uidvalidity: Some(uidvalidity), uidnext: Some(100), highestmodseq: None };
    store.set_sync_cursor(mailbox, cursor).unwrap();
}

/// An unread copy at a UID.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::default(), modseq: None }
}

/// A noted copy goes once nothing is queued for its message; only a note
/// from before the sync is judged, and an unanswered one never.
#[test]
fn a_noted_copy_goes_when_the_sync_could_see_it() {
    let (_dir, store, account, inbox, archive) = fixture();
    let before = store.latest_copied_move().unwrap();
    let note = store.note_copied_move(1, archive, 1, 40).unwrap();
    assert!(store.extra_copies(account, note).unwrap().is_empty(), "not known to be made");
    assert_eq!(store.unanswered_copied_moves(account).unwrap()[0].1.uid, 40);
    store.copied_move_made(note, Some((1, 42))).unwrap();
    assert!(store.unanswered_copied_moves(account).unwrap().is_empty());
    assert!(store.extra_copies(account, before).unwrap().is_empty(), "noted during the sync");
    let marked = store.enqueue_set_flags(inbox, 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap();
    assert!(store.extra_copies(account, note).unwrap().is_empty(), "a change is queued");
    store.complete_action(marked, None).unwrap();

    let extra = store.extra_copies(account, note).unwrap();
    assert_eq!((extra[0].extra.mailbox, extra[0].extra.uid), (archive, 42));
    assert_eq!((extra[0].other.mailbox, extra[0].other.uid), (inbox, 5));
    store.extra_copy_removed(&extra[0]).unwrap();
    assert!(store.mailbox_copies(archive).unwrap().is_empty());
    assert_eq!(store.mailbox_copies(inbox).unwrap().len(), 1);
    assert_eq!(store.latest_copied_move().unwrap(), CopiedMoveId(0));
}

/// The note is forgotten and the copy stays when the copy is the only one,
/// the other one is marked deleted, or the mailbox was renumbered.
#[test]
fn a_noted_copy_stays_when_it_is_needed_or_not_known() {
    for case in ["the only one", "the other is deleted", "renumbered"] {
        let (_dir, store, account, inbox, archive) = fixture();
        let note = store.note_copied_move(1, archive, 1, 42).unwrap();
        store.copied_move_made(note, None).unwrap();
        match case {
            "the only one" => drop(store.reset_mailbox(inbox).unwrap()),
            "the other is deleted" => {
                let id = store.enqueue_set_flags(inbox, 1, Flags::DELETED, Flags::default(), 0, 0).unwrap().unwrap();
                store.complete_action(id, None).unwrap();
            }
            "renumbered" => number(&store, archive, 2),
            other => panic!("unhandled case: {other}"),
        }
        assert!(store.extra_copies(account, note).unwrap().is_empty(), "{case}");
        assert_eq!(store.latest_copied_move().unwrap(), CopiedMoveId(0), "{case}");
        assert_eq!(store.mailbox_copies(archive).unwrap().len(), 1, "{case}");
    }
}
