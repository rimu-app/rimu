//! Text in scans, end to end: mail with pictures and scanned PDFs is stored
//! and indexed the way sync does it, a made-up recognizer reads the files,
//! and a search finds their words.

use std::cell::RefCell;
use std::collections::HashSet;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::path::Path;

use base64::Engine as _;
use rimu_core::{Core, RecognizeStep, RecognizedText, ScanKind, ScannedFile, TextRecognizer};
use rimu_extract::{scan_kind, scan_size_fits};
use rimu_model::DocId;
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole};

#[path = "../../rimu-crypto/tests/forge/mod.rs"]
mod forge;

const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");

/// An attachment of a test message.
#[derive(Clone)]
struct File {
    /// Its MIME type.
    mime: &'static str,
    /// Its name.
    name: &'static str,
    /// Its bytes.
    data: Vec<u8>,
    /// Whether the message shows it in its text.
    inline: bool,
}

/// A PNG as far as its header goes. Inputs: the text a recognizer finds in
/// it, written behind the header, and its size in pixels.
fn picture(text: &str, width: u32, height: u32) -> File {
    let mut data = [&b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR"[..], &width.to_be_bytes(), &height.to_be_bytes()].concat();
    data.extend(format!("<{text}>").bytes());
    data.resize(20_000, 0);
    File { mime: "image/png", name: "scan.png", data, inline: false }
}

/// A scanned page that says something. Input: the words.
fn page(text: &str) -> File {
    picture(text, 1200, 1600)
}

/// A PDF of one page without text. Input: the text a recognizer finds.
fn scanned_pdf(text: &str) -> File {
    let objects = [
        "<< /Type /Catalog /Pages 2 0 R >>".to_string(),
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>".to_string(),
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] >>".to_string(),
    ];
    let mut data = format!("%PDF-1.4\n%<{text}>\n").into_bytes();
    let mut table = format!("xref\n0 {}\n0000000000 65535 f \n", objects.len() + 1);
    for (number, object) in (1..).zip(&objects) {
        table.push_str(&format!("{:010} 00000 n \n", data.len()));
        data.extend(format!("{number} 0 obj\n{object}\nendobj\n").bytes());
    }
    let start = data.len();
    data.extend(table.bytes());
    data.extend(format!("trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n").bytes());
    File { mime: "application/pdf", name: "scan.pdf", data, inline: false }
}

/// A multipart body with its `Content-Type` header. Input: the files. With
/// one shown in the text, that text is HTML and refers to it.
fn body(files: &[File]) -> String {
    let (kind, text) = match files.iter().any(|file| file.inline) {
        true => ("related", "Content-Type: text/html\r\n\r\n<p>see below</p><img src=\"cid:0@x\">"),
        false => ("mixed", "Content-Type: text/plain\r\n\r\nsee attached"),
    };
    let mut raw = format!("Content-Type: multipart/{kind}; boundary=\"b\"\r\n\r\n--b\r\n{text}\r\n");
    for (n, file) in files.iter().enumerate() {
        let shown = if file.inline { format!("inline\r\nContent-ID: <{n}@x>") } else { "attachment".to_string() };
        let data = base64::engine::general_purpose::STANDARD.encode(&file.data);
        let lines: Vec<&str> = data.as_bytes().chunks(76).map(|line| std::str::from_utf8(line).unwrap()).collect();
        raw.push_str(&format!(
            "--b\r\nContent-Type: {}; name=\"{}\"\r\nContent-Disposition: {shown}\r\n\
             Content-Transfer-Encoding: base64\r\n\r\n{}\r\n",
            file.mime,
            file.name,
            lines.join("\r\n")
        ));
    }
    raw.push_str("--b--\r\n");
    raw
}

/// A recognizer that finds the words between `<` and `>` in a file.
#[derive(Default)]
struct Reader {
    /// The words of the files it was given, in order.
    seen: RefCell<Vec<String>>,
}

impl Reader {
    /// What it read since the last call.
    fn take(&self) -> Vec<String> {
        self.seen.take()
    }
}

/// The words between `<` and `>` in a file.
fn words(file: &ScannedFile) -> String {
    let at = |byte| file.data.iter().position(|&b| b == byte).unwrap();
    String::from_utf8(file.data[at(b'<') + 1..at(b'>')].to_vec()).unwrap()
}

impl TextRecognizer for Reader {
    fn recognize(&self, file: ScannedFile) -> RecognizedText {
        let words = words(&file);
        self.seen.borrow_mut().push(words.clone());
        RecognizedText::Text(words)
    }
}

/// A recognizer made of a function.
struct With<F>(F);

impl<F: Fn(ScannedFile) -> RecognizedText> TextRecognizer for With<F> {
    fn recognize(&self, file: ScannedFile) -> RecognizedText {
        (self.0)(file)
    }
}

/// A core with one account.
struct Fixture {
    /// The data directory.
    dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The account.
    account: AccountId,
    /// Its Inbox.
    inbox: MailboxId,
}

impl Fixture {
    /// An empty core.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("reader@rimu.example", "Reader").unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        Self { dir, core, account, inbox }
    }

    /// Store and index a message.
    ///
    /// Inputs: its mailbox, its number (its UID; a higher one is newer) and
    /// its files. Returns its id.
    fn message_in(&self, mailbox: MailboxId, number: u32, files: &[File]) -> DocId {
        let raw = format!(
            "Message-ID: <{number}@x>\r\nFrom: a@example.com\r\nSubject: Papers {number}\r\n\
             Date: {number} Jan 2026 10:00:00 +0000\r\nMIME-Version: 1.0\r\n{}",
            body(files)
        );
        self.store(mailbox, number, raw.as_bytes())
    }

    /// As [`Fixture::message_in`], in the Inbox.
    fn message(&self, number: u32, files: &[File]) -> DocId {
        self.message_in(self.inbox, number, files)
    }

    /// Store and index raw bytes. Returns the message's id.
    fn store(&self, mailbox: MailboxId, uid: u32, raw: &[u8]) -> DocId {
        let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
        let id = self.core.ingest(&location, raw).unwrap().doc_id;
        self.index();
        id
    }

    /// Index everything that waits.
    fn index(&self) {
        while self.core.index_pending(10).unwrap() > 0 {}
    }

    /// The messages a search finds.
    fn found(&self, query: &str) -> HashSet<DocId> {
        self.core.search(query, 50, 0).unwrap().rows.iter().map(|row| row.summary.doc_id).collect()
    }

    /// One step of the background loop.
    fn step(&self, recognizer: &dyn TextRecognizer) -> RecognizeStep {
        self.core.recognize_step(recognizer, 100).unwrap()
    }
}

/// How many rows a table of a core's store has. Inputs: the core's
/// directory and the table.
fn rows(dir: &Path, table: &str) -> i64 {
    let path = find(dir, "sqlite").or_else(|| find(dir, "db")).expect("the store's database");
    let conn = rusqlite::Connection::open(path).unwrap();
    conn.query_row(&format!("SELECT count(*) FROM {table}"), [], |row| row.get(0)).unwrap()
}

/// The first file with an extension in a directory or below it.
fn find(dir: &Path, extension: &str) -> Option<std::path::PathBuf> {
    let entries: Vec<_> = std::fs::read_dir(dir).unwrap().map(|entry| entry.unwrap().path()).collect();
    let here = entries.iter().find(|path| path.is_file() && path.extension().is_some_and(|e| e == extension));
    here.cloned().or_else(|| entries.iter().filter(|path| path.is_dir()).find_map(|path| find(path, extension)))
}

#[test]
fn a_word_found_only_in_a_scan_is_found_and_highlighted() {
    let f = Fixture::new();
    let photo = f.message(1, &[page("invoice for the zebra enclosure")]);
    let pdf = f.message(2, &[scanned_pdf("lease of the walrus pool")]);
    assert!(f.found("zebra").is_empty(), "indexing does not wait");
    assert_eq!(f.core.waiting_scans().unwrap(), 2);

    let reader = Reader::default();
    let step = f.step(&reader);
    assert_eq!(step, RecognizeStep { looked_at: 2, recognized: 2, interrupted: false, remaining: 0 });
    assert_eq!(reader.take(), ["lease of the walrus pool", "invoice for the zebra enclosure"], "the newest first");
    assert_eq!((f.found("zebra"), f.found("walrus")), (HashSet::from([photo]), HashSet::from([pdf])));

    let page = f.core.search("zebra", 10, 0).unwrap();
    let text: String = page.rows[0].snippet.iter().map(|piece| piece.text.as_str()).collect();
    assert!(text.contains("invoice for the zebra enclosure"), "{text}");
    let highlighted: Vec<_> = page.rows[0].snippet.iter().filter(|piece| piece.hl).map(|p| p.text.as_str()).collect();
    assert_eq!(highlighted, ["zebra"]);
    assert_eq!(f.step(&reader), RecognizeStep::default(), "nothing is left");
}

#[test]
fn the_recognizer_is_told_what_it_gets() {
    let f = Fixture::new();
    let renamed = File { mime: "application/octet-stream", name: "IMG_1.JPG", ..page("a") };
    f.message(1, &[renamed.clone(), scanned_pdf("b")]);
    let files = RefCell::new(Vec::new());
    f.step(&With(|file| {
        files.borrow_mut().push(file);
        RecognizedText::NothingFound
    }));
    let files = files.into_inner();
    assert_eq!((files[0].kind, files[0].mime, &files[0].data), (ScanKind::Picture, "image/png", &renamed.data));
    assert_eq!((files[1].kind, files[1].mime), (ScanKind::Pdf, "application/pdf"));
    assert_eq!((files[0].max_pages, files[0].max_characters), (30, 200_000));
}

#[test]
fn one_file_in_several_messages_is_read_once() {
    let f = Fixture::new();
    let first = f.message(1, &[page("zebra")]);
    let second = f.message(2, &[page("zebra"), page("walrus")]);
    let reader = Reader::default();
    f.step(&reader);
    assert_eq!(reader.take(), ["zebra", "walrus"]);
    assert_eq!(f.found("zebra"), HashSet::from([first, second]));
    let third = f.message(3, &[page("zebra")]);
    f.step(&reader);
    assert!(reader.take().is_empty());
    assert_eq!(f.found("zebra"), HashSet::from([first, second, third]));
}

#[test]
fn indexing_again_keeps_the_text_without_reading_again() {
    let f = Fixture::new();
    let id = f.message(1, &[page("zebra")]);
    let reader = Reader::default();
    f.step(&reader);
    f.core.store().reset_indexed().unwrap();
    f.index();
    assert_eq!(f.found("zebra"), HashSet::from([id]));
    f.step(&reader);
    assert_eq!(reader.take(), ["zebra"], "once");
}

/// Correcting what a row says of a message's text leaves its files alone:
/// what was read in them, and how often a bad one was tried. When the files
/// are listed anew, what hung on the old rows goes.
#[test]
fn a_corrected_preview_keeps_what_was_read_in_the_files() {
    const LISTED: &str = include_str!("../../rimu-store/migrations/0086_tags_in_previews.sql");
    for (file_was, tables, again) in
        [("scan.png", (2, 2), vec![]), ("old.png", (0, 0), vec!["zebra", "damaged", "damaged"])]
    {
        let f = Fixture::new();
        let raw = format!(
            "Message-ID: <1@x>\r\nFrom: a@example.com\r\nSubject: Papers\r\nDate: 1 Jan 2026 10:00:00 +0000\r\n\
             MIME-Version: 1.0\r\n{}",
            body(&[page("zebra"), picture("damaged", 1200, 1601)]).replace("see attached", "See<br>attached")
        );
        let id = f.store(f.inbox, 1, raw.as_bytes());
        let given = RefCell::new(Vec::new());
        let recognizer = With(|file: ScannedFile| {
            given.borrow_mut().push(words(&file));
            match words(&file).as_str() {
                "damaged" => RecognizedText::Failed,
                other => RecognizedText::Text(other.to_string()),
            }
        });
        assert_eq!(f.step(&recognizer).remaining, 0);
        f.index();
        assert_eq!(
            (f.found("zebra").len(), given.take()),
            (1, vec!["zebra".into(), "damaged".into(), "damaged".into()])
        );

        // As an earlier version listed it.
        let conn = rusqlite::Connection::open(f.dir.path().join("store").join("rimu.db")).unwrap();
        conn.execute("UPDATE message SET preview = 'See<br>attached'", []).unwrap();
        conn.execute("UPDATE attachment SET filename = ?1, content_id = 'old' WHERE ord = 0", [file_was]).unwrap();
        conn.execute_batch(LISTED).unwrap();
        assert_eq!(f.core.repair_garbled_text_step(10).unwrap().corrected, 1);
        assert_eq!(f.core.store().summaries(&[id]).unwrap()[0].preview, "See attached");
        assert_eq!((rows(f.dir.path(), "scan"), rows(f.dir.path(), "recognized_text")), tables, "{file_was}");
        let ids = "SELECT count(*) FROM attachment WHERE content_id = 'old'";
        assert_eq!(conn.query_row(ids, [], |row| row.get::<_, i64>(0)).unwrap(), 0, "the rows are right: {file_was}");

        f.index();
        assert_eq!(f.found("zebra").len(), usize::from(again.is_empty()), "{file_was}");
        f.step(&recognizer);
        assert_eq!(given.take(), again, "{file_was}");
        f.index();
        assert_eq!(f.found("zebra"), HashSet::from([id]), "{file_was}");
    }
}

#[test]
fn work_goes_on_after_a_restart() {
    let Fixture { dir, core, inbox, account } = Fixture::new();
    let f = Fixture { dir, core, inbox, account };
    for number in 1..=3 {
        f.message(number, &[page(&format!("animal{number}"))]);
    }
    let reader = Reader::default();
    assert_eq!(f.core.recognize_step(&reader, 1).unwrap().remaining, 2);
    let Fixture { dir, core, inbox, account } = f;
    drop(core);
    let core = Core::open(dir.path()).unwrap();
    let f = Fixture { dir, core, inbox, account };
    assert_eq!(f.core.waiting_scans().unwrap(), 2);
    f.step(&reader);
    assert_eq!(reader.take(), ["animal3", "animal2", "animal1"]);
    assert_eq!(f.found("animal1 OR animal2 OR animal3").len(), 3);
}

/// The recognizer takes the app down (here: it panics) at one file. After
/// the next start the other files come first, and after the second time the
/// file is left alone.
#[test]
fn a_file_that_ends_the_app_does_not_end_it_for_ever() {
    let mut f = Fixture::new();
    f.message(1, &[page("zebra")]);
    f.message(2, &[page("bomb")]);
    let given = RefCell::new(Vec::new());
    let recognizer = With(|file: ScannedFile| {
        let words = words(&file);
        given.borrow_mut().push(words.clone());
        assert_ne!(words, "bomb", "the app ends here");
        RecognizedText::Text(words)
    });
    let mut crashes = 0;
    for _ in 0..4 {
        crashes += usize::from(catch_unwind(AssertUnwindSafe(|| f.step(&recognizer))).is_err());
        let Fixture { dir, core, inbox, account } = f;
        drop(core);
        let core = Core::open(dir.path()).unwrap();
        f = Fixture { dir, core, inbox, account };
    }
    assert_eq!((crashes, given.into_inner()), (2, vec!["bomb".to_string(), "zebra".into(), "bomb".into()]));
    f.index();
    assert_eq!((f.found("zebra").len(), f.core.waiting_scans().unwrap()), (1, 0));
}

#[test]
fn a_failed_file_is_tried_once_more_after_the_others() {
    let f = Fixture::new();
    f.message(1, &[page("zebra")]);
    f.message(2, &[page("damaged")]);
    let given = RefCell::new(Vec::new());
    let recognizer = With(|file: ScannedFile| {
        given.borrow_mut().push(words(&file));
        match words(&file).as_str() {
            "damaged" => RecognizedText::Failed,
            other => RecognizedText::Text(other.to_string()),
        }
    });
    let step = f.step(&recognizer);
    assert_eq!(step, RecognizeStep { looked_at: 3, recognized: 1, interrupted: false, remaining: 0 });
    assert_eq!(given.into_inner(), ["damaged", "zebra", "damaged"]);
}

#[test]
fn an_interrupted_file_is_the_next_one_again() {
    let f = Fixture::new();
    f.message(1, &[page("zebra")]);
    f.message(2, &[page("walrus")]);
    for _ in 0..5 {
        let step = f.step(&With(|file: ScannedFile| {
            assert_eq!(words(&file), "walrus");
            RecognizedText::TryAgain
        }));
        assert_eq!(step, RecognizeStep { looked_at: 1, recognized: 0, interrupted: true, remaining: 2 });
    }
    let reader = Reader::default();
    f.step(&reader);
    assert_eq!(reader.take(), ["walrus", "zebra"]);
}

/// While a file is being read the store and the index are free, a second
/// step does nothing, and the text of a message deleted meanwhile is
/// dropped.
#[test]
fn a_message_deleted_while_its_scan_is_read_leaves_nothing() {
    let f = Fixture::new();
    let deleted = f.message(1, &[page("zebra")]);
    let step = f.step(&With(|file| {
        assert_eq!(f.step(&Reader::default()), RecognizeStep { remaining: 1, ..Default::default() });
        f.core.store().remove_copy(f.inbox, 1).unwrap();
        assert_eq!(f.core.purge_deleted(f.account).unwrap(), [deleted]);
        f.message(2, &[]);
        RecognizedText::Text(words(&file))
    }));
    assert_eq!((step.recognized, step.remaining), (1, 0));
    f.index();
    assert!(f.found("zebra").is_empty());
    assert_eq!((rows(f.dir.path(), "scan"), rows(f.dir.path(), "recognized_text")), (0, 0));
}

#[test]
fn the_text_stays_while_a_message_has_the_file() {
    let f = Fixture::new();
    f.message(1, &[page("zebra")]);
    let other = f.message(2, &[page("zebra")]);
    f.step(&Reader::default());
    f.core.store().remove_copy(f.inbox, 1).unwrap();
    f.core.purge_deleted(f.account).unwrap();
    assert_eq!(f.found("zebra"), HashSet::from([other]));
    assert_eq!(rows(f.dir.path(), "recognized_text"), 1);
    f.core.store().remove_copy(f.inbox, 2).unwrap();
    f.core.purge_deleted(f.account).unwrap();
    assert_eq!(rows(f.dir.path(), "recognized_text"), 0);
}

#[test]
fn trash_and_spam_wait_until_they_are_moved_out() {
    let f = Fixture::new();
    let trash = f.core.store().upsert_mailbox(f.account, "Trash", Some(MailboxRole::Trash)).unwrap();
    let spam = f.core.store().upsert_mailbox(f.account, "Spam", Some(MailboxRole::Junk)).unwrap();
    let restored = f.message_in(trash, 1, &[page("zebra")]);
    f.message_in(spam, 2, &[page("walrus")]);
    let reader = Reader::default();
    assert_eq!(f.step(&reader), RecognizeStep::default());
    let copy = Location { mailbox: f.inbox, uid: 9, flags: Flags::default(), modseq: None };
    f.core.store().link_copy(&copy, restored).unwrap();
    f.core.store().remove_copy(trash, 1).unwrap();
    f.step(&reader);
    assert_eq!(reader.take(), ["zebra"]);
    assert_eq!(f.found("zebra"), HashSet::from([restored]));
}

#[test]
fn small_and_repeated_pictures_are_not_read() {
    let f = Fixture::new();
    let logo = File { inline: true, ..page("logo") };
    for number in 1..=4 {
        f.message(number, std::slice::from_ref(&logo));
    }
    let mut tiny = page("tiny");
    tiny.data.truncate(2_000);
    let fake = File { data: vec![b'x'; 20_000], ..page("") };
    f.message(5, &[picture("banner", 2000, 100), picture("icon", 300, 300), tiny, fake]);
    // Attached and not shown in the text, the same picture is no signature.
    f.message(6, &[page("form")]);
    let mut photo = File { inline: true, ..page("photo") };
    photo.data.push(0);
    f.message(7, &[photo]);
    let reader = Reader::default();
    let step = f.step(&reader);
    assert_eq!(reader.take(), ["photo", "form"]);
    assert_eq!((step.looked_at, step.remaining), (9, 0));
}

/// An encrypted message with files, for the key of the crypto fixtures.
fn encrypted(files: &[File]) -> Vec<u8> {
    let forge = forge::Forge::new(pgp::composed::KeyType::Ed25519Legacy);
    let armored = forge.signed_and_encrypted(body(files).as_bytes(), READER_KEY).replace("\r\n", "\n");
    format!(
        "Message-ID: <secret@x>\r\nFrom: a@example.com\r\nSubject: ...\r\nDate: 1 Jan 2026 10:00:00 +0000\r\n\
         MIME-Version: 1.0\r\nContent-Type: multipart/encrypted; protocol=\"application/pgp-encrypted\"; \
         boundary=\"e\"\r\n\r\n--e\r\nContent-Type: application/pgp-encrypted\r\n\r\nVersion: 1\r\n\
         --e\r\nContent-Type: application/octet-stream\r\n\r\n{}\r\n--e--\r\n",
        armored.replace('\n', "\r\n")
    )
    .into_bytes()
}

#[test]
fn encrypted_mail_is_read_only_while_it_may_be_searched() {
    let f = Fixture::new();
    assert!(f.core.set_pgp_secret_key(f.account, Some(READER_KEY)));
    let id = f.store(f.inbox, 1, &encrypted(&[page("zebra")]));
    let reader = Reader::default();
    assert_eq!((f.core.waiting_scans().unwrap(), f.step(&reader)), (0, RecognizeStep::default()));

    f.core.set_search_encrypted_mail(true).unwrap();
    f.index();
    assert_eq!(f.core.waiting_scans().unwrap(), 1);
    // The key goes missing: the message waits and holds up nothing.
    f.core.set_pgp_secret_key(f.account, None);
    let other = f.message(2, &[page("walrus")]);
    assert_eq!(f.step(&reader), RecognizeStep { looked_at: 2, recognized: 1, interrupted: false, remaining: 1 });
    assert_eq!(f.step(&reader).looked_at, 0);
    assert_eq!((reader.take(), f.found("walrus")), (vec!["walrus".to_string()], HashSet::from([other])));
    assert!(f.core.set_pgp_secret_key(f.account, Some(READER_KEY)));
    f.step(&reader);
    assert_eq!((reader.take(), f.found("zebra")), (vec!["zebra".to_string()], HashSet::from([id])));

    f.core.set_search_encrypted_mail(false).unwrap();
    f.index();
    assert!(f.found("zebra").is_empty());
    assert_eq!((rows(f.dir.path(), "scan"), rows(f.dir.path(), "recognized_text")), (1, 1), "only the other message's");
    assert_eq!(f.step(&reader), RecognizeStep::default());
}

#[test]
fn search_turned_off_while_an_encrypted_scan_is_read_leaves_nothing() {
    let f = Fixture::new();
    assert!(f.core.set_pgp_secret_key(f.account, Some(READER_KEY)));
    f.core.set_search_encrypted_mail(true).unwrap();
    f.store(f.inbox, 1, &encrypted(&[page("zebra")]));
    let step = f.step(&With(|file| {
        f.core.set_search_encrypted_mail(false).unwrap();
        RecognizedText::Text(words(&file))
    }));
    assert_eq!((step.recognized, step.remaining), (1, 0));
    f.index();
    assert!(f.found("zebra").is_empty());
    assert_eq!((rows(f.dir.path(), "scan"), rows(f.dir.path(), "recognized_text")), (0, 0));
}

/// The migration, which cannot call `rimu-extract`, puts at least the
/// attachments into the queue that indexing would.
#[test]
fn the_migration_agrees_with_the_rules() {
    let mimes = [
        "image/jpeg",
        "image/jpg",
        "image/pjpeg",
        "image/png",
        "image/x-png",
        "image/gif",
        "image/webp",
        "image/tiff",
        "image/tif",
        "image/x-tiff",
        "image/heic",
        "image/heif",
        "image/bmp",
        "image/x-bmp",
        "image/x-ms-bmp",
        "image/svg+xml",
        "application/pdf",
        "application/x-pdf",
        "application/octet-stream",
        "text/plain",
        "",
    ];
    let names = [
        "", "a.JPG", "a.jpeg", "a.png", "a.gif", "a.webp", "a.tif", "a.tiff", "a.heic", "a.heif", "a.bmp", "a.PDF",
        "a.txt", "pdf",
    ];
    let conn = rusqlite::Connection::open_in_memory().unwrap();
    conn.execute_batch(
        "CREATE TABLE message (id INTEGER PRIMARY KEY, date INTEGER, indexed INTEGER NOT NULL DEFAULT 1);
         CREATE TABLE attachment (message_id INTEGER, ord INTEGER, filename TEXT, mime TEXT, size INTEGER,
                                  inline INTEGER DEFAULT 0, content_id TEXT, PRIMARY KEY (message_id, ord));",
    )
    .unwrap();
    let mut expected = Vec::new();
    for mime in mimes {
        for name in names {
            for size in [0u64, 1, 10_239, 10_240, 30 << 20, (30 << 20) + 1] {
                let name = Some(name).filter(|name| !name.is_empty());
                conn.execute("INSERT INTO message (date) VALUES (1)", []).unwrap();
                let id = conn.last_insert_rowid();
                conn.execute(
                    "INSERT INTO attachment (message_id, ord, filename, mime, size) VALUES (?1, 0, ?2, ?3, ?4)",
                    rusqlite::params![id, name, mime, size as i64],
                )
                .unwrap();
                if let Some(kind) = scan_kind(mime, name).filter(|&kind| scan_size_fits(kind, size)) {
                    expected.push((id, kind == ScanKind::Pdf, format!("{mime} {name:?} {size}")));
                }
            }
        }
    }
    conn.execute_batch(include_str!("../../rimu-store/migrations/0063_scans.sql")).unwrap();
    assert!(!expected.is_empty());
    for (id, is_pdf, what) in expected {
        let check_text: Option<bool> =
            conn.query_row("SELECT max(check_text) FROM scan WHERE message_id = ?1", [id], |row| row.get(0)).unwrap();
        // The mark means nothing for a picture.
        assert!(check_text.is_some_and(|check_text| check_text || !is_pdf), "{what}");
    }
}
