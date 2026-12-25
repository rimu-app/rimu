//! Photos and documents that Apple Mail and the iPhone put between the texts
//! of a message: lists, saving, forwarding, search, and the mail stored
//! before they were listed.

use std::path::Path;

use rimu_core::{Core, GarbledTextStep};
use rimu_mime::{no_extract, parse_message};
use rimu_model::{DocId, ParsedMessage};
use rimu_store::{Flags, Location, MailboxId, MailboxRole};

/// The script that lists the messages to read again in a store being
/// upgraded.
const MIGRATION: &str = include_str!("../../rimu-store/migrations/0064_files_in_the_text.sql");

/// Open a core on a data directory with an account and its Inbox.
fn new_core(dir: &Path) -> (Core, MailboxId) {
    let core = Core::open(dir).unwrap();
    let account = core.store().add_account("reader@rimu.example", "Reader").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    (core, inbox)
}

/// Where the Inbox copy with a UID sits.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::default(), modseq: None }
}

/// The messages a search finds, once everything waiting is indexed.
fn found(core: &Core, query: &str) -> Vec<DocId> {
    while core.index_pending(10).unwrap() > 0 {}
    core.search(query, 10, 0).unwrap().rows.into_iter().map(|row| row.summary.doc_id).collect()
}

/// A message with a text, a large photo and a text file marked inline, and
/// one more text. Input: its `Message-ID`.
fn from_an_iphone(id: &str) -> Vec<u8> {
    let photo = "/9j/".repeat(10_000);
    format!(
        "From: friend@example.org\r\nTo: reader@rimu.example\r\nMessage-ID: <{id}>\r\nSubject: Holiday\r\n\
         MIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=b\r\n\r\n\
         --b\r\nContent-Type: text/plain\r\n\r\nLook at this\r\n\
         --b\r\nContent-Type: image/jpeg; name=beach.jpeg\r\nContent-Disposition: inline; filename=beach.jpeg\r\n\
         Content-Transfer-Encoding: base64\r\n\r\n{photo}\r\n\
         --b\r\nContent-Type: text/csv; name=costs.csv\r\nContent-Disposition: inline; filename=costs.csv\r\n\r\n\
         walrus,12\r\n\
         --b\r\nContent-Type: text/plain\r\n\r\nSent from my iPhone\r\n--b--\r\n"
    )
    .into_bytes()
}

/// How such a message was stored before: without the photo, and with the
/// other file as one that the text shows.
fn as_listed_before(raw: &[u8]) -> ParsedMessage {
    let mut parsed = parse_message(raw, &no_extract).unwrap();
    parsed.attachments.retain(|file| file.mime != "image/jpeg");
    parsed.attachments.iter_mut().for_each(|file| file.inline = true);
    parsed
}

/// Check that both files are listed, open, are sent on and are found.
fn check_files(core: &Core, doc: DocId) {
    assert!(core.store().summaries(&[doc]).unwrap()[0].has_attachments);
    let names: Vec<_> =
        core.message_details(doc).unwrap().attachments.into_iter().map(|file| file.filename.unwrap()).collect();
    assert_eq!(names, ["beach.jpeg", "costs.csv"]);
    let photo = core.attachment(doc, 0).unwrap().unwrap();
    assert_eq!((photo.mime.as_str(), photo.data.len()), ("image/jpeg", 30_000));
    assert_eq!(core.attachment(doc, 1).unwrap().unwrap().filename, "costs.csv");
    assert!(core.attachment(doc, 2).unwrap().is_none());
    let forward = core.forward_draft(doc).unwrap();
    let mut sent: Vec<_> = forward.attachments.into_iter().map(|file| file.filename).collect();
    sent.sort();
    assert_eq!(sent, ["beach.jpeg", "costs.csv"]);
    for query in ["walrus", "filename:beach.jpeg", "filename:costs.csv", "has:attachment"] {
        assert_eq!(found(core, query), [doc], "{query}");
    }
}

#[test]
fn files_between_the_texts_are_attachments_everywhere() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let doc = core.ingest(&at(inbox, 1), &from_an_iphone("1@example.org")).unwrap().doc_id;
    check_files(&core, doc);
}

#[test]
fn stored_mail_gets_its_files_once() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let raw = from_an_iphone("1@example.org");
    let doc = core.store().ingest(&at(inbox, 1), &raw, &as_listed_before(&raw)).unwrap().doc_id;
    let short = b"From: a@example.org\r\nMessage-ID: <2@example.org>\r\nSubject: Hi\r\n\r\nshort\r\n";
    core.ingest(&at(inbox, 2), short).unwrap();
    // Nothing but a photo, so only its size gives it away.
    let photo = String::from_utf8(from_an_iphone("3@example.org")).unwrap();
    let photo = photo.replace("text/csv; name=costs.csv", "text/plain").replace("; filename=costs.csv", "");
    let photo = photo.replace("walrus,12", "Bye").into_bytes();
    let listed = as_listed_before(&photo);
    assert!(listed.attachments.is_empty(), "{listed:?}");
    let photo = core.store().ingest(&at(inbox, 3), &photo, &listed).unwrap().doc_id;
    while core.index_pending(10).unwrap() > 0 {}
    assert!(!core.store().summaries(&[doc]).unwrap()[0].has_attachments);
    drop(core);

    let conn = rusqlite::Connection::open(dir.path().join("store").join("rimu.db")).unwrap();
    conn.execute_batch(MIGRATION).unwrap();
    drop(conn);
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep { checked: 2, corrected: 2 });
    assert_eq!(core.attachment(photo, 0).unwrap().unwrap().filename, "beach.jpeg");
    assert!(core.store().summaries(&[photo]).unwrap()[0].has_attachments);
    assert_eq!(found(&core, "filename:costs.csv"), [doc]);
    assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep::default(), "nothing is left");
}
