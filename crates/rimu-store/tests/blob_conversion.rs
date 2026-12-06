//! The background conversion of plain message files racing a purge.

use std::path::{Path, PathBuf};

use rimu_model::ParsedMessage;
use rimu_store::{ContentHash, Flags, Location, MailboxRole, Store};

/// The plain (pre-compression) file a store in `dir` keeps for `raw`.
///
/// Inputs: the store directory and the raw bytes. Returns the path.
fn plain_path(dir: &Path, raw: &[u8]) -> PathBuf {
    let hex = ContentHash::of(raw).to_hex();
    dir.join("messages").join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml"))
}

/// The compressed file a store in `dir` keeps for `raw`.
///
/// Inputs: the store directory and the raw bytes. Returns the path.
fn compressed_path(dir: &Path, raw: &[u8]) -> PathBuf {
    plain_path(dir, raw).with_extension("eml.zst")
}

/// Turn a stored message's compressed file back into a plain one, as a
/// store written before compression has it.
///
/// Inputs: the store directory and the raw bytes.
fn make_plain(dir: &Path, raw: &[u8]) {
    std::fs::remove_file(compressed_path(dir, raw)).unwrap();
    std::fs::write(plain_path(dir, raw), raw).unwrap();
}

/// A message purged while the converter held its bytes leaves no file: the
/// converter publishes the compressed file and then finds, under the write
/// lock, that no row uses it any more. The steps are put in that order by
/// hand: the purge first, then the plain file the converter had already
/// read stands in for its bytes in memory. A message still stored is
/// converted and kept.
#[test]
fn a_conversion_that_raced_a_purge_leaves_no_file() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let at = |uid: u32| Location { mailbox: inbox, uid, flags: Flags::default(), modseq: None };
    let message = |id: &str| ParsedMessage { message_id: id.to_string(), ..Default::default() };
    let (kept, purged): (&[u8], &[u8]) = (b"Subject: kept\r\n\r\nstill here", b"Subject: gone\r\n\r\nprivate text");
    let kept_id = store.ingest(&at(1), kept, &message("kept@x")).unwrap().doc_id;
    store.ingest(&at(2), purged, &message("gone@x")).unwrap();
    make_plain(dir.path(), kept);
    make_plain(dir.path(), purged);

    // The converter read the purged message's plain file; then the purge ran.
    store.remove_copy(inbox, 2).unwrap();
    store.purge_orphans(account).unwrap();
    assert!(!plain_path(dir.path(), purged).exists(), "the purge deleted the plain file");
    std::fs::write(plain_path(dir.path(), purged), purged).unwrap();

    store.compress_stored_messages(10).unwrap();
    assert!(!compressed_path(dir.path(), purged).exists(), "no compressed copy of a purged message");
    assert!(!plain_path(dir.path(), purged).exists());
    assert!(compressed_path(dir.path(), kept).exists() && !plain_path(dir.path(), kept).exists());
    assert_eq!(store.raw_message(kept_id).unwrap(), kept);
}
