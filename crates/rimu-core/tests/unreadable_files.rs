//! Message files that are missing or damaged do not stop the rest of the
//! mail from being indexed, listed for the system's search or opened.

use std::path::{Path, PathBuf};

use rimu_core::Core;
use rimu_store::{
    Arrival, ContentHash, Flags, Location, MailboxId, MailboxRole, MatchMode, RuleAction, RuleCondition, RuleDraft,
    RuleField, RuleTest,
};

/// A plain message with its number as subject word and body.
fn raw(n: u32) -> Vec<u8> {
    format!("Message-ID: <{n}@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: parcel number{n}\r\n\r\nbody{n}\r\n")
        .into_bytes()
}

/// Store message `n` in the mailbox under that UID, as sync does.
fn download(core: &Core, inbox: MailboxId, n: u32) -> u64 {
    let location = Location { mailbox: inbox, uid: n, flags: Flags::default(), modseq: None };
    core.ingest(&location, &raw(n)).unwrap().doc_id
}

/// A core whose Inbox holds the messages 1 to `count`, none indexed yet.
fn core_with(dir: &Path, count: u32) -> (Core, MailboxId) {
    let core = Core::open(dir).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    for n in 1..=count {
        download(&core, inbox, n);
    }
    (core, inbox)
}

/// Where the file of message `n` lies in a data directory.
fn file_of(dir: &Path, n: u32) -> PathBuf {
    let hex = ContentHash::of(&raw(n)).to_hex();
    dir.join("store").join("messages").join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml.zst"))
}

/// Run the index queue in small batches until nothing is left. Returns the
/// number of batches; fails when the queue does not come to an end.
fn index(core: &Core) -> usize {
    let mut batches = 0;
    while core.index_pending(2).unwrap() > 0 {
        batches += 1;
        assert!(batches < 20, "the queue does not spin");
    }
    batches
}

/// How many messages a search finds.
fn hits(core: &Core, query: &str) -> usize {
    core.search(query, 20, 0).unwrap().rows.len()
}

/// A missing file at the head of the queue and a damaged one inside it are
/// passed over; everything else is indexed, and the queue then rests. Once
/// downloaded again they are indexed too, as the same messages.
#[test]
fn unreadable_files_do_not_hold_up_the_index() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = core_with(dir.path(), 7);
    std::fs::remove_file(file_of(dir.path(), 1)).unwrap();
    std::fs::write(file_of(dir.path(), 4), b"damaged").unwrap();

    index(&core);
    assert_eq!(hits(&core, "parcel"), 5);
    assert_eq!(core.store().message_counts().unwrap(), (7, 2), "the two still wait");
    assert_eq!(core.index_pending(2).unwrap(), 0, "and are not tried again and again");
    let mut again = core.store().copies_to_download_again(inbox).unwrap();
    again.sort_unstable();
    assert_eq!(again, [1, 4]);

    let ids = [download(&core, inbox, 1), download(&core, inbox, 4)];
    assert_eq!(ids, [1, 4], "the same messages as before");
    index(&core);
    assert_eq!(hits(&core, "parcel"), 7);
    assert_eq!(core.store().message_counts().unwrap(), (7, 0));
}

/// Trouble with the message directory as a whole is reported, and the queue
/// is as it was once that is over.
#[test]
fn a_failure_that_is_not_one_files_still_surfaces() {
    let dir = tempfile::tempdir().unwrap();
    let (core, _) = core_with(dir.path(), 3);
    let messages = dir.path().join("store").join("messages");
    std::fs::rename(&messages, dir.path().join("away")).unwrap();
    assert!(core.index_pending(10).is_err());
    std::fs::rename(dir.path().join("away"), &messages).unwrap();
    index(&core);
    assert_eq!(hits(&core, "parcel"), 3);
}

/// The feed for the system's search lists a message without a file by what
/// the store knows, and goes on.
#[test]
fn unreadable_files_do_not_hold_up_the_systems_search() {
    let dir = tempfile::tempdir().unwrap();
    let (core, _) = core_with(dir.path(), 3);
    std::fs::remove_file(file_of(dir.path(), 2)).unwrap();
    let docs = core.system_search_batch(10).unwrap();
    assert_eq!(docs.len(), 3);
    core.mark_system_search_listed(&docs.iter().map(|doc| doc.doc_id).collect::<Vec<_>>()).unwrap();
    assert!(core.system_search_batch(10).unwrap().is_empty());
}

/// The people of stored mail are counted without the message whose file is
/// gone, which is tried again the next time.
#[test]
fn people_are_counted_without_an_unreadable_file() {
    let dir = tempfile::tempdir().unwrap();
    drop(core_with(dir.path(), 2));
    std::fs::remove_file(file_of(dir.path(), 1)).unwrap();
    let db = rusqlite::Connection::open(dir.path().join("store").join("rimu.db")).unwrap();
    db.execute("DELETE FROM address", []).unwrap();
    db.execute("UPDATE message SET counted = 0", []).unwrap();
    drop(db);
    let core = Core::open(dir.path()).unwrap();
    let first = core.count_people_step(0, 1).unwrap().unwrap();
    let second = core.count_people_step(first, 1).unwrap().unwrap();
    assert_eq!(core.count_people_step(second, 1).unwrap(), None);
    let anna = core.suggest_recipients("anna", 5).unwrap();
    assert_eq!((anna.len(), anna[0].received), (1, 1));
    assert_eq!(core.store().uncounted_messages(0, 10).unwrap(), vec![first]);
}

/// New mail whose file a rule needs and cannot read does not hold up the
/// rules for the mail after it. It goes on waiting, and the rules run on it
/// once it was downloaded again.
#[test]
fn unreadable_files_do_not_hold_up_the_rules() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = core_with(dir.path(), 0);
    let account = core.store().mailbox(inbox).unwrap().account;
    core.create_rule(&RuleDraft {
        account,
        name: "Star parcels".into(),
        enabled: true,
        mode: MatchMode::All,
        conditions: vec![RuleCondition { field: RuleField::Body, test: RuleTest::Contains, text: "body".into() }],
        actions: vec![RuleAction::Star],
    })
    .unwrap();
    for n in 1..=2 {
        let location = Location { mailbox: inbox, uid: n, flags: Flags::default(), modseq: None };
        core.ingest_as(&location, &raw(n), Arrival::New).unwrap();
    }
    std::fs::remove_file(file_of(dir.path(), 1)).unwrap();

    assert_eq!(core.run_pending_rules(account).unwrap().applied(), 1);
    assert_eq!(core.store().rules_pending(account).unwrap().len(), 1, "the first goes on waiting");
    assert_eq!(core.store().copies_to_download_again(inbox).unwrap(), [1]);
    download(&core, inbox, 1);
    assert_eq!(core.run_pending_rules(account).unwrap().applied(), 1);
    assert!(core.store().rules_pending(account).unwrap().is_empty());
}
