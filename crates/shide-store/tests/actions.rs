//! Integration tests for the offline action queue.

use shide_model::ParsedMessage;
use shide_store::{ActionKind, Flags, Location, MailboxId, MailboxRole, Store, StoreError};

/// A store with an inbox holding message 1 (uid 5, unread) and an empty archive.
fn fixture() -> (tempfile::TempDir, Store, MailboxId, MailboxId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    let parsed =
        ParsedMessage { message_id: "a@x".into(), subject: "Hi".into(), date: Some(100), ..Default::default() };
    store.ingest(&Location { mailbox: inbox, uid: 5, flags: Flags::default(), modseq: None }, b"raw", &parsed).unwrap();
    (dir, store, inbox, archive)
}

/// Flags of the only message in a mailbox list.
fn flags_in(store: &Store, mailbox: MailboxId) -> Vec<Flags> {
    store.list_mailbox(mailbox, 0, 10).unwrap().into_iter().map(|m| m.flags).collect()
}

#[test]
fn flag_changes_apply_at_once_and_wait_out_the_undo_window() {
    let (_dir, store, inbox, _) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let id = store.enqueue_set_flags(inbox, 1, Flags::SEEN, Flags::default(), 1000, 5).unwrap().unwrap();
    assert_eq!(flags_in(&store, inbox), vec![Flags::SEEN]);
    assert_eq!(store.enqueue_set_flags(inbox, 1, Flags::SEEN, Flags::default(), 1000, 5).unwrap(), None, "no-op");

    assert!(store.due_actions(account, 1004).unwrap().is_empty());
    let due = store.due_actions(account, 1005).unwrap();
    assert_eq!(due.len(), 1);
    assert_eq!((due[0].id, due[0].mailbox, due[0].uid, due[0].doc_id), (id, inbox, 5, 1));
    assert_eq!(due[0].kind, ActionKind::SetFlags { add: Flags::SEEN, remove: Flags::default() });
    assert!(store.pending_uids(inbox).unwrap().contains(&5));

    store.complete_action(id, None).unwrap();
    assert!(store.due_actions(account, 9999).unwrap().is_empty());
    assert!(store.pending_uids(inbox).unwrap().is_empty());
    assert_eq!(flags_in(&store, inbox), vec![Flags::SEEN], "the change stays");
    assert!(!store.undo_action(id).unwrap(), "too late to undo");
}

#[test]
fn undo_and_rejection_restore_flags() {
    let (_dir, store, inbox, _) = fixture();
    let id = store.enqueue_set_flags(inbox, 1, Flags::FLAGGED, Flags::default(), 0, 0).unwrap().unwrap();
    assert!(store.undo_action(id).unwrap());
    assert_eq!(flags_in(&store, inbox), vec![Flags::default()]);

    let id = store.enqueue_set_flags(inbox, 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap();
    store.retry_action_later(id, "offline").unwrap();
    assert_eq!(store.due_actions(store.accounts().unwrap()[0].id, 0).unwrap()[0].attempts, 1);
    store.reject_action(id).unwrap();
    assert_eq!(flags_in(&store, inbox), vec![Flags::default()]);
    assert!(matches!(store.reject_action(id), Err(StoreError::NotFound(_))));
}

#[test]
fn a_move_shows_in_the_destination_at_once() {
    let (_dir, store, inbox, archive) = fixture();
    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    assert!(flags_in(&store, inbox).is_empty());
    assert_eq!(store.list_mailbox(archive, 0, 10).unwrap()[0].subject, "Hi");
    assert!(store.mailbox_docs(archive).unwrap().contains(1));
    assert!(store.mailbox_copies(archive).unwrap().is_empty(), "the placeholder is invisible to sync");
    assert!(store.purge_orphans().unwrap().is_empty(), "the placeholder keeps the message alive");

    // The placeholder cannot be acted on until the server confirms the move.
    assert!(matches!(
        store.enqueue_set_flags(archive, 1, Flags::SEEN, Flags::default(), 0, 0),
        Err(StoreError::MovePending)
    ));

    store.complete_action(id, Some(42)).unwrap();
    assert_eq!(store.mailbox_copies(archive).unwrap(), vec![(42, Flags::default())]);
    assert_eq!(store.list_mailbox(archive, 0, 10).unwrap().len(), 1);
    assert!(store.enqueue_set_flags(archive, 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().is_some());
}

#[test]
fn a_move_without_a_reported_uid_drops_the_placeholder() {
    let (_dir, store, inbox, archive) = fixture();
    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    store.complete_action(id, None).unwrap();
    assert!(store.list_mailbox(archive, 0, 10).unwrap().is_empty(), "the next sync of the archive finds it");
}

#[test]
fn undoing_or_rejecting_a_move_puts_the_copy_back() {
    let (_dir, store, inbox, archive) = fixture();
    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    assert!(store.undo_action(id).unwrap());
    assert_eq!(store.mailbox_copies(inbox).unwrap(), vec![(5, Flags::default())]);
    assert!(store.list_mailbox(archive, 0, 10).unwrap().is_empty());

    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    store.reject_action(id).unwrap();
    assert_eq!(store.list_mailbox(inbox, 0, 10).unwrap().len(), 1);
}

#[test]
fn bad_targets_are_refused() {
    let (_dir, store, inbox, archive) = fixture();
    assert!(matches!(store.enqueue_move(inbox, 1, inbox, 0, 0), Err(StoreError::NotFound(_))));
    assert!(matches!(store.enqueue_move(archive, 1, inbox, 0, 0), Err(StoreError::NotFound(_))));
    assert!(matches!(store.enqueue_move(inbox, 99, archive, 0, 0), Err(StoreError::NotFound(_))));
    let other = store.add_account("other@example.com", "Other").unwrap();
    let foreign = store.upsert_mailbox(other, "INBOX", None).unwrap();
    assert!(matches!(store.enqueue_move(inbox, 1, foreign, 0, 0), Err(StoreError::NotFound(_))));
}

#[test]
fn a_sent_flag_change_is_undone_by_queueing_the_opposite() {
    let (_dir, store, inbox, _) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let id =
        store.enqueue_set_flags(inbox, 1, Flags::SEEN.with(Flags::FLAGGED), Flags::default(), 0, 0).unwrap().unwrap();
    assert_eq!(store.reverse_action(id, 0).unwrap(), None, "still pending: use undo_action instead");
    store.complete_action(id, None).unwrap();
    assert!(!store.undo_action(id).unwrap());

    let opposite = store.reverse_action(id, 50).unwrap().unwrap();
    assert_eq!(flags_in(&store, inbox), vec![Flags::default()], "restored locally at once");
    let due = store.due_actions(account, 50).unwrap();
    assert_eq!((due.len(), due[0].id), (1, opposite));
    assert_eq!(due[0].kind, ActionKind::SetFlags { add: Flags::default(), remove: Flags::SEEN.with(Flags::FLAGGED) });
    assert_eq!(store.reverse_action(id, 50).unwrap(), None, "only once");
}

#[test]
fn a_sent_move_is_undone_by_moving_back_once_the_new_copy_is_known() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    store.complete_action(id, Some(42)).unwrap();

    let back = store.reverse_action(id, 0).unwrap().unwrap();
    assert_eq!(store.list_mailbox(inbox, 0, 10).unwrap().len(), 1, "back in the inbox at once");
    let due = store.due_actions(account, 0).unwrap();
    assert_eq!((due[0].id, due[0].mailbox, due[0].uid), (back, archive, 42));
    assert_eq!(due[0].kind, ActionKind::Move { dest: inbox });

    // Without a known copy in the destination there is nothing to move back yet.
    store.undo_action(back).unwrap();
    let again = store.enqueue_move(archive, 1, inbox, 0, 0).unwrap();
    store.complete_action(again, None).unwrap();
    assert_eq!(store.reverse_action(again, 0).unwrap(), None);
}
