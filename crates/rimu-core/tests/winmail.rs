//! Mail from Outlook whose files and body are inside a `winmail.dat`: lists,
//! reading, saving, forwarding, search, signatures and the mail stored
//! before the files inside were listed.

use std::path::Path;

use rimu_core::{Core, GarbledTextStep, SenderKeyImport, SigningStatus};
use rimu_crypto::{sign_pgp, PgpSecretKey};
use rimu_mime::{no_extract, parse_message, signable_entity, signed_multipart, SignatureKind};
use rimu_model::{DocId, ParsedAttachment, ParsedMessage};
use rimu_store::{Flags, Location, MailboxId, MailboxRole, MessageSummary};
use tnef_writer::*;

#[path = "../../rimu-mime/tests/support/tnef_writer.rs"]
mod tnef_writer;

#[path = "../../rimu-crypto/tests/forge/mod.rs"]
mod forge;

/// The script that lists the messages to read again in a store being
/// upgraded.
const MIGRATION: &str = include_str!("../../rimu-store/migrations/0056_winmail_files.sql");

/// The reader's OpenPGP key.
const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");

/// The account's address, the one [`READER_KEY`] names.
const READER: &str = "reader@rimu.example";

/// A PNG's first bytes.
const PNG: &[u8] = b"\x89PNG\r\n\x1a\n";

/// Open a core on a data directory with an account and its Inbox.
fn new_core(dir: &Path) -> (Core, MailboxId) {
    let core = Core::open(dir).unwrap();
    let account = core.store().add_account(READER, "Reader").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    (core, inbox)
}

/// Where the Inbox copy with a UID sits.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::default(), modseq: None }
}

/// The list row of a message.
fn row(core: &Core, doc: DocId) -> MessageSummary {
    core.store().summaries(&[doc]).unwrap().remove(0)
}

/// The messages a search finds, once everything waiting is indexed.
fn found(core: &Core, query: &str) -> Vec<DocId> {
    while core.index_pending(10).unwrap() > 0 {}
    core.search(query, 10, 0).unwrap().rows.into_iter().map(|row| row.summary.doc_id).collect()
}

/// The names of the files listed under an open message.
fn file_names(core: &Core, doc: DocId) -> Vec<String> {
    core.message_details(doc).unwrap().attachments.into_iter().map(|file| file.filename.unwrap()).collect()
}

/// A stream with an HTML body that shows a logo, and two files: a text file
/// about a walrus and a table.
fn stream() -> Vec<u8> {
    let logo = Props::new().text(LONG_NAME, "logo.png").text(MIME, "image/png").text(CONTENT_ID, "logo@01DB");
    let notes = Props::new().text(LONG_NAME, "Заметки о плане.txt").text(MIME, "text/plain");
    let page = b"<p>Hello from <b>Outlook</b></p><img src=\"cid:logo@01DB\">";
    Tnef::new()
        .message(Props::new().binary(HTML, page))
        .file(b"logo.png", PNG, logo)
        .file(b"NOTES~1.TXT", b"The walrus arrives on Monday.\n", notes)
        .file(b"table.csv", b"1,2\n", Props::new())
        .finish()
}

#[test]
fn files_and_body_are_there_for_every_use() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let doc = core.ingest(&at(inbox, 1), &winmail_message(None, &stream())).unwrap().doc_id;

    // The list, and the open message.
    let listed = row(&core, doc);
    assert_eq!((listed.preview.as_str(), listed.has_attachments), ("Hello from Outlook", true));
    assert_eq!(file_names(&core, doc), ["Заметки о плане.txt", "table.csv"]);
    let page = core.render_message(doc, false).unwrap().document;
    assert!(page.contains("Hello from <b>Outlook</b>"), "{page}");
    assert!(page.contains("rimu-cid:"), "{page}");
    assert_eq!(core.inline_image(doc, "logo@01DB").unwrap().unwrap().data, PNG);

    // Opening and saving by position.
    let notes = core.attachment(doc, 0).unwrap().unwrap();
    assert_eq!((notes.filename.as_str(), notes.mime.as_str()), ("Заметки о плане.txt", "text/plain"));
    assert_eq!(notes.data, b"The walrus arrives on Monday.\n");
    assert_eq!(core.attachment(doc, 1).unwrap().unwrap().data, b"1,2\n");
    assert!(core.attachment(doc, 2).unwrap().is_none());

    // Forwarding sends the files, not the winmail.dat.
    let forward = core.forward_draft(doc).unwrap();
    assert!(forward.quoted.unwrap().html.contains("Hello from <b>Outlook</b>"));
    let mut sent: Vec<_> = forward.attachments.iter().map(|file| (file.filename.as_str(), &file.data[..])).collect();
    sent.sort();
    assert_eq!(
        sent,
        [("logo.png", PNG), ("table.csv", b"1,2\n"), ("Заметки о плане.txt", b"The walrus arrives on Monday.\n")]
    );

    // Search by the body, by what a file says and by its name.
    for query in ["outlook", "walrus", "заметки", "has:attachment"] {
        assert_eq!(found(&core, query), [doc], "{query}");
    }
}

#[test]
fn a_winmail_file_that_cannot_be_read_is_listed_as_it_is() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let doc = core.ingest(&at(inbox, 1), &winmail_message(Some("Hi"), b"nothing readable")).unwrap().doc_id;
    assert!(row(&core, doc).has_attachments);
    assert_eq!(file_names(&core, doc), ["winmail.dat"]);
    assert_eq!(core.attachment(doc, 0).unwrap().unwrap().data, b"nothing readable");
}

/// How a message was stored before the files in a `winmail.dat` were
/// listed: with that one file and, without a text part, no preview.
fn as_listed_before(raw: &[u8], stream: &[u8]) -> ParsedMessage {
    let now = parse_message(raw, &no_extract).unwrap();
    let file = ParsedAttachment {
        filename: Some("winmail.dat".into()),
        mime: "application/ms-tnef".into(),
        size: stream.len() as u64,
        ..now.attachments[0].clone()
    };
    let file = ParsedAttachment { inline: false, content_id: None, text: None, ..file };
    ParsedMessage { attachments: vec![file], preview: String::new(), body_text: String::new(), has_html: false, ..now }
}

#[test]
fn stored_mail_gets_its_files_once() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let raw = winmail_message(None, &stream());
    let doc = core.store().ingest(&at(inbox, 1), &raw, &as_listed_before(&raw, &stream())).unwrap().doc_id;
    let unreadable = String::from_utf8(winmail_message(Some("Hi"), b"nothing readable")).unwrap();
    let unreadable = unreadable.replace("tnef@example.com", "other@example.com");
    let other = core.ingest(&at(inbox, 2), unreadable.as_bytes()).unwrap().doc_id;
    while core.index_pending(10).unwrap() > 0 {}
    let (before, untouched) = (row(&core, doc), row(&core, other));
    drop(core);

    let conn = rusqlite::Connection::open(dir.path().join("store").join("rimu.db")).unwrap();
    conn.execute_batch(MIGRATION).unwrap();
    drop(conn);
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep { checked: 2, corrected: 1 });

    let after = row(&core, doc);
    assert_eq!((after.preview.as_str(), after.has_attachments), ("Hello from Outlook", true));
    assert_eq!((after.thread, after.date, after.flags), (before.thread, before.date, before.flags));
    assert_eq!(row(&core, other), untouched);
    assert_eq!(core.store().unindexed(10).unwrap(), [doc], "search reads the corrected message again");
    assert_eq!(found(&core, "walrus"), [doc]);
    assert_eq!(found(&core, "filename:table.csv"), [doc]);
    assert_eq!(core.repair_garbled_text_step(10).unwrap(), GarbledTextStep::default(), "nothing is left");
}

#[test]
fn a_signature_over_a_winmail_file_still_holds() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let raw = winmail_message(Some("Signed by me."), &stream());
    let key = PgpSecretKey::generate("Anna", "anna@example.com").unwrap();
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs();
    let entity = signable_entity(&raw);
    let signature = sign_pgp(&key, &entity, now as u32).unwrap();
    let signed =
        signed_multipart(&raw, &entity, SignatureKind::Pgp, signature.micalg, signature.armored.as_bytes());
    let doc = core.ingest(&at(inbox, 1), &signed).unwrap().doc_id;
    let public = key.public_armored();
    assert_eq!(core.add_sender_key(public.as_bytes(), "anna@example.com").unwrap(), SenderKeyImport::Added);
    let status = core.signing_status(doc).unwrap();
    assert!(matches!(status, Some(SigningStatus::PgpValid { .. })), "{status:?}");
    assert_eq!(file_names(&core, doc), ["logo.png", "Заметки о плане.txt", "table.csv"]);
    assert_eq!(core.raw_message(doc).unwrap(), signed, "the stored message is what came");

    let changed = String::from_utf8(signed).unwrap().replace("Signed by me.", "Signed by you");
    let changed = changed.replace("tnef@example.com", "changed@example.com");
    let doc = core.ingest(&at(inbox, 2), changed.as_bytes()).unwrap().doc_id;
    let status = core.signing_status(doc).unwrap();
    assert!(!matches!(status, None | Some(SigningStatus::PgpValid { .. })), "{status:?}");
}

#[test]
fn files_in_encrypted_mail_are_there_once_it_is_open() {
    let dir = tempfile::tempdir().unwrap();
    let (core, inbox) = new_core(dir.path());
    let account = core.store().accounts().unwrap()[0].id;
    let forge = forge::Forge::new(pgp::composed::KeyType::Ed25519Legacy);
    let inside = signable_entity(&winmail_message(None, &stream()));
    let armored = forge.signed_and_encrypted(&inside, READER_KEY).replace('\n', "\r\n");
    let raw = format!(
        "{HEADER}Content-Type: multipart/encrypted;\r\n protocol=\"application/pgp-encrypted\"; boundary=\"e\"\r\n\r\n\
         --e\r\nContent-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n\r\n\
         --e\r\nContent-Type: application/octet-stream; name=\"encrypted.asc\"\r\n\r\n{armored}\r\n--e--\r\n"
    );
    let doc = core.ingest(&at(inbox, 1), raw.as_bytes()).unwrap().doc_id;
    assert!(!row(&core, doc).has_attachments, "the list says nothing about what is encrypted");
    assert!(core.set_pgp_secret_key(account, Some(READER_KEY)));
    assert_eq!(file_names(&core, doc), ["Заметки о плане.txt", "table.csv"]);
    assert_eq!(core.attachment(doc, 1).unwrap().unwrap().data, b"1,2\n");
    assert_eq!(core.raw_message(doc).unwrap(), raw.as_bytes());
}
