//! Tests of recovery: databases damaged in several ways, and recoveries
//! stopped at each step.

use std::io::{Seek, SeekFrom, Write};

use super::super::fixture::{comparable, full_store, raw, receive, NOW};
use super::super::omissions::LostFile;
use super::super::restore::ID_MARGIN;
use super::super::summary::Counts;
use super::*;
use crate::{MailboxRole, OutboxState, StoreProblem};

/// The places of a recovery inside one directory.
fn places(dir: &Path) -> RecoveryPlaces {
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
    let (root, size): (i64, i64) = store
        .read(|conn| {
            let root = conn.query_row("SELECT rootpage FROM sqlite_master WHERE name = ?1", [table], |r| r.get(0))?;
            Ok((root, conn.query_row("PRAGMA page_size", [], |r| r.get(0))?))
        })
        .unwrap();
    store.close().unwrap();
    let mut file = std::fs::OpenOptions::new().write(true).open(dir.join(DB_NAME)).unwrap();
    file.seek(SeekFrom::Start(((root - 1) * size) as u64)).unwrap();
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
            rebuild(&places, &work, &messages, &plan, NOW).unwrap();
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
