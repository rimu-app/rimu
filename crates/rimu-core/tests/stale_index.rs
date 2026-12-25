//! Messages whose text changed after they were indexed: neither search may
//! use what it holds of the old text, however the change went.

#![cfg(unix)]

use std::os::unix::fs::PermissionsExt;
use std::path::Path;

use rimu_core::Core;
use rimu_embed::{Embedder, HashEmbedder, VectorStore};
use rimu_model::DocId;
use rimu_store::{ContentHash, Flags, Location, MailboxId, MailboxRole};

const READER: &str = "reader@rimu.example";
const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");
/// An encrypted message about euros.
const PGP_ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted.eml");
/// A word that only the inside of [`PGP_ENCRYPTED`] has.
const INSIDE: &str = "euros";

/// Open the core in a directory with the reader's key, with or without
/// search by meaning.
fn open(dir: &Path, with_embedder: bool) -> Core {
    let core = if with_embedder {
        Core::open_with_embedder(dir, Box::new(HashEmbedder::new(64))).unwrap()
    } else {
        Core::open(dir).unwrap()
    };
    if let Some(account) = core.store().accounts().unwrap().first() {
        assert!(core.set_pgp_secret_key(account.id, Some(READER_KEY)));
    }
    core
}

/// Store a message in a mailbox. Returns its id.
fn store(core: &Core, mailbox: MailboxId, uid: u32, raw: &[u8]) -> DocId {
    core.ingest(&Location { mailbox, uid, flags: Flags::default(), modseq: None }, raw).unwrap().doc_id
}

/// Index and embed everything that waits.
fn settle(core: &Core) {
    while core.index_pending(10).unwrap() > 0 {}
    core.embed_pending(None).unwrap();
}

/// A closed store with the encrypted message, searchable by what is inside.
/// Returns its directory and the message.
fn searchable() -> (tempfile::TempDir, DocId) {
    let dir = tempfile::tempdir().unwrap();
    let core = open(dir.path(), true);
    let account = core.store().add_account(READER, "Reader").unwrap();
    assert!(core.set_pgp_secret_key(account, Some(READER_KEY)));
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    core.set_search_encrypted_mail(true).unwrap();
    let doc = store(&core, inbox, 1, PGP_ENCRYPTED);
    settle(&core);
    assert_eq!(found(&core), 1);
    assert_eq!(told(&core).len(), 8, "every one of the searches can tell it");
    drop(core);
    assert!(closeness(dir.path(), doc) > 0.2);
    (dir, doc)
}

/// How many messages a search for the word from inside counts, by word or by
/// meaning. When there is none, no search may say that word either.
fn found(core: &Core) -> usize {
    let page = core.search(INSIDE, 10, 0).unwrap();
    assert_eq!(page.total, page.rows.len());
    if page.total == 0 {
        assert_eq!(told(core), Vec::<String>::new());
    }
    page.total
}

/// The searches whose answer names the word from inside: a typing mistake in
/// it, its beginning and another form of it, alone, in a field and in a group.
fn told(core: &Core) -> Vec<String> {
    let queries = ["euroz", "eurso", "eur", "euro", "body:euroz", "body:eur", "(euroz OR nothing)", "euroz nothing"];
    let names_it = |query: &&str| {
        let page = core.search(query, 10, 0).unwrap();
        let marked = page.highlight;
        let words = [marked.subject, marked.sender, marked.body, marked.attachment_names].concat();
        words.iter().chain(page.corrections.iter().map(|c| &c.used)).any(|word| word == INSIDE)
    };
    queries.iter().filter(|query| names_it(query)).map(|query| query.to_string()).collect()
}

/// How close the stored vector of a message is to the word from inside. No
/// core may have the directory open.
fn closeness(dir: &Path, doc: DocId) -> f32 {
    let embedder = HashEmbedder::new(64);
    let vectors = VectorStore::open(&dir.join("vectors"), embedder.model_id(), embedder.dim()).unwrap();
    let found = vectors.search(&embedder.embed_query(INSIDE).unwrap(), 10, None);
    found.iter().find(|(id, _)| *id == doc).map_or(0.0, |(_, score)| *score)
}

/// Allow or forbid new files in the directory of an index.
fn set_writable(dir: &Path, index: &str, writable: bool) {
    let mode = if writable { 0o700 } else { 0o500 };
    std::fs::set_permissions(dir.join(index), std::fs::Permissions::from_mode(mode)).unwrap();
}

/// "Search encrypted mail" is turned off with or without the embedder, while
/// an index can or cannot be written, and the core goes on or is opened
/// again: from that moment nothing finds the message by what is inside, and
/// its vector is made again from what may be kept.
#[test]
fn nothing_from_inside_is_found_once_search_is_off() {
    for with_embedder in [true, false] {
        for fails in [None, Some("index"), Some("vectors")] {
            for restarts in [false, true] {
                let case = format!("embedder: {with_embedder}, fails: {fails:?}, restarts: {restarts}");
                let (dir, doc) = searchable();
                let mut core = open(dir.path(), with_embedder);
                if let Some(index) = fails {
                    set_writable(dir.path(), index, false);
                }
                // Also when an index cannot be written the choice itself holds.
                let _ = core.set_search_encrypted_mail(false);
                assert!(!core.search_encrypted_mail(), "{case}");
                assert_eq!(found(&core), 0, "{case}: at once");
                if with_embedder && fails.is_some() {
                    let _ = core.index_pending(10);
                    let _ = core.embed_step(10);
                    assert_eq!(found(&core), 0, "{case}: still not writable");
                }
                if let Some(index) = fails {
                    set_writable(dir.path(), index, true);
                }
                if restarts || !with_embedder {
                    if !with_embedder && !restarts {
                        // The words are put right before the vectors are in reach.
                        while core.index_pending(10).unwrap() > 0 {}
                    }
                    drop(core);
                    core = open(dir.path(), true);
                    assert_eq!(found(&core), 0, "{case}: after a restart");
                }
                while core.index_pending(10).unwrap() > 0 {}
                assert_eq!(core.embed_step(0).unwrap().remaining, 1, "{case}: waits for its new vector");
                settle(&core);
                assert_eq!(core.embed_step(0).unwrap().remaining, 0, "{case}");
                assert!(core.index_pending(10).unwrap() == 0 && core.embed_step(10).unwrap().embedded == 0, "{case}");
                assert!(core.search("subject:euros", 10, 0).unwrap().rows.is_empty(), "{case}");
                drop(core);
                assert!(closeness(dir.path(), doc) < 0.05, "{case}: {}", closeness(dir.path(), doc));
            }
        }
    }
}

/// The program ends right after the choice is stored, before any row or
/// index is changed.
#[test]
fn a_choice_that_was_only_stored_holds_after_a_restart() {
    let (dir, doc) = searchable();
    let core = open(dir.path(), true);
    core.store().set_setting_against_encrypted_text("search-encrypted-mail", "0").unwrap();
    drop(core);
    let core = Core::open_with_embedder(dir.path(), Box::new(HashEmbedder::new(64))).unwrap();
    assert_eq!(found(&core), 0);
    settle(&core);
    drop(core);
    assert!(closeness(dir.path(), doc) < 0.05);
}

/// What an embedding step read before the choice went off is not written
/// after it: here the step waits in the model while the choice changes.
#[test]
fn a_vector_that_was_being_made_is_not_kept() {
    use std::sync::mpsc::{channel, Receiver, Sender};
    use std::sync::Mutex;

    /// Stops in its first passage until it is let go.
    struct Pausing(HashEmbedder, Mutex<Option<(Sender<()>, Receiver<()>)>>);
    impl Embedder for Pausing {
        fn model_id(&self) -> &str {
            self.0.model_id()
        }
        fn dim(&self) -> usize {
            self.0.dim()
        }
        fn embed_passages(&self, texts: &[String]) -> anyhow::Result<Vec<Vec<f32>>> {
            if let Some((begun, go_on)) = self.1.lock().unwrap().take() {
                begun.send(()).unwrap();
                go_on.recv().unwrap();
            }
            self.0.embed_passages(texts)
        }
        fn embed_query(&self, text: &str) -> anyhow::Result<Vec<f32>> {
            self.0.embed_query(text)
        }
    }

    let (dir, doc) = searchable();
    std::fs::remove_dir_all(dir.path().join("vectors")).unwrap();
    let (begun, has_begun) = channel();
    let (let_go, go_on) = channel();
    let embedder = Pausing(HashEmbedder::new(64), Mutex::new(Some((begun, go_on))));
    let core = Core::open_with_embedder(dir.path(), Box::new(embedder)).unwrap();
    let account = core.store().accounts().unwrap()[0].id;
    assert!(core.set_pgp_secret_key(account, Some(READER_KEY)));
    std::thread::scope(|scope| {
        let step = scope.spawn(|| core.embed_step(10).unwrap());
        has_begun.recv().unwrap();
        core.set_search_encrypted_mail(false).unwrap();
        while core.index_pending(10).unwrap() > 0 {}
        let_go.send(()).unwrap();
        assert_eq!(step.join().unwrap().embedded, 0);
    });
    assert_eq!(core.embed_step(0).unwrap().remaining, 1);
    settle(&core);
    drop(core);
    assert!(closeness(dir.path(), doc) < 0.05);
}

/// What the user does while something cannot be read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Meanwhile {
    /// Turn "Search encrypted mail" off.
    OptsOut,
    /// Remove the account.
    RemovesTheAccount,
    /// Nothing that concerns the message.
    Nothing,
}

/// Something of the data directory cannot be read when the core is opened
/// without the embedder, and can be later: what the user chose meanwhile
/// holds for it all the same, whether the program was started again before
/// or after, and what they did not touch is still there.
#[test]
fn what_cannot_be_read_at_opening_is_not_taken_for_empty() {
    let set_mode = |path: &Path, mode| std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode)).unwrap();
    for (unreadable, readable_mode) in
        [("vectors", 0o700), ("vectors/vectors.seg", 0o600), ("index", 0o700), ("store/messages", 0o700)]
    {
        for meanwhile in [Meanwhile::OptsOut, Meanwhile::RemovesTheAccount, Meanwhile::Nothing] {
            for restarts in [false, true] {
                let case = format!("{unreadable}, {meanwhile:?}, restarts: {restarts}");
                let (dir, doc) = searchable();
                let path = dir.path().join(unreadable);
                set_mode(&path, 0o000);
                let mut opened = Core::open(dir.path()).ok();
                assert_eq!(opened.is_none(), unreadable == "index", "{case}: no index is made in place of one");
                if opened.is_none() {
                    set_mode(&path, readable_mode);
                    opened = Some(open(dir.path(), false));
                }
                let core = opened.unwrap();
                match meanwhile {
                    Meanwhile::OptsOut => {
                        let _ = core.set_search_encrypted_mail(false);
                        assert!(!core.search_encrypted_mail(), "{case}");
                        let row = core.store().summaries(&[doc]).unwrap().remove(0);
                        assert!(!format!("{row:?}").contains(INSIDE), "{case}: {row:?}");
                    }
                    Meanwhile::RemovesTheAccount => {
                        core.remove_account(core.store().accounts().unwrap()[0].id).unwrap();
                    }
                    Meanwhile::Nothing => {}
                }
                let expected = usize::from(meanwhile == Meanwhile::Nothing);
                assert_eq!(found(&core), expected, "{case}: at once");
                let _ = core.index_pending(10);
                drop(core);
                if restarts {
                    let core = open(dir.path(), false);
                    let _ = core.index_pending(10);
                    assert_eq!(found(&core), expected, "{case}: after a restart");
                }
                set_mode(&path, readable_mode);
                let core = open(dir.path(), true);
                assert_eq!(found(&core), expected, "{case}: once it can be read");
                core.relist_encrypted_mail().unwrap();
                settle(&core);
                let by_word = core.search(INSIDE, 10, 0).unwrap().rows.iter().filter(|row| !row.meaning_only).count();
                assert_eq!(by_word, expected, "{case}: indexed again");
                drop(core);
                let close = closeness(dir.path(), doc);
                assert_eq!(close > 0.2, meanwhile == Meanwhile::Nothing, "{case}: {close}");
            }
        }
    }
}

/// Change the closed or open store of a data directory behind the core's back.
fn behind_the_back(dir: &Path, statements: &str) {
    rusqlite::Connection::open(dir.join("store").join("rimu.db")).unwrap().execute_batch(statements).unwrap();
}

/// Look at every message of which it is not known what may be shown.
/// Returns how many were found encrypted and how many could not be read.
fn look(core: &Core) -> (usize, usize) {
    let look = core.look_through_stored_mail(std::time::Duration::ZERO).unwrap();
    (look.found, look.unreadable)
}

/// Nothing that is written after a message was stored can leave it without
/// its mark: here every later change of the mark fails.
#[test]
fn an_encrypted_message_is_never_stored_without_its_mark() {
    for restarts in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let mut core = open(dir.path(), true);
        let account = core.store().add_account(READER, "Reader").unwrap();
        assert!(core.set_pgp_secret_key(account, Some(READER_KEY)));
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        core.set_search_encrypted_mail(true).unwrap();
        behind_the_back(
            dir.path(),
            "CREATE TRIGGER no_mark BEFORE UPDATE OF encrypted ON message BEGIN SELECT raise(ABORT, 'no'); END;",
        );
        let at = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let _ = core.ingest(&at, PGP_ENCRYPTED);
        behind_the_back(dir.path(), "DROP TRIGGER no_mark");
        settle(&core);
        assert_eq!(found(&core), 1);
        if restarts {
            drop(core);
            core = open(dir.path(), true);
        }
        core.set_search_encrypted_mail(false).unwrap();
        assert_eq!(found(&core), 0, "restarts: {restarts}");
    }
}

/// An earlier version left an encrypted message without its mark: turning
/// the search off holds for it before it was looked at, while it cannot be
/// read, and when that version turned it off itself; one look puts it right.
#[test]
fn an_unmarked_message_of_an_earlier_version_is_found_and_put_right() {
    let unmark = "UPDATE message SET encrypted = 0, encryption_known = 0";
    for looks_first in [true, false] {
        for unreadable in [false, true] {
            for restarts in [false, true] {
                let case = format!("looks first: {looks_first}, unreadable: {unreadable}, restarts: {restarts}");
                let (dir, doc) = searchable();
                behind_the_back(dir.path(), unmark);
                let messages = dir.path().join("store").join("messages");
                let set_readable = |readable: bool| {
                    let mode = std::fs::Permissions::from_mode(if readable { 0o700 } else { 0o000 });
                    std::fs::set_permissions(&messages, mode).unwrap();
                };
                let mut core = open(dir.path(), true);
                set_readable(!unreadable);
                if looks_first {
                    assert_eq!(look(&core), if unreadable { (0, 1) } else { (1, 0) }, "{case}");
                    let is_known = core.store().encrypted_messages().unwrap() == [doc];
                    assert_eq!(is_known, !unreadable, "{case}");
                }
                core.set_search_encrypted_mail(false).unwrap();
                assert_eq!(found(&core), 0, "{case}: at once");
                if restarts {
                    drop(core);
                    core = open(dir.path(), true);
                    assert_eq!(found(&core), 0, "{case}: after a restart");
                }
                set_readable(true);
                look(&core);
                assert_eq!(core.store().encrypted_messages().unwrap(), [doc], "{case}");
                assert_eq!(look(&core), (0, 0), "{case}: once");
                let row = core.store().summaries(&[doc]).unwrap().remove(0);
                assert_eq!(row.preview, rimu_core::ENCRYPTED_PREVIEW, "{case}");
                settle(&core);
                assert!(core.search("subject:euros", 10, 0).unwrap().rows.is_empty(), "{case}");
                drop(core);
                assert!(closeness(dir.path(), doc) < 0.05, "{case}");
            }
        }
    }

    // The earlier version turned it off and passed the message over.
    let (dir, doc) = searchable();
    behind_the_back(dir.path(), unmark);
    behind_the_back(dir.path(), "UPDATE setting SET value = '0' WHERE name = 'search-encrypted-mail'");
    let core = open(dir.path(), true);
    assert_eq!(core.store().encrypted_messages().unwrap(), [doc], "looked at when the core was opened");
    assert_eq!(found(&core), 0);
    settle(&core);
    drop(core);
    assert!(closeness(dir.path(), doc) < 0.05);
}

/// The file of an unmarked encrypted message is missing, damaged or holds
/// another message, which is not encrypted: that says nothing about the
/// message, which is looked at again once its file is good, downloaded by
/// sync or put back by other means.
#[test]
fn a_bad_file_does_not_tell_whether_its_message_is_encrypted() {
    const PLAIN: &[u8] = b"Message-ID: <plain@x>\r\nSubject: Lunch\r\n\r\nSoup\r\n";
    let file_of = |dir: &Path, raw: &[u8]| {
        let hex = ContentHash::of(raw).to_hex();
        dir.join("store/messages").join(&hex[0..2]).join(&hex[2..4]).join(format!("{hex}.eml.zst"))
    };
    for bad in ["missing", "damaged", "another message"] {
        for downloaded in [true, false] {
            let case = format!("{bad}, downloaded: {downloaded}");
            let (dir, doc) = searchable();
            let core = open(dir.path(), true);
            let account = core.store().accounts().unwrap()[0].id;
            let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
            store(&core, inbox, 2, PLAIN);
            settle(&core);
            drop(core);
            behind_the_back(dir.path(), "UPDATE message SET encrypted = 0, encryption_known = 0");
            let file = file_of(dir.path(), PGP_ENCRYPTED);
            let good = std::fs::read(&file).unwrap();
            match bad {
                "missing" => std::fs::remove_file(&file).unwrap(),
                "damaged" => std::fs::write(&file, b"damaged").unwrap(),
                _ => std::fs::write(&file, std::fs::read(file_of(dir.path(), PLAIN)).unwrap()).unwrap(),
            }

            let mut core = open(dir.path(), true);
            assert_eq!(look(&core), (0, 1), "{case}");
            assert!(core.store().encrypted_messages().unwrap().is_empty(), "{case}");
            assert_eq!(core.store().copies_to_download_again(inbox).unwrap(), [1], "{case}");
            if downloaded {
                assert_eq!(store(&core, inbox, 1, PGP_ENCRYPTED), doc, "{case}");
            } else {
                drop(core);
                std::fs::write(&file, good).unwrap();
                core = open(dir.path(), true);
                assert_eq!(look(&core), (1, 0), "{case}");
            }
            assert_eq!(core.store().encrypted_messages().unwrap(), [doc], "{case}");
            settle(&core);
            assert_eq!(found(&core), 1, "{case}: search is still on");
            core.set_search_encrypted_mail(false).unwrap();
            settle(&core);
            assert_eq!(core.search("subject:studio", 10, 0).unwrap().total, 0, "{case}");
            let row = core.store().summaries(&[doc]).unwrap().remove(0);
            assert_eq!((row.subject.as_str(), row.preview.as_str()), ("...", rimu_core::ENCRYPTED_PREVIEW), "{case}");
            drop(core);
            assert!(closeness(dir.path(), doc) < 0.05, "{case}");
        }
    }
}
