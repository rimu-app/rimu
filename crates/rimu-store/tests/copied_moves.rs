//! What is kept about the copies of a move without `MOVE`, and for how long.

use rimu_model::ParsedMessage;
use rimu_store::{
    AccountId, Action, Flags, Location, MailboxId, MailboxRole, ServerPlace, Store, SyncCursor,
};

/// A store with message 1 in the Inbox (UID 5) and an empty Archive, both
/// numbered 1, and the message's move to Archive queued. Returns it with the
/// account, the Inbox, Archive and the move.
fn fixture() -> (tempfile::TempDir, Store, AccountId, MailboxId, MailboxId, Action) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    for mailbox in [inbox, archive] {
        let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(100), highestmodseq: None };
        store.set_sync_cursor(mailbox, cursor).unwrap();
    }
    let parsed = ParsedMessage { message_id: "a@x".into(), ..Default::default() };
    store.ingest(&at(inbox, 5), b"raw", &parsed).unwrap();
    store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    let action = store.due_actions(account, 1).unwrap().remove(0);
    (dir, store, account, inbox, archive, action)
}

/// An unread copy at a UID.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::default(), modseq: None }
}

/// A copy the server named is known to its move while that is queued, is to
/// be looked at once the move was refused, and is forgotten once it is done.
#[test]
fn a_named_copy_is_kept_until_its_move_is_done() {
    for refused in [true, false] {
        let (_dir, store, account, inbox, archive, action) = fixture();
        let note = store.note_copied_move(&action, 5, 1, archive).unwrap();
        assert!(store.was_copied_unnamed(action.id).unwrap());
        assert_eq!(store.copy_made_for(action.id).unwrap(), None, "not named yet");
        store.name_copied_move(note, 1, 42).unwrap();
        assert!(!store.was_copied_unnamed(action.id).unwrap());
        let made = store.copy_made_for(action.id).unwrap().unwrap();
        let place = |mailbox, name: &str, uid| ServerPlace { mailbox, name: name.into(), uidvalidity: 1, uid };
        assert_eq!((&made.original, &made.copy), (&place(inbox, "INBOX", 5), &place(archive, "Archive", 42)));
        assert!(store.copies_of_refused_moves(account).unwrap().is_empty(), "still queued");
        if refused {
            store.reject_action(action.id).unwrap();
            assert_eq!(store.copies_of_refused_moves(account).unwrap(), std::slice::from_ref(&made));
            store.link_copy(&at(archive, 42), 1).unwrap();
            store.copied_move_removed(&made).unwrap();
            assert!(store.mailbox_copies(archive).unwrap().is_empty());
        } else {
            store.complete_copied_action(action.id, 1, 42).unwrap();
            assert_eq!(store.mailbox_copies(archive).unwrap().len(), 1);
        }
        assert_eq!(store.copy_made_for(action.id).unwrap(), None);
        assert!(store.copies_of_refused_moves(account).unwrap().is_empty());
    }
}

/// A copy that was never named is told about once, when both mailboxes were
/// read since the move was refused and the message is there twice. It is not among those to remove.
#[test]
fn a_copy_without_a_name_is_told_once() {
    for in_archive in [&[42][..], &[42, 43], &[]] {
        let (_dir, store, account, inbox, archive, action) = fixture();
        let read = |mailbox| store.mailbox_was_read(mailbox, store.start_reading().unwrap(), Some(1)).unwrap();
        let too_early = store.start_reading().unwrap();
        store.note_copied_move(&action, 5, 1, archive).unwrap();
        assert!(store.settle_unnamed_copies(account).unwrap().is_empty(), "still queued");
        store.reject_action(action.id).unwrap();
        for uid in in_archive {
            store.link_copy(&at(archive, *uid), 1).unwrap();
        }
        assert!(store.copies_of_refused_moves(account).unwrap().is_empty());
        for mailbox in [inbox, archive] {
            store.mailbox_was_read(mailbox, too_early, Some(1)).unwrap();
        }
        assert!(store.settle_unnamed_copies(account).unwrap().is_empty(), "read before the refusal");
        read(archive);
        assert!(store.settle_unnamed_copies(account).unwrap().is_empty(), "the Inbox was not read since");
        read(inbox);
        let told: &[MailboxId] = if in_archive.is_empty() { &[] } else { &[archive] };
        assert_eq!(store.settle_unnamed_copies(account).unwrap(), told, "{in_archive:?}");
        assert!(store.settle_unnamed_copies(account).unwrap().is_empty(), "once");
        assert_eq!(store.mailbox_copies(archive).unwrap().len(), in_archive.len());
    }
}

/// The note of a move is about the copy that move made. A copy that was in
/// Archive before, and goes to the Inbox by hand, is not the moved message
/// coming back, and is not counted as the one too many.
#[test]
fn another_copy_is_not_taken_for_the_noted_one() {
    for known_leaves in [true, false] {
        let (_dir, store, account, inbox, archive, action) = fixture();
        store.link_copy(&at(archive, 3), 1).unwrap();
        assert!(store.claim_action(action.id).unwrap());
        store.note_copied_move(&action, 5, 1, archive).unwrap();
        store.reject_action(action.id).unwrap();
        if known_leaves {
            let by_hand = store.enqueue_move(archive, 1, inbox, 0, 0).unwrap();
            store.complete_copied_action(by_hand, 1, 9).unwrap();
        }
        // The server took the COPY, and another client the original.
        store.link_copy(&at(archive, 42), 1).unwrap();
        store.remove_copy(inbox, 5).unwrap();
        for mailbox in [inbox, archive] {
            store.mailbox_was_read(mailbox, store.start_reading().unwrap(), Some(1)).unwrap();
        }
        assert!(store.settle_unnamed_copies(account).unwrap().is_empty(), "left: {known_leaves}");
    }
}
