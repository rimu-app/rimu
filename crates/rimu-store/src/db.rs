//! The [`Store`] handle: one writer connection plus a pool of readers.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::{Connection, OpenFlags, Transaction};

use crate::backup::{BackupError, BackupKind};
use crate::blobs::BlobStore;
use crate::damage::{self, StoreProblem, DAMAGE_SEEN};
use crate::error::{Result, StoreError};
use crate::fence::Removals;
use crate::mailbox_admin::MailboxAdmin;
use crate::schema;
use crate::unreadable_files::UnreadableFiles;

/// File name of the SQLite database inside the store directory.
pub(crate) const DB_NAME: &str = "rimu.db";
/// The database's file names while the app was called Kitte and, before
/// that, Shide (newest first). A store that still has one is renamed when it
/// is opened.
const LEGACY_DB_NAMES: [&str; 2] = ["kitte.db", "shide.db"];
/// What SQLite appends to the database's name for its write-ahead log and
/// shared-memory files, then nothing for the database itself. The database
/// goes last, so an interrupted rename is picked up again on the next open.
const DB_FILE_SUFFIXES: [&str; 3] = ["-wal", "-shm", ""];
/// Directory of raw message files inside the store directory.
pub(crate) const BLOBS_DIR: &str = "messages";
/// Directory inside the store's with the files of templates (see `templates.rs`).
pub(crate) const TEMPLATE_FILES_DIR: &str = "template-files";
/// Readers kept open for reuse.
const MAX_IDLE_READERS: usize = 4;

/// Rimu's local store.
///
/// Holds the SQLite metadata database and the raw message files. All writes
/// go through one connection guarded by a mutex; reads use separate
/// connections, which WAL mode lets run while a write is in progress. The
/// handle is `Send + Sync` and is shared by reference.
pub struct Store {
    /// Path of the database file.
    db_path: PathBuf,
    /// The single write connection.
    writer: Mutex<Connection>,
    /// Idle read-only connections.
    readers: Mutex<Vec<Connection>>,
    /// Raw message files.
    pub(crate) blobs: BlobStore,
    /// Directory with the files of templates, one file per random key.
    pub(crate) template_files: PathBuf,
    /// Accounts and mailboxes deleted since the store was opened, for the
    /// fences of sync passes (see `fence.rs`).
    pub(crate) removals: Mutex<Removals>,
    /// Folder changes the user is making on a server, per account, for the
    /// listing guard of sync passes (see `mailbox_admin.rs`).
    pub(crate) mailbox_admin: Mutex<MailboxAdmin>,
    /// Message files found missing or damaged since the store was opened
    /// (see `unreadable_files.rs`).
    pub(crate) unreadable: Mutex<UnreadableFiles>,
    /// Whether SQLite reported damage (see `damage.rs`).
    damage_seen: AtomicBool,
}

impl Store {
    /// Open the store in `dir`, creating and migrating it as needed.
    ///
    /// Input: the store directory, created when missing as one only its
    /// owner can enter ([`crate::create_private_dir`]). Returns the handle,
    /// or an error when the directory cannot be created, the database cannot
    /// be opened or is damaged, or its schema is newer than this build;
    /// [`StoreError::problem`] tells which. No backup is made before a
    /// migration; the app opens with [`Store::open_with_backups`].
    pub fn open(dir: &Path) -> Result<Self> {
        Self::open_with(dir, None)
    }

    /// [`Store::open`], making a backup of the local-only data before the
    /// schema is changed.
    ///
    /// Inputs: the store directory and the directory of automatic backups.
    /// A backup that cannot be made is logged and does not keep the store
    /// from opening, unless the reason is damage.
    pub fn open_with_backups(dir: &Path, backups: &Path) -> Result<Self> {
        Self::open_with(dir, Some(backups))
    }

    /// Open the store. Inputs: as [`Store::open_with_backups`].
    fn open_with(dir: &Path, backups: Option<&Path>) -> Result<Self> {
        crate::private_dir::create_private_dir(dir)?;
        // First of all: until a recovery is finished, a missing database is
        // no reason to take up an older one or to make a new one.
        if crate::backup::unfinished(dir) {
            return Err(StoreError::Damaged("its recovery was not finished".into()));
        }
        adopt_legacy_database(dir)?;
        let db_path = dir.join(DB_NAME);
        damage::check_file(&db_path, &dir.join(BLOBS_DIR))?;
        let writer = connect(&db_path)?;
        let seen = dir.join(DAMAGE_SEEN);
        let was_seen = seen.exists();
        damage::check(&writer, was_seen)?;
        if was_seen {
            tracing::info!("damage was seen earlier, but the full check of the database found none");
            std::fs::remove_file(&seen).map_err(|e| StoreError::io(&seen, e))?;
        }
        let blobs = BlobStore::open(&dir.join(BLOBS_DIR))?;
        let template_files = dir.join(TEMPLATE_FILES_DIR);
        let version = schema::version_of(&writer)?;
        if let Some(backups) = backups.filter(|_| version > 0 && version < schema::supported_version()) {
            back_up_before_update(&writer, (&blobs, &template_files), backups)?;
        }
        Self::finish_opening(dir, db_path, writer, blobs)
    }

    /// Open a database at a path of its own with the files of a store, for
    /// the new database of a recovery.
    ///
    /// Inputs: the database's path, created when missing, and the store
    /// directory whose message and template files it uses.
    pub(crate) fn open_files(db_path: &Path, dir: &Path) -> Result<Self> {
        let writer = connect(db_path)?;
        Self::finish_opening(dir, db_path.to_path_buf(), writer, BlobStore::open(&dir.join(BLOBS_DIR))?)
    }

    /// Migrate an opened database and make the handle.
    ///
    /// Inputs: the store directory, the database's path, the connection that
    /// will write and the message files.
    fn finish_opening(dir: &Path, db_path: PathBuf, mut writer: Connection, blobs: BlobStore) -> Result<Self> {
        schema::migrate(&mut writer)?;
        // One alias for a mailbox an older version stored twice.
        crate::senders::reconcile_equivalent_aliases(&mut writer)?;
        let template_files = dir.join(TEMPLATE_FILES_DIR);
        crate::private_dir::create_private_dir(&template_files)?;
        Ok(Self {
            db_path,
            writer: Mutex::new(writer),
            readers: Mutex::new(Vec::new()),
            blobs,
            template_files,
            removals: Mutex::new(Removals::default()),
            mailbox_admin: Mutex::new(MailboxAdmin::default()),
            unreadable: Mutex::new(UnreadableFiles::default()),
            damage_seen: AtomicBool::new(false),
        })
    }

    /// Close the store with everything in the database file and no log
    /// beside it.
    ///
    /// Returns an error when the log could not be written into the file.
    pub(crate) fn close(self) -> Result<()> {
        self.readers.into_inner().unwrap_or_else(|poisoned| poisoned.into_inner()).clear();
        let writer = self.writer.into_inner().unwrap_or_else(|poisoned| poisoned.into_inner());
        // Out of WAL mode, which takes the log in and deletes it; opening
        // the store turns it on again.
        writer.pragma_update(None, "journal_mode", "DELETE")?;
        writer.close().map_err(|(_, error)| error.into())
    }

    /// Whether SQLite reported damage since the store was opened.
    ///
    /// Returns true from the first such error on. The next open checks the
    /// whole database ([`crate::StoreProblem::Damaged`]).
    pub fn damage_seen(&self) -> bool {
        self.damage_seen.load(Ordering::Relaxed)
    }

    /// Take note of an error that means damage: for [`Store::damage_seen`],
    /// and as a file for the next open. Other errors are passed over.
    pub(crate) fn note_damage(&self, error: &StoreError) {
        if error.problem() != Some(StoreProblem::Damaged) || self.damage_seen.swap(true, Ordering::Relaxed) {
            return;
        }
        tracing::error!(%error, "the database is damaged");
        if let Some(dir) = self.db_path.parent() {
            if let Err(error) = std::fs::write(dir.join(DAMAGE_SEEN), b"") {
                tracing::warn!(%error, "could not note the damage for the next start");
            }
        }
    }

    /// Run `f` inside a write transaction.
    ///
    /// Input: a closure doing the writes. Inside [`Store::fenced`] the
    /// transaction first checks the fence, and fails without running the
    /// closure when it no longer holds. The transaction commits when the
    /// closure returns `Ok` and rolls back otherwise. Returns the closure's
    /// result.
    pub(crate) fn write<T>(&self, f: impl FnOnce(&Transaction<'_>) -> Result<T>) -> Result<T> {
        let mut conn = self.writer.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        self.write_with(&mut conn, f)
    }

    /// Run `f` inside a write transaction that is on the disk when this
    /// returns.
    ///
    /// Input: a closure doing the writes, as for [`Store::write`], after which
    /// a crash of the system or a power failure can lose the last commits.
    /// This one waits for the disk (some milliseconds), and for everything
    /// committed before. Returns the closure's result.
    pub(crate) fn write_to_disk<T>(&self, f: impl FnOnce(&Transaction<'_>) -> Result<T>) -> Result<T> {
        let mut conn = self.writer.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        conn.pragma_update(None, "fullfsync", true)?;
        conn.pragma_update(None, "synchronous", "FULL")?;
        let result = self.write_with(&mut conn, f);
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        conn.pragma_update(None, "fullfsync", false)?;
        result
    }

    /// The transaction of [`Store::write`].
    ///
    /// Inputs: the locked writer and the closure. Returns the closure's
    /// result.
    fn write_with<T>(&self, conn: &mut Connection, f: impl FnOnce(&Transaction<'_>) -> Result<T>) -> Result<T> {
        let run = || {
            let tx = conn.transaction()?;
            self.check_active_fence(&tx)?;
            let out = f(&tx)?;
            tx.commit()?;
            Ok(out)
        };
        run().inspect_err(|error| self.note_damage(error))
    }

    /// Run `f` with a read-only connection.
    ///
    /// Input: a closure doing the reads. Returns the closure's result. The
    /// connection goes back to the pool afterwards.
    pub(crate) fn read<T>(&self, f: impl FnOnce(&Connection) -> Result<T>) -> Result<T> {
        let pooled = self.readers.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).pop();
        let conn = match pooled {
            Some(conn) => conn,
            None => {
                let conn = Connection::open_with_flags(
                    &self.db_path,
                    OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
                )?;
                configure(&conn)?;
                conn
            }
        };
        let out = f(&conn);
        let mut readers = self.readers.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        if readers.len() < MAX_IDLE_READERS {
            readers.push(conn);
        }
        out.inspect_err(|error| self.note_damage(error))
    }
}

/// Open the connection that writes.
///
/// Input: the database file, created when missing. Returns the connection.
fn connect(db_path: &Path) -> Result<Connection> {
    let writer = Connection::open(db_path)?;
    configure(&writer)?;
    writer.pragma_update(None, "journal_mode", "WAL")?;
    // WAL + NORMAL survives application crashes; only an OS crash can
    // lose the last commits, which the next sync downloads again.
    writer.pragma_update(None, "synchronous", "NORMAL")?;
    Ok(writer)
}

/// Back up the local-only data of a database that is about to be migrated.
///
/// Inputs: the connection, the message files, the directory of template
/// files and the directory of backups. Returns an error only when the
/// database turns out to be damaged; anything else is logged, since a full
/// disk or a folder that cannot be written should not lock the user out.
fn back_up_before_update(conn: &Connection, files: (&BlobStore, &Path), backups: &Path) -> Result<()> {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |now| now.as_secs() as i64);
    match crate::backup::back_up(conn, files, backups, BackupKind::BeforeUpdate, now) {
        Ok(_) => Ok(()),
        Err(BackupError::Store(error)) if error.problem() == Some(StoreProblem::Damaged) => Err(error),
        Err(error) => {
            tracing::warn!(%error, "no backup was made before updating the database");
            Ok(())
        }
    }
}

/// Give a database stored under the app's former name its current name.
///
/// Input: the store directory. When it has `kitte.db` or `shide.db` (the
/// newest former name that exists is taken) and no `rimu.db`, the database
/// is renamed together with its write-ahead log, so commits that only the
/// log holds come along. A directory that already has `rimu.db` is left
/// alone. Returns an error when a file cannot be renamed or looked for; the
/// store is then not opened, so a new empty database never takes the place
/// of the existing one.
pub(crate) fn adopt_legacy_database(dir: &Path) -> Result<()> {
    let is_there = |name: &str| {
        let path = dir.join(name);
        path.try_exists().map_err(|e| StoreError::io(&path, e))
    };
    if is_there(DB_NAME)? {
        return Ok(());
    }
    let mut found = None;
    for name in LEGACY_DB_NAMES {
        if is_there(name)? {
            found = Some(name);
            break;
        }
    }
    let Some(legacy_name) = found else { return Ok(()) };
    for suffix in DB_FILE_SUFFIXES {
        let from = dir.join(format!("{legacy_name}{suffix}"));
        let to = dir.join(format!("{DB_NAME}{suffix}"));
        match std::fs::rename(&from, &to) {
            Ok(()) => {}
            // The log files exist only while there is something in them.
            Err(e) if e.kind() == std::io::ErrorKind::NotFound && !suffix.is_empty() => {}
            Err(e) => return Err(StoreError::io(&from, e)),
        }
    }
    Ok(())
}

/// Apply the per-connection settings shared by the writer and readers.
///
/// Input: a freshly opened connection. Returns an error if a pragma fails.
fn configure(conn: &Connection) -> Result<()> {
    conn.pragma_update(None, "foreign_keys", true)?;
    // The sidebar's counters follow the copies through triggers (see
    // counts.rs). With this on, a row replaced by INSERT OR REPLACE fires
    // its delete trigger too; without it the replaced copy would stay counted.
    conn.pragma_update(None, "recursive_triggers", true)?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A store written before a rename opens with everything in it, also
    /// what only its write-ahead log holds, and under the new file name.
    #[test]
    fn a_database_under_a_former_name_is_adopted_with_its_log() {
        for legacy_name in LEGACY_DB_NAMES {
            let dir = tempfile::tempdir().unwrap();
            {
                let store = Store::open(dir.path()).unwrap();
                store
                    .write(|tx| {
                        tx.execute("INSERT INTO account (email) VALUES ('me@example.com')", [])?;
                        Ok(())
                    })
                    .unwrap();
                // Copy the files as they are with the store still open, so the
                // insert is in the log and not yet in the database file.
                for suffix in ["", "-wal"] {
                    std::fs::copy(
                        dir.path().join(format!("{DB_NAME}{suffix}")),
                        dir.path().join(format!("{legacy_name}{suffix}")),
                    )
                    .unwrap();
                }
            }
            for suffix in DB_FILE_SUFFIXES {
                let _ = std::fs::remove_file(dir.path().join(format!("{DB_NAME}{suffix}")));
            }
            let count = |store: &Store| -> i64 {
                store.read(|conn| Ok(conn.query_row("SELECT count(*) FROM account", [], |r| r.get(0))?)).unwrap()
            };
            let store = Store::open(dir.path()).unwrap();
            assert_eq!(count(&store), 1, "{legacy_name}");
            assert!(dir.path().join(DB_NAME).exists());
            assert!(!dir.path().join(legacy_name).exists());
            assert!(!dir.path().join(format!("{legacy_name}-wal")).exists());
            drop(store);
            assert_eq!(count(&Store::open(dir.path()).unwrap()), 1, "opening again changes nothing");
        }
    }

    /// A rename interrupted after the log moved is finished on the next open.
    #[test]
    fn an_interrupted_adoption_is_finished() {
        for legacy_name in LEGACY_DB_NAMES {
            let dir = tempfile::tempdir().unwrap();
            drop(Store::open(dir.path()).unwrap());
            std::fs::rename(dir.path().join(DB_NAME), dir.path().join(legacy_name)).unwrap();
            std::fs::write(dir.path().join(format!("{DB_NAME}-shm")), b"").unwrap();
            drop(Store::open(dir.path()).unwrap());
            assert!(dir.path().join(DB_NAME).exists() && !dir.path().join(legacy_name).exists(), "{legacy_name}");
        }
    }

    /// With both files present the current one is used and the old one stays.
    #[test]
    fn a_current_database_wins_over_a_former_one() {
        for legacy_name in LEGACY_DB_NAMES {
            let dir = tempfile::tempdir().unwrap();
            drop(Store::open(dir.path()).unwrap());
            std::fs::write(dir.path().join(legacy_name), b"left alone").unwrap();
            drop(Store::open(dir.path()).unwrap());
            assert_eq!(std::fs::read(dir.path().join(legacy_name)).unwrap(), b"left alone", "{legacy_name}");
        }
    }

    /// With databases under both former names, the newer name is the one
    /// the app last used: it is adopted and the older file stays.
    #[test]
    fn the_newest_former_database_is_the_one_adopted() {
        let dir = tempfile::tempdir().unwrap();
        {
            let store = Store::open(dir.path()).unwrap();
            store.write(|tx| Ok(tx.execute("INSERT INTO account (email) VALUES ('me@example.com')", [])?)).unwrap();
        }
        std::fs::rename(dir.path().join(DB_NAME), dir.path().join("kitte.db")).unwrap();
        std::fs::write(dir.path().join("shide.db"), b"left alone").unwrap();
        let store = Store::open(dir.path()).unwrap();
        let count: i64 =
            store.read(|conn| Ok(conn.query_row("SELECT count(*) FROM account", [], |r| r.get(0))?)).unwrap();
        assert_eq!(count, 1);
        assert!(!dir.path().join("kitte.db").exists());
        assert_eq!(std::fs::read(dir.path().join("shide.db")).unwrap(), b"left alone");
    }

    #[test]
    fn opens_twice_and_rolls_back_failed_writes() {
        let dir = tempfile::tempdir().unwrap();
        {
            let store = Store::open(dir.path()).unwrap();
            let failed: Result<()> = store.write(|tx| {
                tx.execute("INSERT INTO account (email) VALUES ('a@x.io')", [])?;
                Err(StoreError::NotFound("forced"))
            });
            assert!(failed.is_err());
            store.write(|tx| Ok(tx.execute("INSERT INTO account (email) VALUES ('b@x.io')", [])?)).unwrap();
        }
        let store = Store::open(dir.path()).unwrap();
        let emails: Vec<String> = store
            .read(|conn| {
                let mut stmt = conn.prepare("SELECT email FROM account")?;
                let rows = stmt.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<Vec<String>>>()?;
                Ok(rows)
            })
            .unwrap();
        assert_eq!(emails, vec!["b@x.io"]);
    }

    #[test]
    fn store_is_shareable_across_threads() {
        fn assert_send_sync<T: Send + Sync>() {}
        assert_send_sync::<Store>();
    }
}
