//! Mail stored while the charsets of Chinese, Japanese and Korean were read
//! as UTF-8: the pass over it must correct lists, search and the address
//! book once, and change nothing else.

use std::path::Path;

use rimu_core::{Core, GarbledTextStep, ENCRYPTED_PREVIEW};
use rimu_embed::HashEmbedder;
use rimu_model::{Address, DocId, ParsedMessage};
use rimu_store::{ContentHash, Flags, Location, MailboxId, MailboxRole, MessageSummary};
use rusqlite::Connection;

/// The script that lists the messages to check in a store being upgraded.
const MIGRATION: &str = include_str!("../../rimu-store/migrations/0051_garbled_text.sql");

const PGP_ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted.eml");

/// A message in GB2312: from 王小明 about 报价单, saying 您好，请查收。
const CHINESE: &[u8] = b"Message-ID: <zh@example.com>\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\n\
From: =?gb2312?B?zfXQocP3?= <wang@example.com>\r\nSubject: =?gb2312?B?sai827Wl?=\r\n\
Content-Type: text/plain; charset=gb2312\r\nContent-Transfer-Encoding: 8bit\r\n\r\n\
\xc4\xfa\xba\xc3\xa3\xac\xc7\xeb\xb2\xe9\xca\xd5\xa1\xa3\r\n";

/// A message whose text really holds the replacement character.
const LEGITIMATE: &[u8] = "Message-ID: <ok@example.com>\r\nFrom: Ivan <ivan@example.org>\r\nSubject: Lunch\r\n\
Content-Type: text/plain; charset=utf-8\r\n\r\nWhat does \u{FFFD} mean?\r\n"
    .as_bytes();

/// How [`CHINESE`] was listed before: every field read as UTF-8.
fn chinese_as_utf8() -> ParsedMessage {
    let garbled = |bytes: &[u8]| String::from_utf8_lossy(bytes).into_owned();
    ParsedMessage {
        message_id: "zh@example.com".into(),
        date: Some(1_794_823_200),
        subject: garbled(b"\xb1\xa8\xbc\xdb\xb5\xa5"),
        from: vec![Address {
            name: Some(garbled(b"\xcd\xf5\xd0\xa1\xc3\xf7")),
            email: Some("wang@example.com".into()),
        }],
        preview: garbled(b"\xc4\xfa\xba\xc3\xa3\xac\xc7\xeb\xb2\xe9\xca\xd5\xa1\xa3"),
        ..Default::default()
    }
}

/// Open a core with search by meaning on.
fn open(dir: &Path) -> Core {
    Core::open_with_embedder(dir, Box::new(HashEmbedder::new(64))).unwrap()
}

/// Open a core on a new data directory with an account and its Inbox.
fn new_core(dir: &Path) -> (Core, MailboxId) {
    let core = open(dir);
    let account = core.store().add_account("reader@rimu.example", "Reader").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    (core, inbox)
}

/// Where the Inbox copy with a UID sits; it is read.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::SEEN, modseq: None }
}

/// Hand every waiting message to the indexes and the system's search.
fn settle(core: &Core) {
    while core.index_pending(10).unwrap() > 0 {}
    core.embed_pending(None).unwrap();
    core.store().forget_system_search_removed(&core.store().system_search_removed(100).unwrap()).unwrap();
    core.mark_system_search_listed(&core.store().system_search_waiting(100).unwrap()).unwrap();
}

/// Close a core and run the script that lists the messages to check over
/// its store, as in a store an older build wrote. Returns it opened again.
fn upgrade(core: Core, dir: &Path) -> Core {
    drop(core);
    let conn = Connection::open(dir.join("store").join("rimu.db")).unwrap();
    conn.execute_batch("DROP TABLE garbled_text").unwrap();
    conn.execute_batch(MIGRATION).unwrap();
    drop(conn);
    open(dir)
}

/// The list row of a message.
fn row(core: &Core, doc: DocId) -> MessageSummary {
    core.store().summaries(&[doc]).unwrap().remove(0)
}

#[test]
fn garbled_mail_is_corrected_once_everywhere() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let chinese = core.store().ingest(&at(inbox, 1), CHINESE, &chinese_as_utf8()).unwrap().doc_id;
    let legitimate = core.ingest(&at(inbox, 2), LEGITIMATE).unwrap().doc_id;
    settle(&core);
    let (before, untouched) = (row(&core, chinese), row(&core, legitimate));
    assert!(before.subject.contains('\u{FFFD}'));

    let core = upgrade(core, dir.path());
    assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep { checked: 2, corrected: 1 });
    let after = row(&core, chinese);
    assert_eq!(after.subject, "报价单");
    assert_eq!(after.from_name.as_deref(), Some("王小明"));
    assert_eq!(after.preview, "您好，请查收。");
    assert_eq!(
        (after.thread, after.date, after.flags, after.from_email),
        (before.thread, before.date, before.flags, before.from_email)
    );
    assert_eq!(row(&core, legitimate), untouched);
    assert_eq!(core.suggest_recipients("wang", 5).unwrap()[0].name.as_deref(), Some("王小明"));

    // Only the corrected message goes through the three indexes again.
    assert_eq!(core.store().unindexed(10).unwrap(), vec![chinese]);
    assert_eq!(core.store().system_search_removed(10).unwrap(), vec![chinese]);
    while core.index_pending(10).unwrap() > 0 {}
    assert_eq!(core.embed_step(0).unwrap().remaining, 1, "its vector was made from the garbled text");
    assert_eq!(core.search("报价单", 10, 0).unwrap().rows[0].summary.doc_id, chinese);
    settle(&core);

    // Nothing is left, now or at the next start.
    assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep::default());
    drop(core);
    let core = open(dir.path());
    assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep::default());
    assert!(core.store().unindexed(10).unwrap().is_empty());
}

#[test]
fn a_pass_goes_on_after_a_restart_and_past_a_lost_file() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let mut ids = Vec::new();
    let copy = |uid: u32| [format!("X-Copy: {uid}\r\n").as_bytes(), CHINESE].concat();
    for uid in 1..=5 {
        let listed = ParsedMessage { message_id: format!("{uid}@example.com"), ..chinese_as_utf8() };
        ids.push(core.store().ingest(&at(inbox, uid), &copy(uid), &listed).unwrap().doc_id);
    }
    let hex = ContentHash::of(&copy(3)).to_hex();
    let folder = dir.path().join("store").join("messages").join(&hex[0..2]).join(&hex[2..4]);
    std::fs::remove_file(folder.join(format!("{hex}.eml.zst"))).unwrap();

    let core = upgrade(core, dir.path());
    assert_eq!(core.repair_garbled_text_step(2).unwrap(), GarbledTextStep { checked: 2, corrected: 2 });
    assert_eq!(row(&core, ids[4]).subject, "报价单", "the newest first");
    assert!(row(&core, ids[0]).subject.contains('\u{FFFD}'));
    drop(core);

    let core = open(dir.path());
    assert_eq!(core.repair_garbled_text_step(2).unwrap(), GarbledTextStep { checked: 2, corrected: 1 });
    assert_eq!(core.repair_garbled_text_step(2).unwrap(), GarbledTextStep { checked: 1, corrected: 1 });
    assert_eq!(core.repair_garbled_text_step(2).unwrap().checked, 0);
    assert_eq!(row(&core, ids[0]).subject, "报价单");
    assert!(row(&core, ids[2]).subject.contains('\u{FFFD}'), "its file is lost");
}

/// An encrypted message keeps the fixed preview; only what its outer header
/// says is corrected. While its content may be searched it is left alone.
#[test]
fn an_encrypted_message_keeps_its_placeholder() {
    for search in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let (core, inbox) = new_core(dir.path());
        core.set_search_encrypted_mail(search).unwrap();
        let encrypted = String::from_utf8(PGP_ENCRYPTED.to_vec()).unwrap().replacen(
            "Subject: ...",
            "Subject: =?gb2312?B?sai827Wl?=",
            1,
        );
        let doc = core.ingest(&at(inbox, 1), encrypted.as_bytes()).unwrap().doc_id;
        assert_eq!(row(&core, doc).subject, "报价单");
        let stored = Connection::open(dir.path().join("store").join("rimu.db")).unwrap();
        stored.execute("UPDATE message SET subject = ?1", ["\u{FFFD}\u{FFFD}"]).unwrap();
        drop(stored);
        settle(&core);

        let core = upgrade(core, dir.path());
        let corrected = usize::from(!search);
        assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep { checked: 1, corrected });
        let after = row(&core, doc);
        assert_eq!(after.subject == "报价单", !search);
        assert_eq!(after.preview, ENCRYPTED_PREVIEW);
        assert!(!after.has_attachments);
    }
}

/// Corrected by a core that cannot open the vectors, the message waits for a
/// new one, and the old one is not used until then.
#[test]
fn a_correction_without_the_embedder_leaves_no_old_vector_in_use() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    core.store().ingest(&at(inbox, 1), CHINESE, &chinese_as_utf8()).unwrap();
    settle(&core);
    drop(upgrade(core, dir.path()));

    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.repair_garbled_text_step(10).unwrap().corrected, 1);
    while core.index_pending(10).unwrap() > 0 {}
    drop(core);

    let core = open(dir.path());
    assert!(core.search("quarterly", 10, 0).unwrap().rows.is_empty(), "not even by meaning");
    assert_eq!(core.embed_step(0).unwrap().remaining, 1);
    core.embed_pending(None).unwrap();
    assert_eq!(core.embed_step(0).unwrap().remaining, 0);
}

/// A preview stored with the tags its plain text has loses them; one with an
/// address in angle brackets is looked at and stays.
#[test]
fn a_preview_with_html_tags_is_corrected() {
    const TAGS: &str = include_str!("../../rimu-store/migrations/0086_tags_in_previews.sql");
    const NEWSLETTER: &[u8] = b"From: Weekly <news@example.org>\r\nSubject: In brief\r\n\
Content-Type: text/plain; charset=utf-8\r\n\r\n\
<link rel=stylesheet href=https://cdn.example.org/font-face.css>\r\nThe Weekly\r\n";
    const ADDRESS: &[u8] = b"From: Ivan <ivan@example.org>\r\nSubject: Lunch\r\n\r\nAsk <anna@example.org>.\r\n";
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let newsletter = core.ingest(&at(inbox, 1), NEWSLETTER).unwrap().doc_id;
    let address = core.ingest(&at(inbox, 2), ADDRESS).unwrap().doc_id;
    assert_eq!(row(&core, newsletter).preview, "The Weekly", "new mail is listed right");
    settle(&core);
    let untouched = row(&core, address);
    drop(core);
    let conn = Connection::open(dir.path().join("store").join("rimu.db")).unwrap();
    let old = "<link rel=stylesheet href=https://cdn.example.org/font-face.css> The Weekly";
    conn.execute("UPDATE message SET preview = ?1 WHERE id = ?2", rusqlite::params![old, newsletter as i64]).unwrap();
    conn.execute_batch(TAGS).unwrap();
    drop(conn);

    let core = open(dir.path());
    assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep { checked: 2, corrected: 1 });
    assert_eq!(row(&core, newsletter).preview, "The Weekly");
    assert_eq!(row(&core, address), untouched);
    assert_eq!(core.store().unindexed(10).unwrap(), vec![newsletter]);
    assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep::default());
}
