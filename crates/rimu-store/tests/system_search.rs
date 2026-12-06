//! Integration tests for the system search feed (Spotlight on macOS).

use rimu_model::ParsedMessage;
use rimu_store::{Flags, Location, MailboxId, MailboxRole, Store};

/// The mailboxes of the fixture.
struct Boxes {
    /// The inbox.
    inbox: MailboxId,
    /// The trash.
    trash: MailboxId,
    /// The junk folder.
    junk: MailboxId,
    /// The drafts folder.
    drafts: MailboxId,
}

/// Store one message.
///
/// Inputs: the store, where the copy sits, its UID, its Message-ID and its
/// date. Returns the message id.
fn add(store: &Store, mailbox: MailboxId, uid: u32, id: &str, date: i64) -> u64 {
    let parsed = ParsedMessage { message_id: id.into(), subject: id.into(), date: Some(date), ..Default::default() };
    let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
    store.ingest(&location, id.as_bytes(), &parsed).unwrap().doc_id
}

/// A store with an inbox, trash, junk and drafts, and no mail.
fn fixture() -> (tempfile::TempDir, Store, Boxes) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let boxes = Boxes {
        inbox: store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap(),
        trash: store.upsert_mailbox(account, "Trash", Some(MailboxRole::Trash)).unwrap(),
        junk: store.upsert_mailbox(account, "Junk", Some(MailboxRole::Junk)).unwrap(),
        drafts: store.upsert_mailbox(account, "Drafts", Some(MailboxRole::Drafts)).unwrap(),
    };
    (dir, store, boxes)
}

#[test]
fn waiting_lists_visible_mail_newest_first_until_marked() {
    let (_dir, store, boxes) = fixture();
    let old = add(&store, boxes.inbox, 1, "old@x", 100);
    let new = add(&store, boxes.inbox, 2, "new@x", 300);
    let mid = add(&store, boxes.inbox, 3, "mid@x", 200);
    add(&store, boxes.trash, 1, "trashed@x", 400);
    add(&store, boxes.junk, 1, "spam@x", 500);
    add(&store, boxes.drafts, 1, "draft@x", 600);

    assert_eq!(store.system_search_waiting(2).unwrap(), vec![new, mid]);
    store.mark_system_search_listed(&[new, mid]).unwrap();
    assert_eq!(store.system_search_waiting(10).unwrap(), vec![old]);
    store.mark_system_search_listed(&[old]).unwrap();
    assert!(store.system_search_waiting(10).unwrap().is_empty());
    assert!(store.system_search_removed(10).unwrap().is_empty());
}

#[test]
fn mail_moved_to_trash_is_withdrawn_and_comes_back_when_restored() {
    let (_dir, store, boxes) = fixture();
    let id = add(&store, boxes.inbox, 1, "a@x", 100);
    let other = add(&store, boxes.inbox, 2, "b@x", 200);
    store.mark_system_search_listed(&[id, other]).unwrap();

    // Moved to Trash: the inbox copy goes, a Trash copy appears.
    store.remove_copy(boxes.inbox, 1).unwrap();
    store.link_copy(&Location { mailbox: boxes.trash, uid: 9, flags: Flags::default(), modseq: None }, id).unwrap();
    assert_eq!(store.withdraw_hidden_from_system_search().unwrap(), 1);
    assert_eq!(store.system_search_removed(10).unwrap(), vec![id]);
    assert!(store.system_search_waiting(10).unwrap().is_empty(), "trashed mail does not wait");
    assert_eq!(store.withdraw_hidden_from_system_search().unwrap(), 0, "withdrawn once");

    store.forget_system_search_removed(&[id]).unwrap();
    assert!(store.system_search_removed(10).unwrap().is_empty());

    // Restored to the inbox: it waits again.
    store.remove_copy(boxes.trash, 9).unwrap();
    store.link_copy(&Location { mailbox: boxes.inbox, uid: 7, flags: Flags::default(), modseq: None }, id).unwrap();
    assert_eq!(store.system_search_waiting(10).unwrap(), vec![id]);
}

#[test]
fn purged_and_removed_mail_leaves_removal_notes_only_when_listed() {
    let (_dir, store, boxes) = fixture();
    let listed = add(&store, boxes.inbox, 1, "a@x", 100);
    let unlisted = add(&store, boxes.inbox, 2, "b@x", 200);
    let kept = add(&store, boxes.inbox, 3, "c@x", 300);
    store.mark_system_search_listed(&[listed, kept]).unwrap();

    store.remove_copy(boxes.inbox, 1).unwrap();
    store.remove_copy(boxes.inbox, 2).unwrap();
    let mut purged = store.purge_orphans(store.accounts().unwrap()[0].id).unwrap();
    purged.sort_unstable();
    assert_eq!(purged, vec![listed, unlisted]);
    assert_eq!(store.system_search_removed(10).unwrap(), vec![listed]);

    let account = store.accounts().unwrap()[0].id;
    store.remove_account(account).unwrap();
    assert_eq!(store.system_search_removed(10).unwrap(), vec![listed, kept]);
    assert_eq!(store.system_search_removed(1).unwrap(), vec![listed], "the limit holds");
}

#[test]
fn marking_a_message_deleted_meanwhile_leaves_a_removal_note() {
    let (_dir, store, boxes) = fixture();
    let id = add(&store, boxes.inbox, 1, "a@x", 100);
    store.remove_copy(boxes.inbox, 1).unwrap();
    store.purge_orphans(store.accounts().unwrap()[0].id).unwrap();
    assert!(store.system_search_removed(10).unwrap().is_empty());

    // The app had already handed it to the system index when it was purged.
    store.mark_system_search_listed(&[id]).unwrap();
    assert_eq!(store.system_search_removed(10).unwrap(), vec![id]);
}

#[test]
fn reset_queues_everything_again_and_keeps_the_token() {
    let (_dir, store, boxes) = fixture();
    assert_eq!(store.system_search_token().unwrap(), None);
    let a = add(&store, boxes.inbox, 1, "a@x", 100);
    let b = add(&store, boxes.inbox, 2, "b@x", 200);
    store.mark_system_search_listed(&[a, b]).unwrap();
    store.remove_copy(boxes.inbox, 1).unwrap();
    store.purge_orphans(store.accounts().unwrap()[0].id).unwrap();
    assert_eq!(store.system_search_removed(10).unwrap(), vec![a]);

    store.reset_system_search(Some("token-1")).unwrap();
    assert_eq!(store.system_search_token().unwrap().as_deref(), Some("token-1"));
    assert!(store.system_search_removed(10).unwrap().is_empty());
    assert_eq!(store.system_search_waiting(10).unwrap(), vec![b]);

    store.reset_system_search(None).unwrap();
    assert_eq!(store.system_search_token().unwrap(), None);
}
