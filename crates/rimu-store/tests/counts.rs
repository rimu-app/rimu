//! The sidebar's counters follow every change to the stored copies.
//!
//! After each step the counters are compared with a full recount
//! ([`Store::recount_counts`] returns how many counter rows it had to fix).

use rimu_model::ParsedMessage;
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole, Store};

/// Build a parsed message with the given Message-ID.
fn parsed(message_id: &str) -> ParsedMessage {
    ParsedMessage { message_id: message_id.to_string(), date: Some(100), ..Default::default() }
}

/// Build a location with the given flags.
fn at(mailbox: MailboxId, uid: u32, flags: Flags) -> Location {
    Location { mailbox, uid, flags, modseq: None }
}

/// A store with one Gmail-like account.
struct Fixture {
    /// Keeps the store's directory alive.
    dir: tempfile::TempDir,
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
    /// A label without a role.
    label: MailboxId,
}

/// Open a store with one account and an inbox, All Mail, Trash and a label.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let all = store.upsert_mailbox(account, "[Gmail]/All Mail", Some(MailboxRole::All)).unwrap();
    let trash = store.upsert_mailbox(account, "[Gmail]/Trash", Some(MailboxRole::Trash)).unwrap();
    let label = store.upsert_mailbox(account, "Receipts", None).unwrap();
    Fixture { dir, store, account, inbox, all, trash, label }
}

/// Assert that a full recount finds nothing to repair.
fn assert_in_step(store: &Store, step: &str) {
    assert_eq!(store.recount_counts().unwrap(), 0, "counters drifted after: {step}");
}

/// The counts of the inbox, starred, archive and trash smart mailboxes.
fn smart(store: &Store) -> [(u32, u32); 4] {
    [
        store.role_counts(&[MailboxRole::Inbox]).unwrap(),
        store.flagged_counts(Flags::FLAGGED).unwrap(),
        store.role_counts(&[MailboxRole::Archive, MailboxRole::All]).unwrap(),
        store.role_counts(&[MailboxRole::Trash]).unwrap(),
    ]
}

#[test]
fn a_message_with_several_copies_is_counted_once() {
    let f = fixture();
    let starred = Flags::FLAGGED;
    let a = f.store.ingest(&at(f.inbox, 1, starred), b"a", &parsed("a@x")).unwrap();
    f.store.ingest(&at(f.all, 1, starred.with(Flags::SEEN)), b"a", &parsed("a@x")).unwrap();
    f.store.link_copy(&at(f.label, 1, starred), a.doc_id).unwrap();
    f.store.ingest(&at(f.all, 2, Flags::SEEN), b"b", &parsed("b@x")).unwrap();
    assert_in_step(&f.store, "ingest");

    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (1, 1));
    assert_eq!(f.store.mailbox_counts(f.all).unwrap(), (2, 0));
    assert_eq!(f.store.mailbox_counts(f.trash).unwrap(), (0, 0));
    // Starred: one message, unread because one of its starred copies is.
    assert_eq!(smart(&f.store), [(1, 1), (1, 1), (2, 0), (0, 0)]);
}

#[test]
fn flags_changes_and_removals_are_followed() {
    let f = fixture();
    let a = f.store.ingest(&at(f.inbox, 1, Flags::default()), b"a", &parsed("a@x")).unwrap();
    f.store.ingest(&at(f.all, 1, Flags::default()), b"a", &parsed("a@x")).unwrap();
    assert_eq!(smart(&f.store), [(1, 1), (0, 0), (1, 1), (0, 0)]);

    f.store.set_flags(f.inbox, 1, Flags::SEEN.with(Flags::FLAGGED), Some(5)).unwrap();
    assert_in_step(&f.store, "set_flags");
    assert_eq!(smart(&f.store), [(1, 0), (1, 0), (1, 1), (0, 0)]);

    // The same flags again change nothing.
    f.store.set_flags(f.inbox, 1, Flags::SEEN.with(Flags::FLAGGED), Some(6)).unwrap();
    assert_in_step(&f.store, "set_flags unchanged");

    // A copy seen again by a sync is an update of the same row.
    f.store.ingest(&at(f.inbox, 1, Flags::default()), b"a", &parsed("a@x")).unwrap();
    assert_in_step(&f.store, "ingest again");
    assert_eq!(smart(&f.store), [(1, 1), (0, 0), (1, 1), (0, 0)]);

    assert_eq!(f.store.remove_copy(f.inbox, 1).unwrap(), Some(a.doc_id));
    assert_in_step(&f.store, "remove_copy");
    assert_eq!(smart(&f.store), [(0, 0), (0, 0), (1, 1), (0, 0)]);
    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (0, 0));

    f.store.remove_copy(f.all, 1).unwrap();
    f.store.purge_orphans(f.account).unwrap();
    assert_in_step(&f.store, "purge_orphans");
    assert_eq!(smart(&f.store), [(0, 0); 4]);
}

#[test]
fn local_actions_are_followed() {
    let f = fixture();
    let a = f.store.ingest(&at(f.inbox, 1, Flags::default()), b"a", &parsed("a@x")).unwrap();
    let b = f.store.ingest(&at(f.inbox, 2, Flags::default()), b"b", &parsed("b@x")).unwrap();

    let read = f.store.enqueue_set_flags(f.inbox, a.doc_id, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap();
    assert_in_step(&f.store, "enqueue_set_flags");
    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (2, 1));
    assert!(f.store.undo_action(read).unwrap());
    assert_in_step(&f.store, "undo flags");
    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (2, 2));

    // A move puts a placeholder copy in the destination at once.
    let moved = f.store.enqueue_move(f.inbox, b.doc_id, f.trash, 0, 0).unwrap();
    assert_in_step(&f.store, "enqueue_move");
    assert_eq!(smart(&f.store), [(1, 1), (0, 0), (0, 0), (1, 1)]);
    assert!(f.store.undo_action(moved).unwrap());
    assert_in_step(&f.store, "undo move");
    assert_eq!(smart(&f.store), [(2, 2), (0, 0), (0, 0), (0, 0)]);

    let moved = f.store.enqueue_move(f.inbox, b.doc_id, f.trash, 0, 0).unwrap();
    f.store.complete_action(moved, Some(40)).unwrap();
    assert_in_step(&f.store, "complete move");
    assert_eq!(smart(&f.store), [(1, 1), (0, 0), (0, 0), (1, 1)]);
    let back = f.store.reverse_action(moved, 0).unwrap();
    assert_in_step(&f.store, "reverse move");
    assert!(back.is_some());
    assert_eq!(smart(&f.store), [(2, 2), (0, 0), (0, 0), (0, 0)]);

    let moved = f.store.enqueue_move(f.inbox, a.doc_id, f.trash, 0, 0).unwrap();
    f.store.reject_action(moved).unwrap();
    assert_in_step(&f.store, "reject move");
}

#[test]
fn a_copy_put_back_over_one_a_sync_stored_meanwhile_is_counted_once() {
    let f = fixture();
    let a = f.store.ingest(&at(f.inbox, 1, Flags::default()), b"a", &parsed("a@x")).unwrap();
    let moved = f.store.enqueue_move(f.inbox, a.doc_id, f.trash, 0, 60).unwrap();
    // A sync still finds the message in the inbox and stores it again, read.
    f.store.ingest(&at(f.inbox, 1, Flags::SEEN), b"a", &parsed("a@x")).unwrap();
    // Undo puts the old copy back in place of that row (INSERT OR REPLACE).
    assert!(f.store.undo_action(moved).unwrap());
    assert_in_step(&f.store, "undo over a stored copy");
    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (1, 1));
    assert_eq!(smart(&f.store), [(1, 1), (0, 0), (0, 0), (0, 0)]);
}

#[test]
fn starred_leaves_out_trash_and_follows_a_role_change() {
    let f = fixture();
    let starred = Flags::FLAGGED.with(Flags::SEEN);
    f.store.ingest(&at(f.trash, 1, starred), b"a", &parsed("a@x")).unwrap();
    f.store.ingest(&at(f.label, 1, starred), b"b", &parsed("b@x")).unwrap();
    assert_eq!(smart(&f.store), [(0, 0), (1, 0), (0, 0), (1, 0)]);

    // The label turns out to be the account's Junk; Trash loses its role.
    f.store.upsert_mailbox(f.account, "Receipts", Some(MailboxRole::Junk)).unwrap();
    f.store.upsert_mailbox(f.account, "[Gmail]/Trash", None).unwrap();
    assert_in_step(&f.store, "role change");
    assert_eq!(smart(&f.store), [(0, 0), (1, 0), (0, 0), (0, 0)]);
    assert_eq!(f.store.role_counts(&[MailboxRole::Junk]).unwrap(), (1, 0));
}

#[test]
fn resetting_a_mailbox_and_removing_an_account_empty_the_counters() {
    let f = fixture();
    let other = f.store.add_account("other@example.com", "Other").unwrap();
    let other_inbox = f.store.upsert_mailbox(other, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    f.store.ingest(&at(other_inbox, 1, Flags::default()), b"o", &parsed("o@x")).unwrap();
    for uid in 1..=3 {
        let raw = format!("m{uid}");
        f.store.ingest(&at(f.inbox, uid, Flags::default()), raw.as_bytes(), &parsed(&format!("{uid}@x"))).unwrap();
        f.store.ingest(&at(f.all, uid, Flags::FLAGGED), raw.as_bytes(), &parsed(&format!("{uid}@x"))).unwrap();
    }
    assert_eq!(smart(&f.store), [(4, 4), (3, 3), (3, 3), (0, 0)]);

    assert_eq!(f.store.reset_mailbox(f.inbox).unwrap(), 3);
    assert_in_step(&f.store, "reset_mailbox");
    assert_eq!(smart(&f.store), [(1, 1), (3, 3), (3, 3), (0, 0)]);

    f.store.remove_account(f.account).unwrap();
    assert_in_step(&f.store, "remove_account");
    assert_eq!(smart(&f.store), [(1, 1), (0, 0), (0, 0), (0, 0)]);
    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (0, 0), "a mailbox that is gone counts nothing");
}

#[test]
fn a_recount_repairs_counters_changed_behind_the_triggers() {
    let f = fixture();
    f.store.ingest(&at(f.inbox, 1, Flags::default()), b"a", &parsed("a@x")).unwrap();
    f.store.ingest(&at(f.inbox, 2, Flags::SEEN), b"b", &parsed("b@x")).unwrap();
    let conn = rusqlite::Connection::open(f.dir.path().join("rimu.db")).unwrap();
    conn.execute_batch(
        "UPDATE mailbox_count SET total = 40, unread = 7;
         UPDATE smart_member SET unread_copies = 0;
         DELETE FROM smart_member WHERE message_id = 2;
         UPDATE smart_count SET total = 99;",
    )
    .unwrap();
    drop(conn);
    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (40, 7));

    assert!(f.store.recount_counts().unwrap() > 0);
    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (2, 1));
    assert_eq!(smart(&f.store), [(2, 1), (0, 0), (0, 0), (0, 0)]);
    assert_eq!(f.store.recount_counts().unwrap(), 0);
}

#[test]
fn every_role_has_a_counter() {
    let f = fixture();
    let conn = rusqlite::Connection::open(f.dir.path().join("rimu.db")).unwrap();
    conn.execute_batch("DELETE FROM smart_count").unwrap();
    drop(conn);
    // A recount also brings back counter rows that are missing altogether.
    f.store.ingest(&at(f.inbox, 1, Flags::default()), b"a", &parsed("a@x")).unwrap();
    f.store.recount_counts().unwrap();
    let conn = rusqlite::Connection::open(f.dir.path().join("rimu.db")).unwrap();
    let kinds: u32 = conn.query_row("SELECT count(*) FROM smart_count", [], |row| row.get(0)).unwrap();
    assert_eq!(kinds, 7, "one counter per smart mailbox");
    let roles = [
        MailboxRole::Inbox,
        MailboxRole::Sent,
        MailboxRole::Drafts,
        MailboxRole::Trash,
        MailboxRole::Junk,
        MailboxRole::Archive,
        MailboxRole::All,
    ];
    for role in roles {
        let ruled: u32 = conn
            .query_row("SELECT count(*) FROM smart_rule WHERE role = ?1", [role.as_str()], |row| row.get(0))
            .unwrap();
        assert_eq!(ruled, 1, "{role:?} belongs to one counted kind");
    }
}
