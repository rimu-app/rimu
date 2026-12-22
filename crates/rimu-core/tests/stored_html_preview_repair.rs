//! Mail stored while an HTML document in the plain-text part was listed as
//! text: after the upgrade the list, search and the system's search must
//! show it without the tags, and no other row may change.

use std::path::Path;

use rimu_core::Core;
use rimu_model::DocId;
use rimu_store::{AccountId, ContentHash, Flags, Location, MailboxId, MailboxRole};
use rusqlite::{params, Connection};

const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");
const PGP_ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted.eml");

/// The account every store here belongs to.
const ACCOUNT: &str = "reader@rimu.example";

/// The setting that records that the repair ran.
const REPAIR_SETTING: &str = "stored-html-preview-repair";

/// A message with an HTML document in its plain-text part.
const HTML_AS_TEXT: &[u8] = b"From: Router <router@example.org>\r\nSubject: Event notification\r\n\
Content-Type: text/plain; charset=utf-8\r\n\r\n\
<html>A login event has been detected on your account.<br>Was it you?</html>\r\n";

/// The preview [`HTML_AS_TEXT`] was stored with before the fix.
const OLD_PREVIEW: &str = "<html>A login event has been detected on your account.<br>Was it you?</html>";

/// The preview [`HTML_AS_TEXT`] has now.
const NEW_PREVIEW: &str = "A login event has been detected on your account. Was it you?";

/// An ordinary message.
const ORDINARY: &[u8] = b"From: Ivan <ivan@example.org>\r\nSubject: Lunch\r\n\r\nAt noon?\r\n";

/// Open a core on a new data directory with an account and its Inbox.
///
/// Input: the data directory. Returns the core, the account and the Inbox.
fn new_core(dir: &Path) -> (Core, AccountId, MailboxId) {
    let core = Core::open(dir).unwrap();
    let account = core.store().add_account(ACCOUNT, "Reader").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    (core, account, inbox)
}

/// Store a message in a mailbox the way sync does.
///
/// Inputs: the core, the mailbox, the UID to file it under and the raw
/// message. Returns the message's id.
fn ingest(core: &Core, mailbox: MailboxId, uid: u32, raw: &[u8]) -> DocId {
    core.ingest(&Location { mailbox, uid, flags: Flags::default(), modseq: None }, raw).unwrap().doc_id
}

/// Hand every waiting message to the keyword index and the system's search.
///
/// Input: the core. Returns nothing; afterwards nothing waits.
fn settle(core: &Core) {
    while core.index_pending(10).unwrap() > 0 {}
    core.mark_system_search_listed(&core.store().system_search_waiting(10).unwrap()).unwrap();
}

/// Give a stored message another preview behind the core's back.
///
/// Inputs: the data directory (no core has it open), the message and the
/// preview to write.
fn rewrite_preview(dir: &Path, doc: DocId, preview: &str) {
    let conn = Connection::open(dir.join("store").join("rimu.db")).unwrap();
    let changed = conn.execute("UPDATE message SET preview = ?2 WHERE id = ?1", params![doc as i64, preview]).unwrap();
    assert_eq!(changed, 1);
}

/// Forget that the repair ran, as in a store an older build wrote.
///
/// Input: the data directory (no core has it open).
fn forget_the_repair(dir: &Path) {
    let conn = Connection::open(dir.join("store").join("rimu.db")).unwrap();
    assert_eq!(conn.execute("DELETE FROM setting WHERE name = ?1", [REPAIR_SETTING]).unwrap(), 1);
}

/// The preview the list shows for a message.
///
/// Inputs: the core and the message. Returns the stored preview.
fn preview(core: &Core, doc: DocId) -> String {
    core.store().summaries(&[doc]).unwrap().remove(0).preview
}

#[test]
fn an_old_preview_is_repaired_once_and_queued_for_both_indexes() {
    let dir = tempfile::tempdir().unwrap();
    let (core, _, inbox) = new_core(dir.path());
    let html = ingest(&core, inbox, 1, HTML_AS_TEXT);
    let ordinary = ingest(&core, inbox, 2, ORDINARY);
    assert_eq!(preview(&core, html), NEW_PREVIEW, "new mail is listed right");
    settle(&core);
    drop(core);
    rewrite_preview(dir.path(), html, OLD_PREVIEW);
    // An ordinary row is not looked at, whatever it says.
    rewrite_preview(dir.path(), ordinary, "An older preview");
    forget_the_repair(dir.path());

    let core = Core::open(dir.path()).unwrap();
    assert_eq!(preview(&core, html), NEW_PREVIEW);
    assert_eq!(preview(&core, ordinary), "An older preview");
    assert_eq!(core.store().unindexed(10).unwrap(), vec![html]);
    let waiting = core.system_search_batch(10).unwrap();
    assert_eq!(waiting.iter().map(|doc| doc.doc_id).collect::<Vec<_>>(), vec![html]);
    assert_eq!(waiting[0].preview, NEW_PREVIEW);
    assert!(!waiting[0].text.contains('<'), "{:?}", waiting[0].text);
    assert_eq!(core.store().setting(REPAIR_SETTING).unwrap().as_deref(), Some("1"));
    settle(&core);
    assert_eq!(core.search("login", 10, 0).unwrap().rows.len(), 1);
    drop(core);

    // The pass is recorded: the next start changes and queues nothing.
    rewrite_preview(dir.path(), html, OLD_PREVIEW);
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(preview(&core, html), OLD_PREVIEW);
    assert!(core.store().unindexed(10).unwrap().is_empty());
    assert!(core.store().system_search_waiting(10).unwrap().is_empty());
}

#[test]
fn a_message_that_cannot_be_read_does_not_stop_opening() {
    let dir = tempfile::tempdir().unwrap();
    let (core, _, inbox) = new_core(dir.path());
    let lost_raw = [b"X-Copy: 1\r\n", HTML_AS_TEXT].concat();
    let lost = ingest(&core, inbox, 1, &lost_raw);
    let html = ingest(&core, inbox, 2, HTML_AS_TEXT);
    drop(core);
    let hex = ContentHash::of(&lost_raw).to_hex();
    let folder = dir.path().join("store").join("messages").join(&hex[0..2]).join(&hex[2..4]);
    std::fs::remove_file(folder.join(format!("{hex}.eml.zst"))).unwrap();
    rewrite_preview(dir.path(), lost, OLD_PREVIEW);
    rewrite_preview(dir.path(), html, OLD_PREVIEW);
    forget_the_repair(dir.path());

    let core = Core::open(dir.path()).unwrap();
    assert_eq!(preview(&core, lost), OLD_PREVIEW);
    assert_eq!(preview(&core, html), NEW_PREVIEW, "the message after it is still repaired");
    assert_eq!(core.store().setting(REPAIR_SETTING).unwrap().as_deref(), Some("1"));
}

/// An encrypted message listed by its content keeps its row at the start,
/// when no key is loaded yet, and is put right once the keys are there.
#[test]
fn an_encrypted_message_waits_for_its_keys() {
    let dir = tempfile::tempdir().unwrap();
    let (core, account, inbox) = new_core(dir.path());
    assert!(core.set_pgp_secret_key(account, Some(READER_KEY)));
    core.set_search_encrypted_mail(true).unwrap();
    let doc = ingest(&core, inbox, 1, PGP_ENCRYPTED);
    let opened = preview(&core, doc);
    settle(&core);
    drop(core);
    rewrite_preview(dir.path(), doc, OLD_PREVIEW);
    forget_the_repair(dir.path());

    let core = Core::open(dir.path()).unwrap();
    assert_eq!(preview(&core, doc), OLD_PREVIEW);
    assert!(core.store().unindexed(10).unwrap().is_empty());
    assert!(core.set_pgp_secret_key(account, Some(READER_KEY)));
    assert_eq!(core.relist_encrypted_mail().unwrap(), 1);
    assert_eq!(preview(&core, doc), opened);
}
