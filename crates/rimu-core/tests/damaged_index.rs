//! A keyword index that was damaged, or emptied and not filled again, is
//! rebuilt from the store when the core opens.

use std::path::Path;

use rimu_core::Core;
use rimu_store::{Flags, Location, MailboxRole};

/// Open a core, index what waits and count the messages a search finds.
fn searchable(dir: &Path) -> usize {
    let core = Core::open(dir).unwrap();
    while core.index_pending(2).unwrap() > 0 {}
    core.search("parcel", 10, 0).unwrap().rows.len()
}

/// A core's directory with three indexed messages, closed.
fn stored() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    for uid in 1..=3 {
        let raw = format!("Message-ID: <{uid}@x>\r\nFrom: anna@example.com\r\nSubject: parcel\r\n\r\nNumber {uid}\r\n");
        core.ingest(&Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None }, raw.as_bytes()).unwrap();
    }
    drop(core);
    assert_eq!(searchable(dir.path()), 3);
    dir
}

/// The core opens over a damaged index and every message is found again.
#[test]
fn every_message_is_indexed_again_after_damage() {
    let dir = stored();
    std::fs::write(dir.path().join("index").join("meta.json"), b"garbage").unwrap();
    assert_eq!(searchable(dir.path()), 3);
}

/// An index that was emptied by a start that ended before the messages were
/// queued again is noticed by the next one.
#[test]
fn an_index_left_empty_is_filled_by_the_next_start() {
    let dir = stored();
    std::fs::write(dir.path().join("index").join("meta.json"), b"garbage").unwrap();
    drop(rimu_search::SearchIndex::open(&dir.path().join("index")).unwrap());
    assert_eq!(searchable(dir.path()), 3);
}
