//! Mail stored while Rimu listed S/MIME mail wrapped in its signature with
//! the header fields found inside (schema 40): after the upgrade the list
//! row, the reader, search and the signature mark must all name the sender
//! of the message's own header, without downloading anything again.
//!
//! The old store is built by hand: the database from the first 40
//! migrations with the row the old code wrote, the raw file, and the
//! keyword index holding what the old code indexed.

use std::path::Path;

use rimu_core::{Core, SigningStatus};
use rimu_model::{DocId, ParsedMessage};
use rimu_store::{ContentHash, Flags, Location, MailboxId, MailboxRole};
use rusqlite::{params, Connection};

const PGP_AUTOCRYPT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-autocrypt.eml");
const SMIME_ROOT: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-ca.der");
const SMIME_OPAQUE: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-opaque.eml");
const SMIME_OPAQUE_INNER_FROM: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/smime-opaque-inner-from.eml");

/// Gmail's word that a message came from petrova.example.
const VOUCHED: &str =
    "Authentication-Results: mx.google.com;\r\n       dkim=pass header.i=@petrova.example;\r\n       \
     dmarc=pass (p=REJECT sp=REJECT dis=NONE) header.from=petrova.example\r\n";

/// The account every store here belongs to.
const ACCOUNT: &str = "reader@rimu.example";

/// The setting that records that the repair ran.
const REPAIR_SETTING: &str = "stored-sender-repair";

/// The setting that lists the messages whose check failed and is tried
/// again, as `id:failed retries` separated by commas.
const RETRY_SETTING: &str = "stored-sender-repair-retry";

/// How many later starts try a failed message again before giving it up.
const RETRY_STARTS: usize = 5;

/// The message as the code before the fix read it: the whole header of the
/// part inside the signature under the outer header.
///
/// Input: an opaque-signed S/MIME message. Returns the outer header
/// without its `Content-` fields followed by the complete inner entity,
/// which is what `with_body_entity` built at commit `379fe44`.
#[cfg(target_os = "macos")]
fn as_read_before_the_fix(raw: &[u8]) -> Vec<u8> {
    let Some(rimu_mime::SignedMessage::Opaque { cms }) = rimu_mime::signed_message(raw) else {
        panic!("not opaque-signed");
    };
    let entity = rimu_crypto::smime_content(&cms).unwrap();
    let mut out = Vec::new();
    let mut dropping = false;
    for line in std::str::from_utf8(raw).unwrap().split_inclusive('\n') {
        if line.trim_end_matches(['\r', '\n']).is_empty() {
            break;
        }
        if !line.starts_with([' ', '\t']) {
            dropping = line.to_ascii_lowercase().starts_with("content-");
        }
        if !dropping {
            out.extend_from_slice(line.as_bytes());
        }
    }
    out.extend_from_slice(&entity);
    out
}

/// Build a data directory as Rimu at schema 40 left it, holding one
/// message.
///
/// Inputs: the empty data directory, the raw message, and the message as
/// the old code parsed it (its row, its address book entry and its index
/// document are made from this). The message gets id 1 in the Inbox of
/// [`ACCOUNT`], a Gmail account, and counts as indexed.
#[cfg(target_os = "macos")]
fn schema_40_store(dir: &Path, raw: &[u8], parsed: &ParsedMessage) {
    let store = dir.join("store");
    std::fs::create_dir_all(&store).unwrap();
    let migrations = Path::new(env!("CARGO_MANIFEST_DIR")).join("../rimu-store/migrations");
    let mut scripts: Vec<_> = std::fs::read_dir(migrations).unwrap().map(|entry| entry.unwrap().path()).collect();
    scripts.sort();
    assert!(scripts[39].file_name().unwrap().to_str().unwrap().starts_with("0040_"));
    let conn = Connection::open(store.join("rimu.db")).unwrap();
    for script in &scripts[..40] {
        conn.execute_batch(&std::fs::read_to_string(script).unwrap()).unwrap();
    }
    conn.pragma_update(None, "user_version", 40).unwrap();
    conn.execute(
        "INSERT INTO account (id, email, display_name, imap_host, imap_port)
         VALUES (1, ?1, 'Reader', 'imap.gmail.com', 993)",
        [ACCOUNT],
    )
    .unwrap();
    conn.execute("INSERT INTO mailbox (id, account_id, name, role) VALUES (1, 1, 'INBOX', 'inbox')", []).unwrap();
    conn.execute("INSERT INTO thread (id, account_id) VALUES (1, 1)", []).unwrap();
    let hash = ContentHash::of(raw);
    let sender = parsed.from.first().unwrap();
    conn.execute(
        "INSERT INTO message (id, account_id, content_hash, message_id, thread_id, date, subject, from_name,
                              from_email, preview, size, has_attachments, has_html, indexed)
         VALUES (1, 1, ?1, ?2, 1, ?3, ?4, ?5, ?6, ?7, ?8, 0, ?9, 1)",
        params![
            &hash.0[..],
            parsed.message_id,
            parsed.date,
            parsed.subject,
            sender.name,
            sender.email,
            parsed.preview,
            raw.len() as i64,
            parsed.has_html
        ],
    )
    .unwrap();
    conn.execute("INSERT INTO thread_ref (account_id, ref, thread_id) VALUES (1, ?1, 1)", [&parsed.message_id])
        .unwrap();
    conn.execute("INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags) VALUES (1, 1, 1, 0)", []).unwrap();
    conn.execute(
        "INSERT INTO address (account_id, email, name, received, sent, last_seen) VALUES (1, ?1, ?2, 1, 0, 0)",
        params![sender.email.as_ref().unwrap().to_lowercase(), sender.name],
    )
    .unwrap();
    drop(conn);
    // The raw file, in the plain form (still read).
    let hex = hash.to_hex();
    let folder = store.join("messages").join(&hex[0..2]).join(&hex[2..4]);
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join(format!("{hex}.eml")), raw).unwrap();
    // The keyword index with the document the old code added.
    let index = rimu_search::SearchIndex::open(&dir.join("index")).unwrap();
    index.add(&parsed.to_index_doc(1, ACCOUNT)).unwrap();
    index.commit().unwrap();
}

/// Change the row of a stored message behind the core's back.
///
/// Inputs: the data directory (no core has it open), the message, and the
/// sender's name and address and the subject to write.
fn rewrite_row(dir: &Path, doc: DocId, name: &str, email: &str, subject: &str) {
    let conn = Connection::open(dir.join("store").join("rimu.db")).unwrap();
    let changed = conn
        .execute(
            "UPDATE message SET from_name = ?2, from_email = ?3, subject = ?4 WHERE id = ?1",
            params![doc as i64, name, email, subject],
        )
        .unwrap();
    assert_eq!(changed, 1);
}

/// Forget that the repair ran, as in a store an older build wrote.
///
/// Input: the data directory (no core has it open).
fn forget_the_repair(dir: &Path) {
    let conn = Connection::open(dir.join("store").join("rimu.db")).unwrap();
    conn.execute("DELETE FROM setting WHERE name = ?1", [REPAIR_SETTING]).unwrap();
}

/// Open a core on a new data directory with a Gmail account and its Inbox.
///
/// Input: the data directory. Returns the core and the Inbox.
fn new_core(dir: &Path) -> (Core, MailboxId) {
    let core = Core::open(dir).unwrap();
    let account = core.store().add_account(ACCOUNT, "Reader").unwrap();
    core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    (core, inbox)
}

/// Store a message in a mailbox the way sync does.
///
/// Inputs: the core, the mailbox, the UID to file it under and the raw
/// message. Returns the message's id.
fn ingest(core: &Core, mailbox: MailboxId, uid: u32, raw: &[u8]) -> DocId {
    core.ingest(&Location { mailbox, uid, flags: Flags::default(), modseq: None }, raw).unwrap().doc_id
}

/// The stored sender address and subject of a message.
///
/// Inputs: the core and the message. Returns the two as the list shows
/// them.
fn listed(core: &Core, doc: DocId) -> (Option<String>, String) {
    let summary = core.store().summaries(&[doc]).unwrap().remove(0);
    (summary.from_email, summary.subject)
}

/// How many messages a search finds.
///
/// Inputs: the core and the query. Returns the number of rows.
fn found(core: &Core, query: &str) -> usize {
    core.search(query, 10, 0).unwrap().rows.len()
}

#[cfg(target_os = "macos")]
#[test]
fn a_schema_40_store_is_repaired_at_the_upgrade_and_only_once() {
    let dir = tempfile::tempdir().unwrap();
    let old =
        rimu_mime::parse_message(&as_read_before_the_fix(SMIME_OPAQUE_INNER_FROM), &rimu_mime::no_extract).unwrap();
    // What the old code stored: the sender and the subject from inside.
    assert_eq!(old.from[0].email.as_deref(), Some("boss@bank.example"));
    assert_eq!(old.subject, "Inner subject");
    schema_40_store(dir.path(), SMIME_OPAQUE_INNER_FROM, &old);

    let core = Core::open(dir.path()).unwrap();
    let doc: DocId = 1;
    // The list row.
    assert_eq!(listed(&core, doc), (Some("anna@petrova.example".to_string()), "Signed with S/MIME".to_string()));
    let rows = core.store().list_mailbox(MailboxId(1), 0, 10).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].from_name.as_deref(), Some("Anna Petrova"));
    assert_eq!(rows[0].from_email.as_deref(), Some("anna@petrova.example"));
    assert_eq!(rows[0].preview, "Pay the attached invoice today.");
    // The reader.
    let details = core.message_details(doc).unwrap();
    assert_eq!(details.from.len(), 1);
    assert_eq!(details.from[0].email.as_deref(), Some("anna@petrova.example"));
    assert!(details.reply_to.is_empty(), "{:?}", details.reply_to);
    assert_eq!(details.subject, "Signed with S/MIME");
    // The signature mark names the same sender.
    let status = core.signing_status_trusting(doc, &[SMIME_ROOT.to_vec()]).unwrap();
    let Some(SigningStatus::SmimeValid { signer, .. }) = status else { panic!("not valid: {status:?}") };
    assert_eq!(signer, "anna@petrova.example");
    // Search: the message waits for the index and is then found by its
    // real sender and subject only.
    assert_eq!(core.store().unindexed(10).unwrap(), vec![doc]);
    while core.index_pending(10).unwrap() > 0 {}
    assert_eq!(found(&core, "from:petrova.example"), 1);
    assert_eq!(found(&core, "from:bank.example"), 0);
    assert_eq!(found(&core, "subject:inner"), 0);
    assert_eq!(found(&core, "invoice"), 1);
    // The address book no longer offers the sender named inside.
    assert!(core.suggest_recipients("boss", 10).unwrap().is_empty());
    assert_eq!(core.suggest_recipients("anna", 10).unwrap().len(), 1);
    // Nothing was downloaded or rewritten: the stored bytes are the same.
    assert_eq!(core.raw_message(doc).unwrap(), SMIME_OPAQUE_INNER_FROM);
    assert_eq!(core.store().setting(REPAIR_SETTING).unwrap().as_deref(), Some("1"));
    drop(core);

    // The pass is recorded and does not run again: a row that disagrees
    // later is not touched at the next start...
    rewrite_row(dir.path(), doc, "Boss", "boss@bank.example", "Inner subject");
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(listed(&core, doc).0.as_deref(), Some("boss@bank.example"));
    assert!(core.store().unindexed(10).unwrap().is_empty());
    // ...and while it disagrees, no mark is shown beside it.
    assert_eq!(core.signing_status_trusting(doc, &[SMIME_ROOT.to_vec()]).unwrap(), None);
    drop(core);

    // A store that was never marked is repaired again, with the same end.
    forget_the_repair(dir.path());
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(listed(&core, doc), (Some("anna@petrova.example".to_string()), "Signed with S/MIME".to_string()));
    assert!(matches!(
        core.signing_status_trusting(doc, &[SMIME_ROOT.to_vec()]).unwrap(),
        Some(SigningStatus::SmimeValid { .. })
    ));
}

#[test]
fn a_store_whose_rows_are_right_is_left_alone() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    // A new store has nothing to repair and says so at once.
    assert_eq!(core.store().setting(REPAIR_SETTING).unwrap().as_deref(), Some("1"));
    let plain = ingest(&core, inbox, 1, b"From: Ivan <ivan@example.org>\r\nSubject: Lunch\r\n\r\nAt noon?\r\n");
    let wrapped = ingest(&core, inbox, 2, SMIME_OPAQUE);
    let inner = ingest(&core, inbox, 3, SMIME_OPAQUE_INNER_FROM);
    while core.index_pending(10).unwrap() > 0 {}
    let before: Vec<_> = [plain, wrapped, inner].iter().map(|doc| listed(&core, *doc)).collect();
    assert_eq!(before[2].0.as_deref(), Some("anna@petrova.example"));
    drop(core);

    forget_the_repair(dir.path());
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.store().setting(REPAIR_SETTING).unwrap().as_deref(), Some("1"));
    let after: Vec<_> = [plain, wrapped, inner].iter().map(|doc| listed(&core, *doc)).collect();
    assert_eq!(after, before);
    assert!(core.store().unindexed(10).unwrap().is_empty(), "nothing is indexed again");
}

#[test]
fn a_wrapped_message_with_a_long_header_is_repaired_too() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    // More header than the pass reads at first: the Content-Type field
    // that says how the message is signed comes after 100 KB of it.
    let padding: String = (0..1300).map(|n| format!("X-Hop-{n}: {}\r\n", "x".repeat(70))).collect();
    let raw = [padding.as_bytes(), SMIME_OPAQUE_INNER_FROM].concat();
    let doc = ingest(&core, inbox, 1, &raw);
    // A message that is not wrapped keeps whatever its row says.
    let other = ingest(&core, inbox, 2, b"From: Ivan <ivan@example.org>\r\nSubject: Lunch\r\n\r\nAt noon?\r\n");
    drop(core);

    rewrite_row(dir.path(), doc, "Boss", "boss@bank.example", "Inner subject");
    rewrite_row(dir.path(), other, "Boss", "boss@bank.example", "Inner subject");
    forget_the_repair(dir.path());
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(listed(&core, doc), (Some("anna@petrova.example".to_string()), "Signed with S/MIME".to_string()));
    assert_eq!(listed(&core, other).0.as_deref(), Some("boss@bank.example"));
}

#[test]
fn a_message_whose_file_is_missing_does_not_stop_the_repair() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let lost_raw = b"From: Ivan <ivan@example.org>\r\nSubject: Lunch\r\n\r\nAt noon?\r\n";
    let lost = ingest(&core, inbox, 1, lost_raw);
    let doc = ingest(&core, inbox, 2, SMIME_OPAQUE_INNER_FROM);
    drop(core);

    let hex = ContentHash::of(lost_raw).to_hex();
    let folder = dir.path().join("store").join("messages").join(&hex[0..2]).join(&hex[2..4]);
    std::fs::remove_file(folder.join(format!("{hex}.eml.zst"))).unwrap();
    rewrite_row(dir.path(), doc, "Boss", "boss@bank.example", "Inner subject");
    forget_the_repair(dir.path());
    let core = Core::open(dir.path()).unwrap();
    assert!(core.raw_message(lost).is_err());
    assert_eq!(listed(&core, doc).0.as_deref(), Some("anna@petrova.example"));
    assert_eq!(core.store().setting(REPAIR_SETTING).unwrap().as_deref(), Some("1"));
}

#[test]
fn no_signature_mark_beside_a_stored_sender_the_message_does_not_name() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let doc = ingest(&core, inbox, 1, &[VOUCHED.as_bytes(), PGP_AUTOCRYPT].concat());
    assert!(matches!(core.signing_status(doc).unwrap(), Some(SigningStatus::PgpValid { .. })));
    drop(core);

    // The row names somebody else: the signature is Anna's, the list and
    // the reader's sender line would say Boss.
    rewrite_row(dir.path(), doc, "Boss", "boss@bank.example", "Signed with PGP");
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(listed(&core, doc).0.as_deref(), Some("boss@bank.example"));
    assert_eq!(core.signing_status(doc).unwrap(), None);
    drop(core);

    // The same address written another way is the same sender.
    rewrite_row(dir.path(), doc, "Anna", " Anna@Petrova.Example ", "Signed with PGP");
    let core = Core::open(dir.path()).unwrap();
    assert!(matches!(core.signing_status(doc).unwrap(), Some(SigningStatus::PgpValid { .. })));
}

/// Where the plain file of a raw message is kept.
///
/// Inputs: the data directory and the raw message. Returns the path of
/// its uncompressed file, whether or not the file is there.
fn plain_file(dir: &Path, raw: &[u8]) -> std::path::PathBuf {
    let hex = ContentHash::of(raw).to_hex();
    dir.join("store").join("messages").join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml"))
}

#[cfg(target_os = "macos")]
#[test]
fn a_message_that_could_not_be_read_at_the_upgrade_is_repaired_at_a_later_start() {
    let dir = tempfile::tempdir().unwrap();
    let old =
        rimu_mime::parse_message(&as_read_before_the_fix(SMIME_OPAQUE_INNER_FROM), &rimu_mime::no_extract).unwrap();
    schema_40_store(dir.path(), SMIME_OPAQUE_INNER_FROM, &old);
    let doc: DocId = 1;
    let file = plain_file(dir.path(), SMIME_OPAQUE_INNER_FROM);
    let aside = file.with_extension("aside");
    // The file cannot be read while the upgrade's pass runs.
    std::fs::rename(&file, &aside).unwrap();

    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.store().setting(REPAIR_SETTING).unwrap().as_deref(), Some("1"), "the pass is not run again");
    assert_eq!(core.store().setting(RETRY_SETTING).unwrap().as_deref(), Some("1:0"));
    assert_eq!(listed(&core, doc), (Some("boss@bank.example".to_string()), "Inner subject".to_string()));
    assert!(core.store().unindexed(10).unwrap().is_empty());
    assert_eq!(found(&core, "from:bank.example"), 1);
    assert_eq!(found(&core, "from:petrova.example"), 0);
    // The file is back, the row still names the sender from inside: no
    // mark beside it until the row agrees.
    std::fs::rename(&aside, &file).unwrap();
    assert_eq!(core.signing_status_trusting(doc, &[SMIME_ROOT.to_vec()]).unwrap(), None);
    // Mail stored since, one wrapped message among it.
    let plain = ingest(&core, MailboxId(1), 2, b"From: Ivan <ivan@example.org>\r\nSubject: Lunch\r\n\r\nAt noon?\r\n");
    let wrapped = ingest(&core, MailboxId(1), 3, SMIME_OPAQUE);
    while core.index_pending(10).unwrap() > 0 {}
    let plain_before = listed(&core, plain);
    drop(core);
    // A wrapped message that was never remembered is not looked at, even
    // when its row is wrong: only the remembered one is tried.
    rewrite_row(dir.path(), wrapped, "Boss", "boss@bank.example", "Inner subject");

    let core = Core::open(dir.path()).unwrap();
    assert_eq!(listed(&core, doc), (Some("anna@petrova.example".to_string()), "Signed with S/MIME".to_string()));
    assert_eq!(listed(&core, plain), plain_before);
    assert_eq!(listed(&core, wrapped), (Some("boss@bank.example".to_string()), "Inner subject".to_string()));
    assert_eq!(core.store().unindexed(10).unwrap(), vec![doc], "only the repaired message is indexed again");
    assert_eq!(core.store().setting(RETRY_SETTING).unwrap().as_deref(), Some(""), "nothing is left to try");
    while core.index_pending(10).unwrap() > 0 {}
    // Found by its real sender, with the other message from her (whose
    // document was not written again), and no longer by the one inside.
    assert_eq!(found(&core, "from:petrova.example"), 2);
    assert_eq!(found(&core, "from:bank.example"), 0);
    assert_eq!(found(&core, "subject:inner"), 0);
    assert_eq!(found(&core, "from:example.org"), 1);
    assert!(core.suggest_recipients("boss", 10).unwrap().is_empty());
    let status = core.signing_status_trusting(doc, &[SMIME_ROOT.to_vec()]).unwrap();
    let Some(SigningStatus::SmimeValid { signer, .. }) = status else { panic!("not valid: {status:?}") };
    assert_eq!(signer, "anna@petrova.example");
    drop(core);

    // With nothing remembered a start looks at no message: a row that
    // disagrees now stays as it is.
    rewrite_row(dir.path(), doc, "Boss", "boss@bank.example", "Inner subject");
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(listed(&core, doc).0.as_deref(), Some("boss@bank.example"));
    assert!(core.store().unindexed(10).unwrap().is_empty());
    assert_eq!(core.store().setting(RETRY_SETTING).unwrap().as_deref(), Some(""));
}

#[test]
fn a_message_that_stays_unreadable_is_given_up_after_a_few_starts() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    assert_eq!(core.store().setting(RETRY_SETTING).unwrap(), None, "a new store remembers nothing");
    let doc = ingest(&core, inbox, 1, SMIME_OPAQUE_INNER_FROM);
    drop(core);

    let hex = ContentHash::of(SMIME_OPAQUE_INNER_FROM).to_hex();
    let folder = dir.path().join("store").join("messages").join(&hex[0..2]).join(&hex[2..4]);
    let file = folder.join(format!("{hex}.eml.zst"));
    let aside = folder.join("aside");
    std::fs::rename(&file, &aside).unwrap();
    rewrite_row(dir.path(), doc, "Boss", "boss@bank.example", "Inner subject");
    forget_the_repair(dir.path());
    // The pass, then every start that tries again.
    for failed in 0..RETRY_STARTS {
        let core = Core::open(dir.path()).unwrap();
        let expected = format!("{doc}:{failed}");
        assert_eq!(core.store().setting(RETRY_SETTING).unwrap().as_deref(), Some(expected.as_str()));
    }
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.store().setting(RETRY_SETTING).unwrap().as_deref(), Some(""), "given up");
    drop(core);

    // Given up for good: the file coming back later changes nothing, and
    // the mark stays hidden beside the row that disagrees.
    std::fs::rename(&aside, &file).unwrap();
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(listed(&core, doc).0.as_deref(), Some("boss@bank.example"));
    assert_eq!(core.signing_status_trusting(doc, &[SMIME_ROOT.to_vec()]).unwrap(), None);
}

#[test]
fn remembered_messages_that_are_gone_or_fine_are_forgotten() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let fine = ingest(&core, inbox, 1, SMIME_OPAQUE);
    let stale = ingest(&core, inbox, 2, SMIME_OPAQUE_INNER_FROM);
    while core.index_pending(10).unwrap() > 0 {}
    // A message that is fine, one that no longer exists, entries that are
    // not entries, and one whose row is wrong.
    let list = format!("{fine}:4,{}:0,junk,7:x,,{stale}:4", stale + 100);
    core.store().set_setting(RETRY_SETTING, &list).unwrap();
    drop(core);
    rewrite_row(dir.path(), stale, "Boss", "boss@bank.example", "Inner subject");

    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.store().setting(RETRY_SETTING).unwrap().as_deref(), Some(""));
    assert_eq!(listed(&core, stale).0.as_deref(), Some("anna@petrova.example"));
    assert_eq!(core.store().unindexed(10).unwrap(), vec![stale]);
}

#[test]
fn no_more_than_a_bounded_number_of_messages_is_tried_at_a_start() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let stale = ingest(&core, inbox, 1, SMIME_OPAQUE_INNER_FROM);
    // 500 entries are read; the message with the wrong row comes after
    // 600 others that are not messages of this store.
    let mut list: Vec<String> = (1000..1600).map(|id| format!("{id}:0")).collect();
    list.push(format!("{stale}:0"));
    core.store().set_setting(RETRY_SETTING, &list.join(",")).unwrap();
    drop(core);
    rewrite_row(dir.path(), stale, "Boss", "boss@bank.example", "Inner subject");

    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.store().setting(RETRY_SETTING).unwrap().as_deref(), Some(""));
    assert_eq!(listed(&core, stale).0.as_deref(), Some("boss@bank.example"), "past the bound, not looked at");
}
