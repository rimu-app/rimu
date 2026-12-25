//! Integration tests for the offline action queue.

use rimu_model::ParsedMessage;
use rimu_store::{ActionKind, Arrival, Flags, Location, MailboxId, MailboxRole, Refused, Store, StoreError, SyncCursor, ToSend, UndoneActions};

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

/// Record that mailboxes without a UIDVALIDITY were read to their end now.
fn read(store: &Store, mailboxes: &[MailboxId]) {
    for mailbox in mailboxes {
        store.mailbox_was_read(*mailbox, store.start_reading().unwrap(), None).unwrap();
    }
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

/// A Gmail message has the same flags under each label, so a change shows
/// on every copy, sync leaves them all alone meanwhile, and undo takes it
/// back everywhere; copies on another server are messages of their own.
#[test]
fn a_flag_change_reaches_every_copy_of_a_gmail_message() {
    for gmail in [true, false] {
        let (_dir, store, inbox, all) = fixture();
        store.link_copy(&Location { mailbox: all, uid: 9, flags: Flags::default(), modseq: None }, 1).unwrap();
        if gmail {
            store.set_gmail_id(1, 777).unwrap();
        }
        let elsewhere = |flags: Flags| vec![if gmail { flags } else { Flags::default() }];
        let id = store.enqueue_set_flags(inbox, 1, Flags::FLAGGED, Flags::default(), 0, 5).unwrap().unwrap();
        assert_eq!((flags_in(&store, inbox), flags_in(&store, all)), (vec![Flags::FLAGGED], elsewhere(Flags::FLAGGED)));
        assert_eq!(store.pending_uids(all).unwrap().contains(&9), gmail);
        assert!(store.undo_action(id).unwrap());
        assert_eq!((flags_in(&store, inbox), flags_in(&store, all)), (vec![Flags::default()], vec![Flags::default()]));
        assert!(store.pending_uids(all).unwrap().is_empty());
    }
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

/// A claim decides between sending and undoing: what is undone first cannot
/// be claimed, and what is claimed stays queued with its opposite behind it.
#[test]
fn a_claimed_change_is_undone_by_its_opposite() {
    let (_dir, store, inbox, _) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let id = store.enqueue_set_flags(inbox, 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap();
    assert!(store.undo_action(id).unwrap());
    assert!(!store.claim_action(id).unwrap(), "undone first: not to be sent");

    let id = store.enqueue_set_flags(inbox, 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap();
    assert!(store.claim_action(id).unwrap());
    assert!(store.undo_action(id).unwrap());
    assert_eq!(flags_in(&store, inbox), vec![Flags::default()]);
    assert!(!store.undo_action(id).unwrap(), "only once");
    let due = store.due_actions(account, 0).unwrap();
    assert_eq!(due.iter().map(|a| a.id).collect::<Vec<_>>()[0], id, "sent again, then the opposite");
    assert_eq!(due[1].kind, ActionKind::SetFlags { add: Flags::default(), remove: Flags::SEEN });
}

/// A refusal of the command itself ends a claim; one before the command, or
/// one after an attempt without an answer, does not.
#[test]
fn only_a_refused_command_ends_its_claim() {
    // (claims made, whether the command was refused, actions queued after undo)
    for (claims, tried, queued) in [(1, true, 0), (1, false, 2), (2, true, 2)] {
        let (_dir, store, inbox, _) = fixture();
        let account = store.accounts().unwrap()[0].id;
        let id = store.enqueue_set_flags(inbox, 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap();
        for _ in 0..claims {
            assert!(store.claim_action(id).unwrap());
        }
        assert!(store.postpone_action(id, "busy", tried, 100).unwrap());
        assert!(store.undo_action(id).unwrap());
        assert_eq!(flags_in(&store, inbox), vec![Flags::default()]);
        assert_eq!(store.due_actions(account, i64::MAX).unwrap().len(), queued, "{claims} claims, tried: {tried}");
    }
}

/// The opposite of a claimed move waits for the UID of the moved copy.
#[test]
fn a_claimed_move_goes_back_once_its_new_copy_is_known() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    assert!(store.claim_action(id).unwrap() && store.undo_action(id).unwrap());
    read(&store, &[inbox, archive]);
    assert_eq!((flags_in(&store, inbox).len(), flags_in(&store, archive).len()), (1, 0), "back at once");
    let due: Vec<_> = store.due_actions(account, i64::MAX).unwrap().iter().map(|a| a.id).collect();
    assert_eq!(due, [id], "the way back is not due yet");
    assert_eq!(store.settle_undone_actions(account).unwrap().ready, 0, "nor given up");

    store.complete_action(id, Some(42)).unwrap();
    let due = store.due_actions(account, 0).unwrap();
    assert_eq!((due.len(), due[0].mailbox, due[0].uid), (1, archive, 42));
    assert_eq!(due[0].kind, ActionKind::Move { dest: inbox });
    assert_eq!((flags_in(&store, inbox).len(), flags_in(&store, archive).len()), (1, 0));
    store.complete_action(due[0].id, Some(6)).unwrap();
    assert_eq!(store.mailbox_copies(inbox).unwrap(), vec![(6, Flags::default())]);
}

/// A way back without a copy does not stay, and neither does the placeholder
/// that stands for it. Only a sync that read both mailboxes after the server's
/// last word can tell that there is no copy, and the first one that did does.
#[test]
fn a_way_back_without_a_copy_is_given_up_at_the_first_look() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    assert!(store.claim_action(id).unwrap() && store.undo_action(id).unwrap());
    let too_early = store.start_reading().unwrap();
    store.complete_action(id, None).unwrap();
    for mailbox in [inbox, archive] {
        store.mailbox_was_read(mailbox, too_early, None).unwrap();
    }
    for looked_into in ["both, but too early", "the Inbox", "a renumbered Archive"] {
        assert_eq!(store.settle_undone_actions(account).unwrap(), UndoneActions::default());
        assert_eq!(flags_in(&store, inbox).len(), 1, "{looked_into}");
        match looked_into {
            "both, but too early" => read(&store, &[inbox]),
            _ => store.mailbox_was_read(archive, store.start_reading().unwrap(), Some(7)).unwrap(),
        }
    }
    read(&store, &[archive]);
    assert_eq!(store.settle_undone_actions(account).unwrap(), UndoneActions { ready: 0, given_up: 1 });
    assert!(flags_in(&store, inbox).is_empty() && store.pending_uids(archive).unwrap().is_empty());
}

/// Undoing a change that set two flags, of which one was set before, takes
/// off the other one, before the server's answer and after it.
#[test]
fn an_undone_flag_change_leaves_what_was_set_before() {
    for done in [false, true] {
        let (_dir, store, inbox, _) = fixture();
        store.set_flags(inbox, 5, Flags::FLAGGED, None).unwrap();
        let both = Flags::FLAGGED.with(Flags::SEEN);
        let id = store.enqueue_set_flags(inbox, 1, both, Flags::default(), 0, 0).unwrap().unwrap();
        assert!(store.claim_action(id).unwrap());
        if done {
            store.complete_action(id, None).unwrap();
        }
        assert!(store.undo_actions(&[id], 0).unwrap(), "done: {done}");
        assert_eq!(flags_in(&store, inbox), [Flags::FLAGGED], "done: {done}");
    }
}

/// A label goes back through the copy it was taken off through, and an added
/// one is taken off through the copy that got it, whatever other copies there
/// are. Without that copy a removed label stays off.
#[test]
fn a_label_is_undone_through_the_copy_it_was_changed_through() {
    for done in [false, true] {
        for gone in [false, true] {
            let case = format!("done: {done}, gone: {gone}");
            let (_dir, store, _, label) = fixture();
            let account = store.accounts().unwrap()[0].id;
            let all = store.upsert_mailbox(account, "All Mail", Some(MailboxRole::All)).unwrap();
            let copy = |mailbox, uid| Location { mailbox, uid, flags: Flags::default(), modseq: None };
            for (mailbox, uid) in [(all, 90), (label, 40)] {
                store.link_copy(&copy(mailbox, uid), 1).unwrap();
            }
            let removed = store.enqueue_remove_label(label, 1, 0, 0).unwrap();
            let ToSend::Ready(target) = store.action_to_send(&store.due_actions(account, 0).unwrap()[0]).unwrap() else {
                panic!("{case}: not ready")
            };
            assert_eq!((target.mailbox, target.uid), (all, 90), "{case}");
            assert!(store.claim_action_for(removed, &target).unwrap());
            if done {
                store.complete_action(removed, None).unwrap();
            }
            store.link_copy(&copy(all, 91), 1).unwrap();
            if gone {
                store.remove_copy(all, 90).unwrap();
            }
            assert_eq!(store.undo_actions(&[removed], 0).unwrap(), !gone, "{case}");
            if gone {
                assert!(flags_in(&store, label).is_empty(), "{case}");
                continue;
            }
            let back = store.due_actions(account, 0).unwrap().pop().unwrap();
            assert_eq!((back.mailbox, back.uid, back.kind), (all, 90, ActionKind::AddLabel { label }), "{case}");

            // And the other way round.
            if !done {
                store.complete_action(removed, None).unwrap();
            }
            store.complete_action(back.id, Some(41)).unwrap();
            let added = store.reverse_action(back.id, 0).unwrap().unwrap();
            let due = store.due_actions(account, 0).unwrap().pop().unwrap();
            assert_eq!((due.id, due.mailbox, due.uid, due.kind), (added, label, 41, ActionKind::RemoveLabel), "{case}");
            let ToSend::Ready(target) = store.action_to_send(&due).unwrap() else { panic!("{case}: not ready") };
            assert_eq!((target.mailbox, target.uid), (all, 90), "{case}");
        }
    }
}

/// A copy that may be the moved one goes away before anybody read the mailbox
/// to its end, while the move is on its way or after it. What is there then
/// may be another client's, so it is not moved back.
#[test]
fn a_copy_that_went_before_a_whole_reading_leaves_no_telling() {
    for (undone, seen_before_the_answer) in [(true, true), (true, false), (false, true), (false, false)] {
        let case = format!("undone meanwhile: {undone}, seen before the answer: {seen_before_the_answer}");
        let (_dir, store, inbox, archive) = fixture();
        let account = store.accounts().unwrap()[0].id;
        let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
        let copy = |uid| Location { mailbox: archive, uid, flags: Flags::default(), modseq: None };
        assert!(store.claim_action(id).unwrap(), "{case}");
        assert!(!undone || store.undo_action(id).unwrap(), "{case}");
        let come_and_go = || {
            store.link_copy(&copy(3), 1).unwrap();
            store.remove_copy(archive, 3).unwrap();
        };
        if seen_before_the_answer {
            come_and_go();
            store.complete_action(id, None).unwrap();
        } else {
            store.complete_action(id, None).unwrap();
            come_and_go();
        }
        store.link_copy(&copy(4), 1).unwrap();
        read(&store, &[inbox, archive]);
        let settled = store.settle_undone_actions(account).unwrap();
        assert_eq!((settled.ready, settled.given_up), (0, usize::from(undone)), "{case}");
        assert_eq!(store.reverse_action(id, 0).unwrap(), None, "{case}");
        assert!(store.due_actions(account, i64::MAX).unwrap().is_empty(), "{case}");
        assert_eq!(store.mailbox_copies(archive).unwrap().len(), 1, "{case}");
    }
}

/// A copy the server named under numbers not seen here yet is moved back by
/// those, also when the sync that sees them resets the mailbox first. Refused
/// before that, it does not turn up among copies of the old numbering.
#[test]
fn a_copy_named_under_new_numbers_is_moved_back_by_them() {
    for reset in [false, true] {
        let (_dir, store, inbox, archive) = fixture();
        let account = store.accounts().unwrap()[0].id;
        let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(1), highestmodseq: None };
        store.set_sync_cursor(archive, cursor).unwrap();
        let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
        assert_eq!(store.complete_copied_action(id, 2, 3).unwrap(), None);
        let back = store.reverse_action(id, 0).unwrap().unwrap();
        if reset {
            store.reset_mailbox(archive).unwrap();
            assert!(store.begin_mailbox_generation(archive, 2, true).unwrap());
        }
        let due = store.due_actions(account, 0).unwrap();
        assert_eq!((due[0].id, due[0].uid, due[0].uidvalidity), (back, 3, Some(2)), "reset: {reset}");
        store.reject_action(back).unwrap();
        assert_eq!(store.mailbox_copies(archive).unwrap().len(), usize::from(reset), "reset: {reset}");
    }
}

/// A label undone during its command and given again is not taken off.
#[test]
fn a_label_given_again_after_an_undo_stays() {
    let (_dir, store, inbox, label) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let first = store.enqueue_add_label(inbox, 1, label, 0, 0).unwrap().unwrap();
    assert!(store.claim_action(first).unwrap() && store.undo_action(first).unwrap());
    assert!(flags_in(&store, label).is_empty());
    let again = store.enqueue_add_label(inbox, 1, label, 0, 0).unwrap().unwrap();
    store.complete_action(first, Some(42)).unwrap();
    let due: Vec<_> = store.due_actions(account, i64::MAX).unwrap().iter().map(|a| a.id).collect();
    assert_eq!(due, [again]);
    store.complete_action(again, Some(42)).unwrap();
    assert_eq!(store.mailbox_copies(label).unwrap(), vec![(42, Flags::default())]);
}

/// A message without a copy stays while an opposite waits for one, and, after
/// a sync that did not read every mailbox, while the rules wait for it.
#[test]
fn a_message_without_a_copy_stays_while_something_waits_for_it() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    assert!(store.claim_action(id).unwrap() && store.undo_action(id).unwrap());
    store.reject_sent_action(id, Refused::Before).unwrap();
    store.remove_copy(inbox, 5).unwrap();
    assert!(store.purge_orphans(account).unwrap().is_empty(), "the way back waits");
    read(&store, &[inbox]);
    store.settle_undone_actions(account).unwrap();
    assert!(store.purge_orphans(account).unwrap().is_empty(), "nobody looked into Archive");
    read(&store, &[archive]);
    store.settle_undone_actions(account).unwrap();
    assert_eq!(store.purge_orphans(account).unwrap(), [1]);

    let parsed = ParsedMessage { message_id: "b@x".into(), ..Default::default() };
    let copy = Location { mailbox: archive, uid: 7, flags: Flags::default(), modseq: None };
    let fresh = store.ingest_as(&copy, b"new", &parsed, Arrival::New).unwrap().doc_id;
    store.remove_copy(archive, 7).unwrap();
    assert!(store.purge_orphans_so_far(account).unwrap().is_empty());
    assert_eq!(store.purge_orphans(account).unwrap(), [fresh]);
}

/// A message moved to where nobody looked since is not taken for deleted,
/// however long that takes; one that is not there then is.
#[test]
fn a_moved_message_stays_until_its_new_mailbox_was_read() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    let too_early = store.start_reading().unwrap();
    store.complete_action(id, None).unwrap();
    store.mailbox_was_read(archive, too_early, None).unwrap();
    assert!(store.purge_orphans(account).unwrap().is_empty());
    assert!(store.purge_orphans_so_far(account).unwrap().is_empty());
    read(&store, &[archive]);
    assert_eq!(store.purge_orphans(account).unwrap(), [1]);
}

#[test]
fn a_move_shows_in_the_destination_at_once() {
    let (_dir, store, inbox, archive) = fixture();
    let id = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    assert!(flags_in(&store, inbox).is_empty());
    assert_eq!(store.list_mailbox(archive, 0, 10).unwrap()[0].subject, "Hi");
    assert!(store.mailbox_docs(archive).unwrap().contains(1));
    assert!(store.mailbox_copies(archive).unwrap().is_empty(), "the placeholder is invisible to sync");
    assert!(
        store.purge_orphans(store.accounts().unwrap()[0].id).unwrap().is_empty(),
        "the placeholder keeps the message alive"
    );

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

#[test]
fn adding_a_label_keeps_the_copy_and_shows_in_the_label_at_once() {
    let (_dir, store, inbox, label) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let id = store.enqueue_add_label(inbox, 1, label, 1000, 5).unwrap().unwrap();
    assert_eq!(store.mailbox_copies(inbox).unwrap(), vec![(5, Flags::default())], "the message stays where it was");
    assert_eq!(store.list_mailbox(label, 0, 10).unwrap()[0].subject, "Hi");
    assert!(store.mailbox_copies(label).unwrap().is_empty(), "the placeholder is invisible to sync");
    assert_eq!(store.enqueue_add_label(inbox, 1, label, 1000, 5).unwrap(), None, "already labelled");

    assert!(store.due_actions(account, 1004).unwrap().is_empty());
    let due = store.due_actions(account, 1005).unwrap();
    assert_eq!((due[0].id, due[0].mailbox, due[0].uid), (id, inbox, 5));
    assert_eq!(due[0].kind, ActionKind::AddLabel { label });

    store.complete_action(id, Some(42)).unwrap();
    assert_eq!(store.mailbox_copies(label).unwrap(), vec![(42, Flags::default())]);
    assert_eq!(store.mailbox_copies(inbox).unwrap(), vec![(5, Flags::default())]);
}

#[test]
fn undoing_or_rejecting_an_added_label_drops_the_placeholder() {
    let (_dir, store, inbox, label) = fixture();
    let id = store.enqueue_add_label(inbox, 1, label, 0, 0).unwrap().unwrap();
    assert!(store.undo_action(id).unwrap());
    assert!(store.list_mailbox(label, 0, 10).unwrap().is_empty());
    assert_eq!(store.mailbox_copies(inbox).unwrap(), vec![(5, Flags::default())]);

    let id = store.enqueue_add_label(inbox, 1, label, 0, 0).unwrap().unwrap();
    store.reject_action(id).unwrap();
    assert!(store.list_mailbox(label, 0, 10).unwrap().is_empty());

    let id = store.enqueue_add_label(inbox, 1, label, 0, 0).unwrap().unwrap();
    store.complete_action(id, None).unwrap();
    assert!(store.list_mailbox(label, 0, 10).unwrap().is_empty(), "the next sync of the label finds it");
}

#[test]
fn removing_a_label_drops_its_copy_and_can_be_undone() {
    let (_dir, store, inbox, label) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let added = store.enqueue_add_label(inbox, 1, label, 0, 0).unwrap().unwrap();
    assert!(
        matches!(store.enqueue_remove_label(label, 1, 0, 0), Err(StoreError::MovePending)),
        "not before the server confirmed the label"
    );
    store.complete_action(added, Some(42)).unwrap();

    let id = store.enqueue_remove_label(label, 1, 0, 0).unwrap();
    assert!(store.list_mailbox(label, 0, 10).unwrap().is_empty());
    assert_eq!(store.mailbox_copies(inbox).unwrap(), vec![(5, Flags::default())], "only the label goes");
    let due = store.due_actions(account, 0).unwrap();
    assert_eq!((due[0].id, due[0].mailbox, due[0].uid, due[0].kind), (id, label, 42, ActionKind::RemoveLabel));

    assert!(store.undo_action(id).unwrap());
    assert_eq!(store.mailbox_copies(label).unwrap(), vec![(42, Flags::default())]);

    let id = store.enqueue_remove_label(label, 1, 0, 0).unwrap();
    store.reject_action(id).unwrap();
    assert_eq!(store.mailbox_copies(label).unwrap(), vec![(42, Flags::default())]);
    assert!(matches!(store.enqueue_remove_label(inbox, 99, 0, 0), Err(StoreError::NotFound(_))));
}

#[test]
fn sent_label_changes_are_undone_by_queueing_the_opposite() {
    let (_dir, store, inbox, label) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let added = store.enqueue_add_label(inbox, 1, label, 0, 0).unwrap().unwrap();
    store.complete_action(added, Some(42)).unwrap();

    let removal = store.reverse_action(added, 0).unwrap().unwrap();
    assert!(store.list_mailbox(label, 0, 10).unwrap().is_empty(), "the label goes at once");
    let due = store.due_actions(account, 0).unwrap();
    assert_eq!((due[0].id, due[0].mailbox, due[0].uid, due[0].kind), (removal, label, 42, ActionKind::RemoveLabel));
    store.complete_action(removal, None).unwrap();

    // A sent removal is undone by labelling again from another copy of the message.
    let again = store.reverse_action(removal, 0).unwrap().unwrap();
    assert_eq!(store.list_mailbox(label, 0, 10).unwrap().len(), 1);
    let due = store.due_actions(account, 0).unwrap();
    assert_eq!((due[0].id, due[0].mailbox, due[0].uid, due[0].kind), (again, inbox, 5, ActionKind::AddLabel { label }));

    // Without a known copy in the label there is nothing to remove yet.
    store.complete_action(again, None).unwrap();
    assert_eq!(store.reverse_action(again, 0).unwrap(), None);
}

#[test]
fn bad_label_targets_are_refused() {
    let (_dir, store, inbox, label) = fixture();
    assert!(matches!(store.enqueue_add_label(inbox, 1, inbox, 0, 0), Err(StoreError::NotFound(_))));
    assert!(matches!(store.enqueue_add_label(label, 1, inbox, 0, 0), Err(StoreError::NotFound(_))));
    let other = store.add_account("other@example.com", "Other").unwrap();
    let foreign = store.upsert_mailbox(other, "INBOX", None).unwrap();
    assert!(matches!(store.enqueue_add_label(inbox, 1, foreign, 0, 0), Err(StoreError::NotFound(_))));
}

#[test]
fn a_copy_in_another_mailbox_is_found_all_mail_first() {
    let (_dir, store, inbox, label) = fixture();
    let account = store.accounts().unwrap()[0].id;
    assert_eq!(store.copy_elsewhere(1, inbox).unwrap(), None, "only in the inbox");
    assert_eq!(store.copy_elsewhere(1, label).unwrap(), Some((inbox, 5)));
    let all = store.upsert_mailbox(account, "[Gmail]/All Mail", Some(MailboxRole::All)).unwrap();
    store.link_copy(&Location { mailbox: all, uid: 90, flags: Flags::default(), modseq: None }, 1).unwrap();
    assert_eq!(store.copy_elsewhere(1, label).unwrap(), Some((all, 90)), "All Mail before the inbox");
    // A placeholder of a pending label is not a copy the server knows.
    store.enqueue_add_label(inbox, 1, label, 0, 0).unwrap().unwrap();
    assert_eq!(store.copy_elsewhere(1, all).unwrap(), Some((inbox, 5)));
}

#[test]
fn resetting_a_renumbered_mailbox_drops_the_actions_on_its_old_uids() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let parsed =
        ParsedMessage { message_id: "b@x".into(), subject: "Kept".into(), date: Some(200), ..Default::default() };
    store
        .ingest(&Location { mailbox: archive, uid: 9, flags: Flags::default(), modseq: None }, b"other", &parsed)
        .unwrap();
    // From the inbox: a flag change and a move to the archive. Into the inbox: a move from the archive.
    store.enqueue_set_flags(inbox, 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap();
    store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    let inward = store.enqueue_move(archive, 2, inbox, 0, 0).unwrap();
    assert_eq!(store.list_mailbox(archive, 0, 10).unwrap().len(), 1, "the moved-in placeholder");

    store.reset_mailbox(inbox).unwrap();
    let due = store.due_actions(account, 0).unwrap();
    assert_eq!(due.iter().map(|a| a.id).collect::<Vec<_>>(), vec![inward], "only the action on another mailbox's UID");
    assert!(store.pending_uids(inbox).unwrap().is_empty());
    assert!(store.list_mailbox(archive, 0, 10).unwrap().is_empty(), "no placeholder is left behind");
    let left: Vec<String> = store.list_mailbox(inbox, 0, 10).unwrap().into_iter().map(|m| m.subject).collect();
    assert_eq!(left, vec!["Kept"], "the old copies are gone until the next sync; the queued move's placeholder stays");
}

#[test]
fn an_action_carries_the_uidvalidity_its_uid_belongs_to() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    // Queued while the inbox has no UIDVALIDITY: none recorded, none known.
    let unknown = store.enqueue_set_flags(inbox, 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap();
    store.begin_mailbox_generation(inbox, 7, true).unwrap();
    let moved = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    let due = store.due_actions(account, 0).unwrap();
    assert_eq!(due.iter().map(|a| (a.id, a.uidvalidity)).collect::<Vec<_>>(), [(unknown, None), (moved, Some(7))]);

    let target = |index: usize| match store.action_to_send(&due[index]).unwrap() {
        ToSend::Ready(target) => target,
        other => panic!("{other:?}"),
    };
    // One recorded without a UIDVALIDITY is checked against the one stored since.
    assert_eq!((target(0).mailbox, target(0).uid, target(0).uidvalidity), (inbox, 5, Some(7)));
    assert_eq!((target(1).uidvalidity, target(1).other_name.as_deref()), (Some(7), Some("Archive")));

    // Another numbering is stored after a reset: the action recorded under 7
    // is gone with its copies, and is no longer one to send.
    store.reset_mailbox(inbox).unwrap();
    store.begin_mailbox_generation(inbox, 8, false).unwrap();
    assert_eq!(store.action_to_send(&due[1]).unwrap(), ToSend::NotQueued);
}

#[test]
fn a_removed_label_is_sent_through_another_copy_with_that_mailboxs_uidvalidity() {
    let (_dir, store, inbox, label) = fixture();
    let account = store.accounts().unwrap()[0].id;
    assert!(store.begin_mailbox_generation(inbox, 3, true).unwrap());
    store.link_copy(&Location { mailbox: label, uid: 40, flags: Flags::default(), modseq: None }, 1).unwrap();
    let removed = store.enqueue_remove_label(label, 1, 0, 0).unwrap();
    let due = store.due_actions(account, 0).unwrap();
    assert_eq!(due[0].id, removed);
    let ToSend::Ready(target) = store.action_to_send(&due[0]).unwrap() else { panic!("not ready") };
    assert_eq!(
        (target.mailbox, target.mailbox_name.as_str(), target.uid, target.uidvalidity, target.other_name.as_deref()),
        (inbox, "INBOX", 5, Some(3), Some("Archive"))
    );
    store.remove_copy(inbox, 5).unwrap();
    assert_eq!(store.action_to_send(&due[0]).unwrap(), ToSend::NoOtherCopy);
}

#[test]
fn a_copyuid_is_recorded_only_under_the_destinations_stored_uidvalidity() {
    let (_dir, store, inbox, archive) = fixture();
    store.begin_mailbox_generation(archive, 4, false).unwrap();
    let first = store.enqueue_move(inbox, 1, archive, 0, 0).unwrap();
    assert_eq!(store.complete_copied_action(first, 5, 77).unwrap(), None, "COPYUID of another numbering");
    assert!(store.mailbox_copies(archive).unwrap().is_empty(), "the placeholder goes; the next sync finds the copy");

    // Back into the inbox, which has no UIDVALIDITY and no server copy now:
    // the one COPYUID names is recorded with the UID.
    let parsed = ParsedMessage { message_id: "b@x".into(), subject: "B".into(), ..Default::default() };
    store.ingest(&Location { mailbox: archive, uid: 9, flags: Flags::default(), modseq: None }, b"b", &parsed).unwrap();
    let back = store.enqueue_move(archive, 2, inbox, 0, 0).unwrap();
    assert_eq!(store.complete_copied_action(back, 6, 12).unwrap(), Some(12));
    assert_eq!(store.mailbox(inbox).unwrap().uidvalidity, Some(6));
    assert_eq!(store.mailbox_copies(inbox).unwrap().iter().map(|c| c.0).collect::<Vec<_>>(), [12]);
    assert!(matches!(store.complete_copied_action(back, 6, 12), Err(StoreError::NotFound(_))), "done already");
}
