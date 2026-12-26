//! Tests of the backups Rimu makes by itself.

use super::super::fixture::{full_store, raw, NOW};
use super::super::omissions::OmissionReason;
use super::super::summary::backup_summary;
use super::*;
use crate::{ContentHash, DraftAttachment, StoreProblem};

const DAY: i64 = 86_400;

/// The written file, or a failed test.
fn written(result: AutomaticBackup) -> PathBuf {
    match result {
        AutomaticBackup::Written(path) => path,
        other @ (AutomaticBackup::NotDue | AutomaticBackup::Unchanged | AutomaticBackup::Nothing) => {
            panic!("{other:?}")
        }
    }
}

#[test]
fn one_a_day_when_something_changed_and_seven_are_kept() {
    let dir = tempfile::tempdir().unwrap();
    let backups = dir.path().join("backups");
    let store = full_store(&dir.path().join("store"));
    let first = written(store.back_up_if_due(&backups, NOW).unwrap());
    assert_eq!(Backup::read(&first).unwrap().missing_files(), 0);
    let before = std::fs::read(&first).unwrap();
    store.block_sender("x@example.net", NOW).unwrap();
    assert_eq!(store.back_up_if_due(&backups, NOW + 3_600).unwrap(), AutomaticBackup::NotDue);
    let second = written(store.back_up_if_due(&backups, NOW + DAY).unwrap());
    assert_eq!(store.back_up_if_due(&backups, NOW + 2 * DAY).unwrap(), AutomaticBackup::Unchanged);
    assert_eq!(std::fs::read(&first).unwrap(), before);
    // Files that are not automatic backups stay whatever happens.
    std::fs::write(backups.join("mine.rimubackup"), b"mine").unwrap();
    for day in 3..12 {
        store.block_sender(&format!("{day}@example.net"), NOW).unwrap();
        written(store.back_up_if_due(&backups, NOW + day * DAY).unwrap());
    }
    let kept = automatic_backups(&backups);
    assert_eq!(kept.len(), KEEP_DAILY);
    assert_eq!(kept[0].created_at, NOW + 11 * DAY);
    assert!(!first.exists() && !second.exists());
    assert!(backups.join("mine.rimubackup").exists());
}

#[cfg(unix)]
#[test]
fn backups_are_for_their_owner_only() {
    use std::os::unix::fs::PermissionsExt;
    let dir = tempfile::tempdir().unwrap();
    let backups = dir.path().join("backups");
    let store = full_store(&dir.path().join("store"));
    let path = written(store.back_up_now(&backups, NOW).unwrap());
    let mode = |path: &Path| std::fs::metadata(path).unwrap().permissions().mode() & 0o777;
    assert_eq!((mode(&backups), mode(&path)), (0o700, 0o600));
}

/// A wrong clock does not stop the backups.
#[test]
fn a_backup_from_the_future_does_not_stop_new_ones() {
    let dir = tempfile::tempdir().unwrap();
    let store = full_store(&dir.path().join("store"));
    let backups = dir.path().join("backups");
    written(store.back_up_if_due(&backups, NOW + 1_000 * DAY).unwrap());
    store.block_sender("x@example.net", NOW).unwrap();
    written(store.back_up_if_due(&backups, NOW).unwrap());
}

/// An empty store has nothing to back up, and must not push out what an
/// earlier one had.
#[test]
fn an_empty_store_makes_no_backup() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(&dir.path().join("store")).unwrap();
    assert_eq!(store.back_up_if_due(&dir.path().join("backups"), NOW).unwrap(), AutomaticBackup::Nothing);
    assert!(!dir.path().join("backups").exists());
    let error = store.export_backup(&dir.path().join("x"), NOW).unwrap_err();
    assert!(matches!(error, BackupError::NothingToBackUp));
}

/// An export names what it leaves out, with the reason: a file past the
/// limit and one that is gone by their filenames, a message by its subject.
/// Reading the backup again gives the numbers only.
#[test]
fn an_export_names_the_files_it_leaves_out() {
    let dir = tempfile::tempdir().unwrap();
    let store = full_store(&dir.path().join("store"));
    let path = dir.path().join("x");
    assert!(store.export_backup(&path, NOW).unwrap().omitted_files.is_empty());

    let id = store.drafts().unwrap()[0].id;
    let mut draft = store.draft(id).unwrap();
    let too_large = vec![0; format::MAX_FILE as usize + 1];
    // Attached twice, it is still one file, and named both times.
    for filename in ["site-plan.mov", "copy.mov"] {
        let data = too_large.clone();
        draft.attachments.push(DraftAttachment { filename: filename.into(), data, ..DraftAttachment::default() });
    }
    store.save_draft(Some(id), &draft, NOW).unwrap();
    for gone in [&b"the plan"[..], &raw("outgoing")] {
        store.blobs.remove(&ContentHash::of(gone)).unwrap();
    }
    for name in ["Terms", "Receipt"] {
        let file = store.store_template_file("example.txt", "text/plain", b"the same").unwrap();
        store.save_template(None, name, "", name, std::slice::from_ref(&file)).unwrap();
        std::fs::remove_file(crate::templates::file_path(&store.template_files, &file.key).unwrap()).unwrap();
    }
    let exported = store.export_backup(&path, NOW).unwrap();
    let named = exported.omitted_files.iter().map(|file| (&*file.owner, &*file.name, file.reason));
    use OmissionReason::{TooLarge, Unreadable};
    let expected = [
        ("Re: two", "plan.txt", Unreadable),
        ("Re: two", "site-plan.mov", TooLarge),
        ("Re: two", "copy.mov", TooLarge),
        ("", "On its way", Unreadable),
        ("Terms", "example.txt", Unreadable),
        ("Receipt", "example.txt", Unreadable),
    ];
    assert_eq!(named.collect::<Vec<_>>(), expected);
    assert_eq!((exported.missing_files, exported.omitted.too_large, exported.omitted.unreadable), (5, 1, 4));
    let read = backup_summary(&path).unwrap();
    assert_eq!(read, BackupSummary { omitted_files: Vec::new(), ..exported });
}

/// A backup reads while another connection writes, and the other way round.
#[test]
fn a_backup_does_not_wait_for_a_write() {
    let dir = tempfile::tempdir().unwrap();
    let store = full_store(&dir.path().join("store"));
    let backups = dir.path().join("backups");
    store
        .write(|tx| {
            tx.execute("INSERT INTO blocked_sender (email, added_at) VALUES ('open@example.net', 1)", [])?;
            // Inside the open transaction: neither blocked nor seeing it.
            let path = written(store.back_up_now(&backups, NOW).unwrap());
            assert_eq!(Backup::read(&path).unwrap().data().blocked_senders.len(), 1);
            Ok(())
        })
        .unwrap();
}

/// No password, token or key of the Keychain has a place in the file, and a
/// column added for one would have to be allowed in `snapshot_tests.rs`.
#[test]
fn a_backup_has_no_secrets() {
    let dir = tempfile::tempdir().unwrap();
    let store = full_store(&dir.path().join("store"));
    let path = written(store.back_up_now(&dir.path().join("backups"), NOW).unwrap());
    let json = serde_json::to_string(Backup::read(&path).unwrap().data()).unwrap().to_lowercase();
    for word in ["\"password\":", "token", "secret", "private_key"] {
        assert!(!json.contains(word), "{word}");
    }
}

/// Updating a database makes a backup of it first; opening it again, or
/// opening a new one, does not.
#[test]
fn a_backup_is_made_before_a_migration() {
    let dir = tempfile::tempdir().unwrap();
    let (store_dir, backups) = (dir.path().join("store"), dir.path().join("backups"));
    std::fs::create_dir(&store_dir).unwrap();
    {
        let conn = Connection::open(store_dir.join("rimu.db")).unwrap();
        crate::schema::migrate_to(&conn, 40);
        conn.execute_batch(
            "INSERT INTO account (id, email, display_name, signature) VALUES (1, 'me@example.com', 'Me', 'Bye');",
        )
        .unwrap();
    }
    Store::open_with_backups(&store_dir, &backups).unwrap();
    let made = automatic_backups(&backups);
    assert_eq!(made.iter().map(|backup| backup.kind).collect::<Vec<_>>(), [BackupKind::BeforeUpdate]);
    let backup = Backup::read(&made[0].path).unwrap();
    assert_eq!((backup.header.schema_version, backup.data().accounts[0].signature.as_str()), (40, "Bye"));
    Store::open_with_backups(&store_dir, &backups).unwrap();
    assert_eq!(automatic_backups(&backups).len(), 1);
    // Backups before updates do not push out the daily ones.
    for _ in 0..4 {
        let conn = Connection::open(store_dir.join("rimu.db")).unwrap();
        let blobs = BlobStore::open(&store_dir.join("messages")).unwrap();
        conn.execute("UPDATE account SET signature = signature || '!'", []).unwrap();
        back_up(&conn, (&blobs, &store_dir), &backups, BackupKind::BeforeUpdate, NOW).unwrap();
    }
    assert_eq!(automatic_backups(&backups).len(), KEEP_BEFORE_UPDATE);
}

/// A folder that cannot be written is no reason to lock the user out.
#[test]
fn a_backup_that_fails_does_not_keep_the_store_closed() {
    let dir = tempfile::tempdir().unwrap();
    let store_dir = dir.path().join("store");
    std::fs::create_dir(&store_dir).unwrap();
    {
        let conn = Connection::open(store_dir.join("rimu.db")).unwrap();
        crate::schema::migrate_to(&conn, 40);
        conn.execute_batch("INSERT INTO account (id, email, display_name) VALUES (1, 'me@example.com', 'Me')").unwrap();
    }
    std::fs::write(dir.path().join("backups"), b"a file in its place").unwrap();
    let store = Store::open_with_backups(&store_dir, &dir.path().join("backups")).unwrap();
    assert_eq!(store.accounts().unwrap().len(), 1);
}

/// A table that cannot be read stops the backup: one with holes would push
/// a whole one out.
#[test]
fn a_damaged_table_makes_no_backup_and_is_noted() {
    let dir = tempfile::tempdir().unwrap();
    let (store_dir, backups) = (dir.path().join("store"), dir.path().join("backups"));
    let store = full_store(&store_dir);
    super::super::recovery::tests::spoil_table(store, &store_dir, "template");
    let conn = Connection::open(store_dir.join("rimu.db")).unwrap();
    let blobs = BlobStore::open(&store_dir.join("messages")).unwrap();
    let error = back_up(&conn, (&blobs, &store_dir), &backups, BackupKind::Daily, NOW).unwrap_err();
    let BackupError::Store(error) = error else { panic!("{error:?}") };
    assert_eq!(error.problem(), Some(StoreProblem::Damaged));
    assert!(!backups.exists());
}

/// Whether a row lists its files matters to a recovery only: a backup does not
/// say it.
#[test]
fn a_backup_does_not_say_whether_files_were_listed() {
    let dir = tempfile::tempdir().unwrap();
    let store = full_store(&dir.path().join("store"));
    store.back_up_now(dir.path(), NOW).unwrap();
    let exported = dir.path().join("exported.rimubackup");
    store.export_backup(&exported, NOW).unwrap();
    for path in [automatic_backups(dir.path())[0].path.clone(), exported] {
        let data = Backup::read(&path).unwrap().data;
        assert!(!data.templates.is_empty() && data.all_drafts().count() == 2);
        let json = serde_json::to_string(&data).unwrap();
        assert!(!json.contains("file_list"));
    }
}
