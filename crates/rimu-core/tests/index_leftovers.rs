//! Removing an account while the search index cannot be written: the account
//! is gone all the same, and its search entries go once the index works.

#![cfg(unix)]

use std::os::unix::fs::PermissionsExt;
use std::path::Path;

use rimu_core::Core;
use rimu_embed::{Embedder, HashEmbedder, VectorStore};
use rimu_store::{AccountId, Flags, Location, MailboxRole};

/// Open the core with meaning search in a directory.
fn open(dir: &Path) -> Core {
    Core::open_with_embedder(dir, Box::new(HashEmbedder::new(64))).unwrap()
}

/// Allow or forbid new files in the directory of an index ("index" or "vectors").
fn set_writable(dir: &Path, index: &str, writable: bool) {
    let mode = if writable { 0o700 } else { 0o500 };
    std::fs::set_permissions(dir.join(index), std::fs::Permissions::from_mode(mode)).unwrap();
}

/// Add an account with two indexed and embedded messages with one subject.
fn add_account(core: &Core, email: &str, subject: &str) -> AccountId {
    let account = core.store().add_account(email, "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    for uid in 1..=2 {
        let raw = format!("Message-ID: <{uid}-{email}>\r\nFrom: a@x.org\r\nSubject: {subject}\r\n\r\nNumber {uid}\r\n");
        core.ingest(&Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None }, raw.as_bytes()).unwrap();
    }
    while core.index_pending(10).unwrap() > 0 {}
    core.embed_pending(None).unwrap();
    account
}

/// How many entries a search for a word counts, those without a message too.
fn entries(core: &Core, word: &str) -> usize {
    core.search(word, 10, 0).unwrap().total
}

/// The removal is reported as done, and asking again finds no account. The
/// entries go at the next indexing, in the same run or after a restart, and
/// the other account's stay.
#[test]
fn an_account_is_removed_when_the_index_cannot_be_written() {
    for restarts in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let mut core = open(dir.path());
        let gone = add_account(&core, "gone@example.com", "parcel");
        add_account(&core, "kept@example.com", "letter");
        assert_eq!(entries(&core, "subject:parcel"), 2);

        set_writable(dir.path(), "index", false);
        let removed = core.remove_account(gone);
        assert_eq!(removed.expect("the account is gone"), 2);
        assert!(core.store().account(gone).is_err());
        assert!(core.remove_account(gone).is_err(), "there is no such account any more");
        assert_eq!(entries(&core, "subject:parcel"), 2, "the index could not be written");
        assert_eq!(core.index_pending(10).unwrap(), 0, "still not writable: not an error");
        set_writable(dir.path(), "index", true);

        if restarts {
            drop(core);
            core = open(dir.path());
        }
        core.index_pending(10).unwrap();
        assert_eq!(entries(&core, "subject:parcel"), 0, "restarts: {restarts}");
        assert_eq!(entries(&core, "subject:letter"), 2);
        let found = core.search("parcel", 10, 0).unwrap().rows;
        assert!(found.iter().all(|row| row.summary.subject == "letter"), "only by meaning");
        drop(core);
        assert_eq!(entries(&open(dir.path()), "subject:parcel"), 0);
    }
}

/// How many messages have vectors on disk. No core may have the directory open.
fn vectors(dir: &Path) -> usize {
    let embedder = HashEmbedder::new(64);
    VectorStore::open(&dir.join("vectors"), embedder.model_id(), embedder.dim()).unwrap().len()
}

/// Without an embedder the vectors of a removed account cannot be deleted,
/// whether that core removes the account or only repairs the keyword index:
/// they go once a core with the embedder indexes, and the other account's stay.
#[test]
fn vectors_wait_for_a_core_that_can_open_them() {
    for removes_without_embedder in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let core = open(dir.path());
        let gone = add_account(&core, "gone@example.com", "parcel");
        add_account(&core, "kept@example.com", "letter");
        if !removes_without_embedder {
            set_writable(dir.path(), "index", false);
            core.remove_account(gone).unwrap();
            set_writable(dir.path(), "index", true);
        }
        drop(core);
        assert_eq!(vectors(dir.path()), 4);

        for _ in 0..2 {
            let core = Core::open(dir.path()).unwrap();
            if removes_without_embedder && core.store().account(gone).is_ok() {
                core.remove_account(gone).unwrap();
            }
            core.index_pending(10).unwrap();
            assert_eq!(entries(&core, "subject:parcel"), 0);
            drop(core);
            assert_eq!(vectors(dir.path()), 4, "out of reach");
        }

        let core = open(dir.path());
        core.index_pending(10).unwrap();
        assert_eq!(entries(&core, "subject:letter"), 2);
        drop(core);
        assert_eq!(vectors(dir.path()), 2, "removes without an embedder: {removes_without_embedder}");
    }
}

/// The vectors are removed in memory but cannot be written: the next indexing
/// in the same run writes that, though nothing is left to compare by then.
#[test]
fn vectors_that_could_not_be_written_are_written_later() {
    let dir = tempfile::tempdir().unwrap();
    let core = open(dir.path());
    let gone = add_account(&core, "gone@example.com", "parcel");
    add_account(&core, "kept@example.com", "letter");
    set_writable(dir.path(), "vectors", false);
    assert_eq!(core.remove_account(gone).unwrap(), 2);
    core.index_pending(10).unwrap();
    assert_eq!(core.store().setting("index-leftovers").unwrap().as_deref(), Some("1"), "still not writable");
    set_writable(dir.path(), "vectors", true);
    core.index_pending(10).unwrap();
    assert_eq!(core.store().setting("index-leftovers").unwrap().as_deref(), Some("0"));
    drop(core);
    assert_eq!(vectors(dir.path()), 2);
}

/// Refuse to store the note, or allow it again.
fn set_note_refused(dir: &Path, refused: bool) {
    let db = rusqlite::Connection::open(dir.join("store").join("rimu.db")).unwrap();
    db.execute_batch(if refused {
        "CREATE TRIGGER no_note BEFORE INSERT ON setting WHEN NEW.name = 'index-leftovers'
         BEGIN SELECT RAISE(ABORT, 'refused'); END;"
    } else {
        "DROP TRIGGER no_note;"
    })
    .unwrap();
}

/// A note that could not be stored is stored on the next occasion: the next
/// indexing, or the next removal, which needs the same note.
#[test]
fn a_note_that_could_not_be_stored_is_stored_later() {
    for indexes in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let core = open(dir.path());
        let first = add_account(&core, "first@example.com", "parcel");
        let second = add_account(&core, "second@example.com", "invoice");
        add_account(&core, "kept@example.com", "letter");
        drop(core);

        let core = Core::open(dir.path()).unwrap();
        set_note_refused(dir.path(), true);
        core.remove_account(first).unwrap();
        core.index_pending(10).unwrap();
        assert_eq!(core.store().setting("index-leftovers").unwrap(), None);
        set_note_refused(dir.path(), false);
        if indexes {
            core.index_pending(10).unwrap();
        } else {
            core.remove_account(second).unwrap();
        }
        assert_eq!(core.store().setting("index-leftovers").unwrap().as_deref(), Some("vectors"));
        drop(core);

        let core = open(dir.path());
        core.index_pending(10).unwrap();
        assert_eq!(core.store().setting("index-leftovers").unwrap().as_deref(), Some("0"));
        drop(core);
        assert_eq!(vectors(dir.path()), if indexes { 4 } else { 2 });
    }
}
