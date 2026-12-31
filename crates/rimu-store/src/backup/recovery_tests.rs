//! Tests of recovery: databases damaged in several ways, and recoveries
//! stopped at each step.

use std::io::{Seek, SeekFrom, Write};

use super::super::fixture::{comparable, full_store, raw, receive, NOW};
use super::super::omissions::LostFile;
use super::super::restore::ID_MARGIN;
use super::super::summary::Counts;
use super::*;
use crate::{MailboxRole, OutboxState, SaveTemplate, StoreProblem, TemplateId};

/// The places of a recovery inside one directory.
pub(in super::super) fn places(dir: &Path) -> RecoveryPlaces {
    RecoveryPlaces {
        store: dir.join("store"),
        backups: dir.join("backups"),
        damaged: dir.join("damaged"),
        derived: vec![dir.join("index"), dir.join("vectors")],
    }
}

/// Why a store does not open.
fn problem(store: &Path) -> Option<StoreProblem> {
    Store::open(store).err().and_then(|error| error.problem())
}

/// Overwrite the first page of a table.
///
/// Inputs: the store, which is closed first, its directory and the table.
pub(in super::super) fn spoil_table(store: Store, dir: &Path, table: &str) {
    spoil_tables(store, dir, &[table]);
}

/// Overwrite the first page of each of several tables.
///
/// Inputs: the store, which is closed first, its directory and the tables.
pub(in super::super) fn spoil_tables(store: Store, dir: &Path, tables: &[&str]) {
    let pages: Vec<(i64, i64)> = store
        .read(|conn| {
            let size = conn.query_row("PRAGMA page_size", [], |r| r.get(0))?;
            let mut stmt = conn.prepare("SELECT rootpage FROM sqlite_master WHERE name = ?1")?;
            let roots = tables.iter().map(|table| stmt.query_row([table], |r| Ok((r.get(0)?, size))));
            Ok(roots.collect::<rusqlite::Result<_>>()?)
        })
        .unwrap();
    store.close().unwrap();
    let mut file = std::fs::OpenOptions::new().write(true).open(dir.join(DB_NAME)).unwrap();
    for (root, size) in pages {
        file.seek(SeekFrom::Start(((root - 1) * size) as u64)).unwrap();
        file.write_all(&vec![0xAA; size as usize]).unwrap();
    }
}

/// Overwrite a page in the middle of a table, so that the rows at both ends of
/// it can be read.
///
/// Inputs: the store, which is closed first, its directory and the table, which
/// needs more than two pages of rows.
pub(in super::super) fn spoil_middle(store: Store, dir: &Path, table: &str) {
    let (page, size): (u64, u64) = store
        .read(|conn| {
            let sql = "SELECT pageno, pgsize FROM dbstat WHERE name = ?1 AND pagetype = 'leaf' ORDER BY path";
            let mut stmt = conn.prepare(sql)?;
            let pages =
                stmt.query_map([table], |row| Ok((row.get::<_, i64>(0)? as u64, row.get::<_, i64>(1)? as u64)))?;
            let pages = pages.collect::<rusqlite::Result<Vec<_>>>()?;
            assert!(pages.len() > 2, "{table}: {pages:?}");
            Ok(pages[pages.len() / 2])
        })
        .unwrap();
    store.close().unwrap();
    let mut file = std::fs::OpenOptions::new().write(true).open(dir.join(DB_NAME)).unwrap();
    file.seek(SeekFrom::Start((page - 1) * size)).unwrap();
    file.write_all(&vec![0xAA; size as usize]).unwrap();
}

/// Everything under a directory: paths with contents.
fn contents(dir: &Path) -> Vec<(PathBuf, Vec<u8>)> {
    let mut found = Vec::new();
    for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = entry.path();
        if path.is_dir() {
            found.extend(contents(&path));
        } else {
            found.push((path.clone(), std::fs::read(&path).unwrap()));
        }
    }
    found.sort();
    found
}

/// A page in a table of mail is bad: nothing that is only here is lost, and
/// no backup is needed.
#[test]
fn damaged_mail_costs_no_local_data() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    let expected = comparable(&store);
    std::fs::create_dir_all(&places.derived[0]).unwrap();
    spoil_table(store, &places.store, "mailbox_message");
    assert_eq!(problem(&places.store), Some(StoreProblem::Damaged));
    let damaged = std::fs::read(places.store.join(DB_NAME)).unwrap();

    let report = recover(&places, NOW).unwrap();
    assert!(report.salvaged_all && report.from_backup.is_none(), "{report:?}");
    assert!(report.lost.is_empty(), "{report:?}");
    assert_eq!(report.kept_files, 2);
    assert_eq!(std::fs::read(report.damaged_files.join(DB_NAME)).unwrap(), damaged, "moved as it was");
    assert!(!places.derived[0].exists() && !places.store.join(WORK_DIR).exists());

    let store = Store::open(&places.store).unwrap();
    assert_eq!(comparable(&store), expected);
    let me = store.accounts().unwrap()[0].id;
    assert_eq!(store.outbox(me).unwrap()[0].state, OutboxState::Failed);
    // The mail that is on disk need not be downloaded.
    let size = raw("one").len() as u64;
    assert!(store.kept_file_sizes(me).unwrap().contains(&size));
    assert_eq!(store.kept_message(me, size, "<one@x.example>").unwrap(), Some(raw("one")));
    let inbox = store.upsert_listed_mailbox(me, "INBOX", Some(MailboxRole::Inbox), Some('/')).unwrap();
    receive(&store, inbox, 1, "one");
    assert_eq!(store.snoozed_counts().unwrap().0, 1);
}

/// All tables can be read, and still an unsent message is gone with its
/// file: the report says so.
#[test]
fn a_message_that_could_not_be_put_back_is_told() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    let hash = ContentHash::of(&raw("outgoing"));
    let account = store.accounts().unwrap()[0].id;
    store.blobs.remove(&hash).unwrap();
    spoil_table(store, &places.store, "mailbox_message");
    let report = recover(&places, NOW).unwrap();
    assert!(report.salvaged_all, "{report:?}");
    let message = LostFile::OutgoingMessage { account, queued_at: NOW - 5, file: hash.to_hex() };
    assert_eq!(report.lost, LostFiles::from_iter([message]));
}

/// A draft's file, an unsent message and a template's file are gone or
/// damaged on the disk, while every table can be read: they come from the
/// newest automatic backup that has them. What the user deleted since that
/// backup stays deleted, and the message is held for the user to look at.
#[test]
fn files_that_are_gone_come_from_a_backup() {
    /// What happened to the files.
    #[derive(Debug, Clone, Copy)]
    enum Way {
        Gone,
        /// The newest good backup was made without them.
        GoneSinceLong,
        Damaged,
    }
    for way in [Way::Gone, Way::GoneSinceLong, Way::Damaged] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let expected = comparable(&store);
        let me = store.accounts().unwrap()[0].id;
        // In the backup, and deleted by the user after it.
        let mut draft = store.draft(store.drafts().unwrap()[0].id).unwrap();
        draft.subject = "Thrown away".into();
        draft.attachments[0].data = b"thrown away".to_vec();
        let draft = store.save_draft(None, &draft, NOW - 50).unwrap();
        let file = store.store_template_file("old.txt", "text/plain", b"old").unwrap();
        store.save_template(None, "Old", "", "Old", &[file]).unwrap();
        let old = store.templates().unwrap().into_iter().find(|template| template.name == "Old").unwrap().id;
        store.back_up_now(&places.backups, NOW - 180_000).unwrap();
        store.delete_draft(draft).unwrap();
        store.remove_template(old).unwrap();

        let hashes = [ContentHash::of(b"the plan"), ContentHash::of(&raw("outgoing"))];
        for hash in &hashes {
            match way {
                Way::Gone | Way::GoneSinceLong => store.blobs.remove(hash).unwrap(),
                Way::Damaged => std::fs::write(store.blobs.path_of(hash), b"garbage").unwrap(),
            }
        }
        let key = store.templates().unwrap()[0].files[0].key.clone();
        std::fs::remove_file(crate::templates::file_path(&store.template_files, &key).unwrap()).unwrap();
        match way {
            Way::GoneSinceLong => {
                store.back_up_now(&places.backups, NOW - 90_000).unwrap();
            }
            Way::Gone | Way::Damaged => {}
        }
        std::fs::write(places.backups.join("rimu-20270101-000000.rimubackup"), b"RIMUBKUPgarbage").unwrap();
        let backups = contents(&places.backups);
        spoil_table(store, &places.store, "mailbox_message");

        let report = recover(&places, NOW).unwrap();
        assert!(report.salvaged_all && report.from_backup.is_none(), "{way:?}: {report:?}");
        assert!(report.lost.is_empty(), "{way:?}: {report:?}");
        assert_eq!(contents(&places.backups), backups, "{way:?}: backups are only read");
        let store = Store::open(&places.store).unwrap();
        assert_eq!(comparable(&store), expected, "{way:?}");
        let held = &store.outbox(me).unwrap()[0];
        assert_eq!(held.state, OutboxState::Failed, "{way:?}");
        assert!(held.last_error.as_deref().unwrap().starts_with(crate::MAY_HAVE_BEEN_DELIVERED), "{way:?}");
        assert!(store.blobs.get(&ContentHash::of(b"prices")).is_err(), "{way:?}: a template's file is no message file");
    }
}

/// A template has a received message as its file, so both have the same
/// bytes. The template's file, or the whole table of templates, comes from
/// the backup, and the message's own file stays where it is.
#[test]
fn a_message_file_stays_when_a_template_has_the_same_bytes() {
    for table in ["mailbox_message", "template"] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let me = store.accounts().unwrap()[0].id;
        let file = store.store_template_file("mail.eml", "message/rfc822", &raw("one")).unwrap();
        store.save_template(None, "Forward", "", "See the mail", std::slice::from_ref(&file)).unwrap();
        store.back_up_now(&places.backups, NOW - 90_000).unwrap();
        std::fs::remove_file(crate::templates::file_path(&store.template_files, &file.key).unwrap()).unwrap();
        spoil_table(store, &places.store, table);

        let report = recover(&places, NOW).unwrap();
        assert!(report.lost.is_empty(), "{table}: {report:?}");
        assert_eq!(report.kept_files, 2, "{table}");
        let store = Store::open(&places.store).unwrap();
        let template = store.templates().unwrap().into_iter().find(|template| template.name == "Forward").unwrap();
        assert_eq!(store.template_file_data(&template.files[0].key).unwrap(), Some(raw("one")), "{table}");
        let kept = store.kept_message(me, raw("one").len() as u64, "<one@x.example>").unwrap();
        assert_eq!(kept, Some(raw("one")), "{table}");
    }
}

/// The file of a template goes missing again after a recovery, before the
/// next backup: the same backup gives it back once more. A template the user
/// deleted between the two stays deleted.
#[test]
fn one_backup_gives_a_template_file_back_twice() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    let file = store.store_template_file("old.txt", "text/plain", b"old").unwrap();
    store.save_template(None, "Old", "", "Old", &[file]).unwrap();
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
    store.close().unwrap();
    for round in 1..=3 {
        let store = Store::open(&places.store).unwrap();
        let templates = store.templates().unwrap();
        if round == 2 {
            store.remove_template(templates.iter().find(|template| template.name == "Old").unwrap().id).unwrap();
        }
        let offer = templates.iter().find(|template| template.name == "Offer").unwrap();
        let path = crate::templates::file_path(&store.template_files, &offer.files[0].key).unwrap();
        std::fs::remove_file(path).unwrap();
        spoil_table(store, &places.store, "mailbox_message");

        let report = recover(&places, NOW + round).unwrap();
        assert!(report.lost.is_empty(), "round {round}: {report:?}");
        let store = Store::open(&places.store).unwrap();
        let templates = store.templates().unwrap();
        let names: Vec<_> = templates.iter().map(|template| &*template.name).collect();
        assert_eq!(names, if round == 1 { vec!["Offer", "Old"] } else { vec!["Offer"] }, "round {round}");
        let data = store.template_file_data(&templates[0].files[0].key).unwrap();
        assert_eq!(data.as_deref(), Some(&b"prices"[..]), "round {round}");
    }
}

/// Two templates have one file. It goes missing time and again, and the same
/// backup gives it back to both every time.
#[test]
fn one_backup_gives_a_shared_template_file_back_each_time() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    let file = store.store_template_file("document.txt", "text/plain", b"shared").unwrap();
    for name in ["Shared A", "Shared B"] {
        store.save_template(None, name, "", name, std::slice::from_ref(&file)).unwrap();
    }
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
    store.close().unwrap();
    for round in 1..=3 {
        let store = Store::open(&places.store).unwrap();
        if round > 1 {
            let templates = store.templates().unwrap();
            let last = templates.iter().find(|template| template.name == "Shared B").unwrap();
            let path = crate::templates::file_path(&store.template_files, &last.files[0].key).unwrap();
            std::fs::remove_file(path).unwrap();
        }
        spoil_table(store, &places.store, "mailbox_message");

        let report = recover(&places, NOW + round).unwrap();
        assert!(report.lost.is_empty(), "round {round}: {report:?}");
        let store = Store::open(&places.store).unwrap();
        for template in store.templates().unwrap().iter().filter(|template| template.name.starts_with("Shared")) {
            let data = store.template_file_data(&template.files[0].key).unwrap();
            assert_eq!(data.as_deref(), Some(&b"shared"[..]), "round {round}: {}", template.name);
        }
        store.close().unwrap();
    }
}

/// A table that could not be read is filled from the newest good backup,
/// and a file that one lacks comes from an older one.
#[test]
fn a_file_the_newest_backup_lacks_comes_from_an_older_one() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    let expected = comparable(&store);
    store.back_up_now(&places.backups, NOW - 180_000).unwrap();
    store.blobs.remove(&ContentHash::of(&raw("outgoing"))).unwrap();
    store.block_sender("newer@example.net", NOW).unwrap();
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
    store.unblock_sender("newer@example.net").unwrap();
    spoil_table(store, &places.store, "outbox");
    let report = recover(&places, NOW).unwrap();
    assert_eq!(report.backup_created_at, Some(NOW - 90_000));
    assert!(report.lost.is_empty(), "{report:?}");
    assert_eq!(comparable(&Store::open(&places.store).unwrap()), expected);
}

/// The ids of a store's accounts and of their mailboxes.
fn ids(store: &Store) -> (Vec<i64>, Vec<i64>) {
    let accounts: Vec<_> = store.accounts().unwrap().iter().map(|account| account.id).collect();
    let mailboxes = accounts.iter().flat_map(|account| store.mailboxes(*account).unwrap());
    let mailboxes = mailboxes.map(|mailbox| mailbox.id.0).collect();
    (accounts.into_iter().map(|account| account.0).collect(), mailboxes)
}

/// The whole database is unreadable: the newest good backup gives back what
/// it has, and the message files are read to know them again.
#[test]
fn an_unreadable_database_comes_back_from_the_newest_good_backup() {
    type Damage = fn(&Path);
    let ways: [(&str, Damage); 5] = [
        ("empty", |db| std::fs::write(db, b"").unwrap()),
        ("gone", |db| std::fs::remove_file(db).unwrap()),
        ("not a database", |db| std::fs::write(db, vec![7u8; 100_000]).unwrap()),
        ("header overwritten", |db| {
            let mut file = std::fs::OpenOptions::new().write(true).open(db).unwrap();
            file.write_all(&[0u8; 100]).unwrap();
        }),
        ("cut after the header", |db| {
            std::fs::OpenOptions::new().write(true).open(db).unwrap().set_len(4096).unwrap();
        }),
    ];
    for (way, damage) in ways {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let expected = comparable(&store);
        let (accounts, mailboxes) = ids(&store);
        store.back_up_now(&places.backups, NOW - 90_000).unwrap();
        // The newest is damaged itself.
        let bad = places.backups.join("rimu-20270101-000000.rimubackup");
        std::fs::write(&bad, b"RIMUBKUPgarbage").unwrap();
        store.close().unwrap();
        damage(&places.store.join(DB_NAME));
        assert_eq!(problem(&places.store), Some(StoreProblem::Damaged), "{way}");
        assert_eq!(problem(&places.store), Some(StoreProblem::Damaged), "{way}: and again");
        let backups = contents(&places.backups);

        let report = recover(&places, NOW).unwrap();
        assert!(!report.salvaged_all, "{way}");
        assert_eq!(report.salvaged.added, Counts::default(), "{way}");
        assert_eq!(report.backup_created_at, Some(NOW - 90_000), "{way}");
        assert_eq!(contents(&places.backups), backups, "{way}: backups are only read");
        let store = Store::open(&places.store).unwrap();
        assert_eq!(comparable(&store), expected, "{way}");
        let (new_accounts, new_mailboxes) = ids(&store);
        assert_eq!(new_accounts, accounts, "{way}: the app and the kept files know accounts by id");
        assert!(new_mailboxes.iter().min() > mailboxes.iter().max(), "{way}: {new_mailboxes:?}");
        let another = store.add_account("new@example.org", "").unwrap();
        assert!(another.0 > ID_MARGIN.account, "{way}: no id is given out again");
        let me = store.accounts().unwrap()[0].id;
        let kept = store.kept_message(me, raw("two").len() as u64, "two@x.example").unwrap();
        assert_eq!(kept, Some(raw("two")), "{way}");
    }
}

/// With part of the data unreadable, that part comes from the backup and
/// the rest, which is newer, from the damaged database.
#[test]
fn what_cannot_be_read_is_filled_from_the_backup() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    store.back_up_now(&places.backups, NOW - 90_000).unwrap();
    let me = store.accounts().unwrap()[0].id;
    let work = store.accounts().unwrap()[1].id;
    // Since the backup: a sender less, another signature, an account removed.
    store.unblock_sender("spam@example.net").unwrap();
    store.block_sender("newer@example.net", NOW).unwrap();
    store.set_signature(me, "").unwrap();
    store.remove_account(work).unwrap();
    spoil_table(store, &places.store, "template");

    let report = recover(&places, NOW).unwrap();
    assert!(!report.salvaged_all);
    let only_templates = Counts { templates: 1, ..Counts::default() };
    assert_eq!(report.from_backup.unwrap().added, only_templates);
    let store = Store::open(&places.store).unwrap();
    assert_eq!(store.templates().unwrap()[0].files.len(), 1);
    let blocked: Vec<String> = store.blocked_senders().unwrap().into_iter().map(|sender| sender.email).collect();
    assert_eq!(blocked, ["newer@example.net"], "what the user deleted stays deleted");
    assert_eq!(store.accounts().unwrap().len(), 1);
    assert_eq!(store.account(me).unwrap().signature, "");
}

/// Save a template whose text is `Text of <name>`, with files of one name
/// and content each. Returns its id.
fn template(store: &Store, name: &str, files: &[&str]) -> TemplateId {
    let files: Vec<_> =
        files.iter().map(|file| store.store_template_file(file, "text/plain", file.as_bytes()).unwrap()).collect();
    match store.save_template(None, name, "", &format!("Text of {name}"), &files).unwrap() {
        SaveTemplate::Saved(saved) => saved.id,
        other => panic!("{other:?}"),
    }
}

/// The templates by name, each with its files, whose bytes have to be there.
fn templates(store: &Store) -> Vec<(String, Vec<String>)> {
    let all = store.templates().unwrap().into_iter().map(|template| {
        for file in template.files.iter().filter(|file| file.filename != "price.pdf") {
            assert_eq!(store.template_file_data(&file.key).unwrap().as_deref(), Some(file.filename.as_bytes()));
        }
        (template.name, template.files.into_iter().map(|file| file.filename).collect())
    });
    all.collect()
}

/// What [`templates`] returns, written shorter.
fn list(expected: &[(&str, &[&str])]) -> Vec<(String, Vec<String>)> {
    let owned = |files: &[&str]| files.iter().map(|file| file.to_string()).collect();
    expected.iter().map(|(name, files)| (name.to_string(), owned(files))).collect()
}

/// The losses of templates' files, each a template and a file.
fn lost_files(expected: &[(&str, &str)]) -> LostFiles {
    let lost = expected
        .iter()
        .map(|(template, file)| LostFile::TemplateFile { template: template.to_string(), filename: file.to_string() });
    LostFiles::from_iter(lost)
}

/// Only the list of templates' files is damaged. The templates are those of
/// the damaged database with their files, also when renamed or edited since,
/// and the backup gives the bytes that are gone. One the user deleted stays
/// deleted.
#[test]
fn files_go_back_to_the_templates_that_are_left() {
    for gone_from_disk in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let old = template(&store, "Old", &["old.txt"]);
        let edited = template(&store, "Edited", &["edited.txt", "more.txt"]);
        let renamed = template(&store, "Renamed", &["renamed.txt"]);
        template(&store, "Plain", &[]);
        store.back_up_now(&places.backups, NOW - 90_000).unwrap();
        store.remove_template(old).unwrap();
        let files = store.templates().unwrap().into_iter().find(|template| template.id == edited).unwrap().files;
        store.save_template(Some(edited), "Edited", "New", "Another text", &files).unwrap();
        let files = store.templates().unwrap().into_iter().find(|template| template.id == renamed).unwrap().files;
        store.save_template(Some(renamed), "Other", "", "Text of Renamed", &files).unwrap();
        if gone_from_disk {
            let path = crate::templates::file_path(&store.template_files, &files[0].key).unwrap();
            std::fs::remove_file(path).unwrap();
        }
        spoil_table(store, &places.store, "template_file");

        let report = recover(&places, NOW).unwrap();
        assert!(report.lost.is_empty(), "{gone_from_disk}: {report:?}");
        assert_eq!(report.from_backup.unwrap().added, Counts::default(), "{gone_from_disk}");
        let store = Store::open(&places.store).unwrap();
        let expected: &[(&str, &[&str])] = &[
            ("Edited", &["edited.txt", "more.txt"]),
            ("Offer", &["price.pdf"]),
            ("Other", &["renamed.txt"]),
            ("Plain", &[]),
        ];
        assert_eq!(templates(&store), list(expected), "{gone_from_disk}");
        let edited = store.templates().unwrap().into_iter().find(|template| template.name == "Edited").unwrap();
        assert_eq!((&*edited.subject, &*edited.markdown), ("New", "Another text"));
    }
}

/// Set the permanent keys of the templates to nothing, as before there were
/// any.
fn forget_template_keys(store: &Store) {
    let sql = "UPDATE template SET key = ''; UPDATE template_file SET template_key = ''; DELETE FROM template_removed;";
    store.write(|tx| Ok(tx.execute_batch(sql)?)).unwrap();
}

/// A template has the files its row lists, whatever became of its name and
/// text, and with or without a permanent key. In a database that was damaged
/// before there were such lists nobody knows whether it still had those of the
/// backup: they are told as lost, and no template is added for them. With the
/// keys it is certain at least that a template that is gone took its files along.
#[test]
fn a_file_without_a_clear_template_is_told_as_lost() {
    let ways = ["rewritten", "made anew", "two alike"];
    let known = [(true, true), (false, true), (true, false), (false, false)];
    for (way, (keys, lists)) in ways.iter().flat_map(|way| known.map(|known| (*way, known))) {
        let case = format!("{way}, keys: {keys}, lists: {lists}");
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let old = template(&store, "Old", &["old.txt"]);
        if !keys {
            forget_template_keys(&store);
        }
        store.back_up_now(&places.backups, NOW - 90_000).unwrap();
        let files = store.templates().unwrap().into_iter().find(|template| template.id == old).unwrap().files;
        let expected: &[&str] = match way {
            "rewritten" => {
                store.save_template(Some(old), "New", "", "Another text", &files).unwrap();
                &["New", "Offer"]
            }
            "made anew" => {
                store.remove_template(old).unwrap();
                store.collect_template_files(&[]).unwrap();
                store.save_template(None, "Old", "", "Another text", &[]).unwrap();
                &["Offer", "Old"]
            }
            _ => {
                store.save_template(Some(old), "One", "", "Text of Old", &files).unwrap();
                store.save_template(None, "Two", "", "Text of Old", &[]).unwrap();
                &["Offer", "One", "Two"]
            }
        };
        if !keys {
            forget_template_keys(&store);
        }
        if !lists {
            store.write(|tx| Ok(tx.execute_batch("UPDATE template SET files = NULL")?)).unwrap();
        }
        spoil_table(store, &places.store, "template_file");

        let report = recover(&places, NOW).unwrap();
        let lost: &[(&str, &str)] = match (lists, keys, way) {
            (true, _, _) => &[],
            (false, false, _) => &[("Offer", "price.pdf"), ("Old", "old.txt")],
            (false, true, "rewritten") => &[("Offer", "price.pdf"), ("New", "old.txt")],
            // It is another one.
            (false, true, "made anew") => &[("Offer", "price.pdf")],
            (false, true, _) => &[("Offer", "price.pdf"), ("One", "old.txt")],
        };
        assert_eq!(report.lost, lost_files(lost), "{case}");
        let left = templates(&Store::open(&places.store).unwrap());
        let files = |name: &str| -> &[&str] {
            match name {
                "Offer" if lists => &["price.pdf"],
                "New" | "One" if lists => &["old.txt"],
                _ => &[],
            }
        };
        let expected: Vec<(&str, &[&str])> = expected.iter().map(|name| (*name, files(name))).collect();
        assert_eq!(left, list(&expected), "{case}");
    }
}

/// Only the list of templates is damaged. Those of the backup come back with
/// the files that are still listed for them. One the user deleted does not,
/// and the files of one the backup does not know are lost.
#[test]
fn templates_come_back_for_the_files_that_are_left() {
    for (gone_from_disk, stopped) in [(false, false), (true, false), (false, true)] {
        let case = format!("gone from the disk: {gone_from_disk}, stopped: {stopped}");
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let old = template(&store, "Old", &["old.txt"]);
        let changed = template(&store, "Changed", &["kept.txt", "removed.txt"]);
        template(&store, "Plain", &[]);
        let shared = store.store_template_file("shared.txt", "text/plain", b"shared.txt").unwrap();
        for name in ["Twin 1", "Twin 2"] {
            store.save_template(None, name, "", name, std::slice::from_ref(&shared)).unwrap();
        }
        store.back_up_now(&places.backups, NOW - 90_000).unwrap();
        store.remove_template(old).unwrap();
        let mut files = store.templates().unwrap().into_iter().find(|template| template.id == changed).unwrap().files;
        files[1] = store.store_template_file("added.txt", "text/plain", b"added.txt").unwrap();
        store.save_template(Some(changed), "Changed", "", "Text of Changed", &files).unwrap();
        template(&store, "New", &["new.txt"]);
        if gone_from_disk {
            std::fs::remove_file(crate::templates::file_path(&store.template_files, &files[0].key).unwrap()).unwrap();
        }
        spoil_table(store, &places.store, "template");
        if stopped {
            let work = places.store.join(WORK_DIR);
            crate::private_dir::create_private_dir(&work).unwrap();
            let messages = BlobStore::open(&places.store.join(BLOBS_DIR)).unwrap();
            salvage(&places, &work, &messages, NOW).unwrap();
        }

        let report = recover(&places, NOW).unwrap();
        assert_eq!(report.lost, lost_files(&[("", "new.txt")]), "{case}");
        let store = Store::open(&places.store).unwrap();
        let expected: &[(&str, &[&str])] = &[
            ("Changed", &["kept.txt", "added.txt"]),
            ("Offer", &["price.pdf"]),
            ("Plain", &[]),
            ("Twin 1", &["shared.txt"]),
            ("Twin 2", &["shared.txt"]),
        ];
        assert_eq!(templates(&store), list(expected), "{case}");
    }
}

/// An earlier version was stopped after it had written its plan, which said
/// less of the templates than one does now, or also after it had moved the
/// damaged files away. The templates come back as without the stop: with the
/// files listed for them, and with those of nobody told as lost.
#[test]
fn a_recovery_an_earlier_version_began_puts_the_templates_together() {
    let mut wrong = Vec::new();
    for keys in [false, true] {
        for lists_files in [false, true] {
            for is_moved in [false, true] {
                let dir = tempfile::tempdir().unwrap();
                let places = places(dir.path());
                let store = full_store(&places.store);
                template(&store, "Quote", &["rates.txt"]);
                let old = template(&store, "Old", &["old.txt"]);
                if !keys {
                    let clear = "UPDATE template SET key = ''; UPDATE template_file SET template_key = ''";
                    store.write(|tx| Ok(tx.execute_batch(clear)?)).unwrap();
                }
                store.back_up_now(&places.backups, NOW - 90_000).unwrap();
                store.remove_template(old).unwrap();
                template(&store, "New", &["new.txt"]);
                spoil_table(store, &places.store, "template");
                let (work, plan) = salvaged(&places);
                let folder = places.damaged.join(&plan.folder);
                if is_moved {
                    move_damaged(&places, &work, &plan);
                }
                let mut json = serde_json::json!({ "folder": plan.folder, "incomplete": plan.incomplete });
                if lists_files {
                    let files: Vec<_> = plan.unread_templates.iter().map(|template| &template.files).collect();
                    json["stray_template_files"] = serde_json::json!(files);
                }
                std::fs::write(work.join(PLAN), json.to_string()).unwrap();

                let report = recover(&places, NOW).unwrap();
                let found = templates(&Store::open(&places.store).unwrap());
                // Without keys nobody knows whether one was removed.
                let expected: &[(&str, &[&str])] =
                    &[("Offer", &["price.pdf"]), ("Old", &[]), ("Quote", &["rates.txt"])];
                let expected =
                    list(expected).into_iter().filter(|(name, _)| !keys || name != "Old").collect::<Vec<_>>();
                if found != expected || report.lost != lost_files(&[("", "new.txt")]) || report.damaged_files != folder
                {
                    wrong.push(format!(
                        "keys: {keys}, lists files: {lists_files}, moved: {is_moved}: {found:?}, lost {:?}",
                        report.lost
                    ));
                }
            }
        }
    }
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// What a test does to the copy of the database that a recovery works on.
fn spoil_copy(work: &Path, how: &str) {
    let copy = work.join(COPY);
    let bytes = std::fs::read(&copy).unwrap();
    match how {
        "gone" => std::fs::remove_file(&copy).unwrap(),
        "empty" => std::fs::write(&copy, b"").unwrap(),
        "no database" => std::fs::write(&copy, "no database").unwrap(),
        // The schema can be read, and hardly any table.
        "cut off" => std::fs::write(&copy, &bytes[..bytes.len() / 3]).unwrap(),
        "whole" => {}
        other => panic!("{other}"),
    }
}

/// The copy that an earlier version made is not whole any more, before or
/// after the damaged files were moved, and there is no backup: what had been
/// read from it is used, with the bytes of all files.
#[test]
fn a_recovery_an_earlier_version_began_keeps_what_it_had_read() {
    let mut wrong = Vec::new();
    for how in ["whole", "gone", "empty", "no database", "cut off"] {
        for is_moved in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let store = full_store(&places.store);
            template(&store, "Quote", &["rates.txt"]);
            spoil_table(store, &places.store, "mailbox_message");
            let (work, plan) = salvaged(&places);
            let read = Backup::read(&work.join(SALVAGED)).unwrap().data;
            let json = serde_json::json!({ "folder": plan.folder, "incomplete": plan.incomplete });
            std::fs::write(work.join(PLAN), json.to_string()).unwrap();
            if is_moved {
                move_damaged(&places, &work, &plan);
            }
            spoil_copy(&work, how);
            let report = recover(&places, NOW).unwrap();
            let store = Store::open(&places.store).unwrap();
            let found = templates(&store);
            let expected = list(&[("Offer", &["price.pdf"]), ("Quote", &["rates.txt"])]);
            let accounts = store.accounts().unwrap().len();
            if found != expected || accounts != read.accounts.len() || report.lost != LostFiles::default() {
                wrong.push(format!("{how}, moved: {is_moved}: {found:?}, {accounts} accounts, lost {:?}", report.lost));
            }
        }
    }
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// Neither what was read nor the copy can be used any more, and the damaged
/// files are where they were: the recovery starts anew from them.
#[test]
fn a_recovery_without_its_files_starts_anew() {
    for how in ["gone", "empty", "no database"] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        template(&store, "Quote", &["rates.txt"]);
        spoil_table(store, &places.store, "mailbox_message");
        let (work, _) = salvaged(&places);
        std::fs::write(work.join(SALVAGED), "no backup").unwrap();
        spoil_copy(&work, how);
        recover(&places, NOW).unwrap();
        let found = templates(&Store::open(&places.store).unwrap());
        assert_eq!(found, list(&[("Offer", &["price.pdf"]), ("Quote", &["rates.txt"])]), "{how}");
    }
}

/// The list of templates is damaged, and there may be a backup without the
/// permanent keys. The plan of an earlier version lists the files of those that could
/// not be read: the clear ones go back, and the others are told as lost.
#[test]
fn files_only_an_earlier_plan_lists_are_given_back_or_told() {
    let mut wrong = Vec::new();
    for how in ["whole", "gone", "empty", "no database", "cut off"] {
        for has_backup in [true, false] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let store = full_store(&places.store);
            template(&store, "Quote", &["rates.txt"]);
            let clear = "UPDATE template SET key = ''; UPDATE template_file SET template_key = ''";
            store.write(|tx| Ok(tx.execute_batch(clear)?)).unwrap();
            if has_backup {
                store.back_up_now(&places.backups, NOW - 90_000).unwrap();
            }
            template(&store, "New", &["later.txt"]);
            store.write(|tx| Ok(tx.execute_batch(clear)?)).unwrap();
            spoil_table(store, &places.store, "template");
            let (work, plan) = salvaged(&places);
            let files: Vec<_> = plan.unread_templates.iter().map(|template| &template.files).collect();
            assert_eq!(files.len(), 3);
            let json = serde_json::json!({ "folder": plan.folder, "incomplete": plan.incomplete, "stray_template_files": files });
            std::fs::write(work.join(PLAN), json.to_string()).unwrap();
            spoil_copy(&work, how);
            let report = recover(&places, NOW).unwrap();
            let found = templates(&Store::open(&places.store).unwrap());
            let (expected, lost) = if has_backup {
                (list(&[("Offer", &["price.pdf"]), ("Quote", &["rates.txt"])]), lost_files(&[("", "later.txt")]))
            } else {
                (list(&[]), lost_files(&[("", "price.pdf"), ("", "rates.txt"), ("", "later.txt")]))
            };
            if found != expected || report.lost != lost {
                wrong.push(format!("{how}, backup: {has_backup}: {found:?}, lost {:?}", report.lost));
            }
        }
    }
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// Read a damaged store as the first step of a recovery does.
///
/// Input: the places. Returns the working directory and the plan.
fn salvaged(places: &RecoveryPlaces) -> (PathBuf, Plan) {
    let work = places.store.join(WORK_DIR);
    crate::private_dir::create_private_dir(&work).unwrap();
    let messages = BlobStore::open(&places.store.join(BLOBS_DIR)).unwrap();
    let plan = salvage(places, &work, &messages, NOW).unwrap();
    (work, plan)
}

/// Move the damaged database away, as a recovery does before it puts the new
/// one in place. Inputs: the places, the working directory and the plan.
fn move_damaged(places: &RecoveryPlaces, work: &Path, plan: &Plan) {
    let folder = places.damaged.join(&plan.folder);
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::rename(places.store.join(DB_NAME), folder.join(DB_NAME)).unwrap();
    std::fs::write(work.join(MOVED), b"").unwrap();
}

/// Files of a draft and parts of a rule that were lost are put back into
/// the draft and the rule that were not.
#[test]
fn drafts_and_rules_get_their_lost_parts_back() {
    for table in ["draft_attachment", "rule_condition"] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let expected = comparable(&store);
        store.back_up_now(&places.backups, NOW - 90_000).unwrap();
        spoil_table(store, &places.store, table);
        recover(&places, NOW).unwrap();
        assert_eq!(comparable(&Store::open(&places.store).unwrap()), expected, "{table}");
    }
}

/// Without any backup, what can be read is still put back.
#[test]
fn recovery_works_without_a_backup() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    spoil_table(store, &places.store, "account");
    let report = recover(&places, NOW).unwrap();
    assert!(!report.salvaged_all && report.from_backup.is_none());
    let store = Store::open(&places.store).unwrap();
    assert_eq!(store.templates().unwrap().len(), 1, "what belongs to no account is there");
}

#[test]
fn a_database_in_order_is_left_alone() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    let expected = comparable(&store);
    store.close().unwrap();
    let before = std::fs::read(places.store.join(DB_NAME)).unwrap();
    assert!(matches!(recover(&places, NOW), Err(BackupError::NotDamaged)));
    assert_eq!(std::fs::read(places.store.join(DB_NAME)).unwrap(), before);
    assert!(!places.store.join(WORK_DIR).exists() && !places.damaged.exists());
    assert_eq!(comparable(&Store::open(&places.store).unwrap()), expected);
}

/// A database of a newer Rimu is not damaged, however strange it looks.
#[test]
fn a_newer_database_is_not_recovered() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    store.close().unwrap();
    let conn = Connection::open(places.store.join(DB_NAME)).unwrap();
    conn.pragma_update(None, "user_version", 9_999).unwrap();
    drop(conn);
    assert_eq!(problem(&places.store), Some(StoreProblem::NewerVersion));
    let error = recover(&places, NOW).unwrap_err();
    assert!(matches!(error, BackupError::Store(StoreError::SchemaTooNew { found: 9_999, .. })), "{error:?}");
    assert_eq!(problem(&places.store), Some(StoreProblem::NewerVersion));
}

/// Stopped after any step, the recovery goes on, and until it is done no
/// empty database takes the place of the damaged one.
#[test]
fn a_recovery_that_was_stopped_goes_on() {
    /// Where the process ends.
    #[derive(Debug, Clone, Copy)]
    enum Stop {
        Copied,
        Salvaged,
        Rebuilt,
        HalfMoved,
        Moved,
        Placed,
    }
    for stop in [Stop::Copied, Stop::Salvaged, Stop::Rebuilt, Stop::HalfMoved, Stop::Moved, Stop::Placed] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let expected = comparable(&store);
        spoil_table(store, &places.store, "mailbox_message");
        let original = places.store.join(DB_NAME);
        let damaged = std::fs::read(&original).unwrap();
        let work = places.store.join(WORK_DIR);
        crate::private_dir::create_private_dir(&work).unwrap();
        let messages = BlobStore::open(&places.store.join(BLOBS_DIR)).unwrap();
        let salvaged = || salvage(&places, &work, &messages, NOW).unwrap();
        let rebuilt = || {
            let plan = salvaged();
            rebuild(&places, &work, &messages, &plan, (NOW, &mut |_| None)).unwrap();
            plan
        };
        match stop {
            Stop::Copied => {
                std::fs::copy(&original, work.join(COPY)).unwrap();
                std::fs::write(work.join(SALVAGED), b"half").unwrap();
            }
            Stop::Salvaged => {
                salvaged();
                std::fs::write(work.join(NEW), b"half a database").unwrap();
            }
            Stop::Rebuilt => {
                rebuilt();
            }
            Stop::HalfMoved | Stop::Moved => {
                let folder = places.damaged.join(rebuilt().folder);
                std::fs::create_dir_all(&folder).unwrap();
                std::fs::rename(&original, folder.join(DB_NAME)).unwrap();
                if matches!(stop, Stop::Moved) {
                    std::fs::write(work.join(MOVED), b"").unwrap();
                }
            }
            Stop::Placed => {
                let plan = rebuilt();
                let new = std::fs::read(work.join(NEW)).unwrap();
                switch(&places, &work, &plan).unwrap();
                // Its working files were not cleaned up.
                std::fs::create_dir(&work).unwrap();
                std::fs::write(work.join(MOVED), b"").unwrap();
                assert_eq!(std::fs::read(&original).unwrap(), new);
            }
        }
        match stop {
            Stop::Placed => {}
            Stop::Copied | Stop::Salvaged | Stop::Rebuilt | Stop::HalfMoved | Stop::Moved => {
                assert_eq!(problem(&places.store), Some(StoreProblem::Damaged), "{stop:?}");
                recover(&places, NOW + 5).unwrap_or_else(|error| panic!("{stop:?}: {error}"));
            }
        }
        let store = Store::open(&places.store).unwrap();
        assert_eq!(comparable(&store), expected, "{stop:?}");
        assert!(!work.exists(), "{stop:?}");
        let kept: Vec<_> = contents(&places.damaged).into_iter().filter(|(path, _)| path.ends_with(DB_NAME)).collect();
        assert_eq!(kept.len(), 1, "{stop:?}");
        assert_eq!(kept[0].1, damaged, "{stop:?}: the damaged file is as it was");
    }
}

/// Two recoveries at once would work in the same files.
#[test]
fn a_second_recovery_is_refused_while_one_runs() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    spoil_table(full_store(&places.store), &places.store, "message");
    let work = places.store.join(WORK_DIR);
    crate::private_dir::create_private_dir(&work).unwrap();
    let held = lock(&work).unwrap();
    let BackupError::Store(error) = recover(&places, NOW).unwrap_err() else { panic!("not refused") };
    assert_eq!(error.problem(), Some(StoreProblem::InUse));
    drop(held);
    recover(&places, NOW).unwrap();
}

/// Damage the quick look misses is reported when SQLite meets it, and the
/// next open looks at everything.
#[test]
fn damage_met_while_running_is_noted_for_the_next_open() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let store = full_store(&places.store);
    spoil_table(store, &places.store, "address");
    let store = Store::open(&places.store).expect("not a table the quick look reads");
    assert!(!store.damage_seen());
    let error = store
        .read(|conn| Ok(conn.query_row("SELECT count(*) FROM address NOT INDEXED", [], |row| row.get::<_, i64>(0))?))
        .unwrap_err();
    assert_eq!(error.problem(), Some(StoreProblem::Damaged));
    assert!(store.damage_seen());
    drop(store);
    assert_eq!(problem(&places.store), Some(StoreProblem::Damaged));
    recover(&places, NOW).unwrap();
    assert!(!Store::open(&places.store).unwrap().damage_seen());
}

/// The mark of damage goes when the full check finds none.
#[test]
fn a_false_alarm_is_cleared() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    store.note_damage(&StoreError::Damaged("x".into()));
    store.note_damage(&StoreError::NotFound("x"));
    drop(store);
    assert!(dir.path().join(crate::damage::DAMAGE_SEEN).exists());
    Store::open(dir.path()).unwrap();
    assert!(!dir.path().join(crate::damage::DAMAGE_SEEN).exists());
}

/// A folder that may not be read is no damage.
#[cfg(unix)]
#[test]
fn a_file_without_permission_is_told_apart() {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    full_store(&places.store).close().unwrap();
    let db = places.store.join(DB_NAME);
    std::fs::set_permissions(&db, std::fs::Permissions::from_mode(0o000)).unwrap();
    if std::fs::File::open(&db).is_ok() {
        return; // Run by root, whom nothing stops.
    }
    assert_eq!(problem(&places.store), Some(StoreProblem::NoPermission));
    let BackupError::Store(error) = recover(&places, NOW).unwrap_err() else { panic!("another error") };
    assert_eq!(error.problem(), Some(StoreProblem::NoPermission));
    std::fs::set_permissions(&db, std::fs::Permissions::from_mode(0o600)).unwrap();
    assert_eq!(problem(&places.store), None);
}

/// Another process that holds the database is no damage either.
#[test]
fn a_locked_database_is_told_apart() {
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    full_store(&places.store).close().unwrap();
    let conn = Connection::open(places.store.join(DB_NAME)).unwrap();
    conn.pragma_update(None, "locking_mode", "EXCLUSIVE").unwrap();
    conn.execute_batch("BEGIN EXCLUSIVE").unwrap();
    assert_eq!(problem(&places.store), Some(StoreProblem::InUse));
}

/// Drafts without an account survive a damaged database: read from it, or,
/// where their table or that of their files cannot be read, from a backup.
/// One the user threw away since that backup stays away.
#[test]
fn drafts_without_an_account_are_recovered() {
    for spoilt in ["template", "left_draft", "left_draft_attachment"] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let expected = store.left_drafts().unwrap()[0].content.clone();
        let thrown_away = crate::DraftContent { subject: "Thrown away".into(), ..expected.clone() };
        let id = store.keep_left_draft(None, &thrown_away, None, NOW).unwrap();
        store.back_up_now(&places.backups, NOW - 90_000).unwrap();
        store.delete_draft(id).unwrap();
        spoil_table(store, &places.store, spoilt);

        let report = recover(&places, NOW).unwrap();
        assert!(report.lost.is_empty(), "{spoilt}: {:?}", report.lost);
        let store = Store::open(&places.store).unwrap();
        let left: Vec<_> = store.left_drafts().unwrap().into_iter().map(|draft| draft.content).collect();
        assert!(left.contains(&expected), "{spoilt}: {left:?}");
        if spoilt == "template" {
            assert_eq!(left.len(), 1);
        }
    }
}

/// A waiting message has its picture as attached after a recovery too: read
/// from the damaged database, or from a backup where that table, or the
/// message, cannot be read.
#[test]
fn the_original_of_a_picture_is_recovered_with_its_message() {
    for spoilt in ["template", "outbox", "outbox_file"] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let store = full_store(&places.store);
        let files = |store: &Store| {
            let me = store.accounts().unwrap()[0].id;
            let messages = store.outbox(me).unwrap();
            store.outgoing_files(messages[0].id).unwrap()
        };
        let expected = files(&store);
        assert!(expected[0].data.is_some());
        let me = store.accounts().unwrap()[0].id;
        let rcpt_to = ["friend@example.org".to_string()];
        let discarded = crate::NewOutgoing {
            account: me,
            raw: &raw("discarded"),
            mail_from: "me@example.com",
            rcpt_to: &rcpt_to,
            subject: "Discarded",
            thread_anchor: None,
            preview: "",
            encrypt: None,
            sign: None,
            footer: None,
            marks: None,
            files: &[],
        };
        let discarded = store.enqueue_outgoing(&discarded, NOW, 0).unwrap();
        store.back_up_now(&places.backups, NOW - 90_000).unwrap();
        store.cancel_outgoing(discarded).unwrap();
        spoil_table(store, &places.store, spoilt);
        let report = recover(&places, NOW).unwrap();
        assert!(report.lost.is_empty(), "{spoilt}: {:?}", report.lost);
        let store = Store::open(&places.store).unwrap();
        assert_eq!(files(&store), expected, "{spoilt}");
        // Only where nobody can know that it was discarded it is back, held.
        assert_eq!(store.outbox(me).unwrap().len(), if spoilt == "outbox" { 2 } else { 1 }, "{spoilt}");
    }
}
