//! The [`Store`] handle: one writer connection plus a pool of readers.

use std::path::{Path, PathBuf};
use std::sync::Mutex;

use rusqlite::{Connection, OpenFlags, Transaction};

use crate::blobs::BlobStore;
use crate::error::{Result, StoreError};
use crate::schema;

/// File name of the SQLite database inside the store directory.
const DB_NAME: &str = "kitte.db";
/// The database's file name while the app was called Shide. A store that
/// still has it is renamed when it is opened.
const LEGACY_DB_NAME: &str = "shide.db";
/// What SQLite appends to the database's name for its write-ahead log and
/// shared-memory files, then nothing for the database itself. The database
/// goes last, so an interrupted rename is picked up again on the next open.
const DB_FILE_SUFFIXES: [&str; 3] = ["-wal", "-shm", ""];
/// Directory of raw message files inside the store directory.
const BLOBS_DIR: &str = "messages";
/// Readers kept open for reuse.
const MAX_IDLE_READERS: usize = 4;

/// Kitte's local store.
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
}

impl Store {
    /// Open the store in `dir`, creating and migrating it as needed.
    ///
    /// Input: the store directory. Returns the handle, or an error when the
    /// directory cannot be created, the database cannot be opened, or its
    /// schema is newer than this build.
    pub fn open(dir: &Path) -> Result<Self> {
        std::fs::create_dir_all(dir).map_err(|e| StoreError::io(dir, e))?;
        adopt_legacy_database(dir)?;
        let db_path = dir.join(DB_NAME);
        let mut writer = Connection::open(&db_path)?;
        writer.pragma_update(None, "journal_mode", "WAL")?;
        // WAL + NORMAL survives application crashes; only an OS crash can
        // lose the last commits, which the next sync downloads again.
        writer.pragma_update(None, "synchronous", "NORMAL")?;
        configure(&writer)?;
        schema::migrate(&mut writer)?;
        Ok(Self {
            db_path,
            writer: Mutex::new(writer),
            readers: Mutex::new(Vec::new()),
            blobs: BlobStore::open(&dir.join(BLOBS_DIR))?,
        })
    }

    /// Run `f` inside a write transaction.
    ///
    /// Input: a closure doing the writes. The transaction commits when the
    /// closure returns `Ok` and rolls back otherwise. Returns the closure's
    /// result.
    pub(crate) fn write<T>(&self, f: impl FnOnce(&Transaction<'_>) -> Result<T>) -> Result<T> {
        let mut conn = self.writer.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let tx = conn.transaction()?;
        let out = f(&tx)?;
        tx.commit()?;
        Ok(out)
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
        out
    }
}

/// Give a database stored under the app's former name its current name.
///
/// Input: the store directory. When it has `shide.db` and no `kitte.db`,
/// the database is renamed together with its write-ahead log, so commits
/// that only the log holds come along. A directory that already has
/// `kitte.db` is left alone. Returns an error when a file cannot be
/// renamed; the store is then not opened, so a new empty database never
/// takes the place of the existing one.
fn adopt_legacy_database(dir: &Path) -> Result<()> {
    if dir.join(DB_NAME).exists() || !dir.join(LEGACY_DB_NAME).exists() {
        return Ok(());
    }
    for suffix in DB_FILE_SUFFIXES {
        let from = dir.join(format!("{LEGACY_DB_NAME}{suffix}"));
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

    /// A store written before the rename opens with everything in it, also
    /// what only its write-ahead log holds, and under the new file name.
    #[test]
    fn a_database_under_the_former_name_is_adopted_with_its_log() {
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
                    dir.path().join(format!("{LEGACY_DB_NAME}{suffix}")),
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
        assert_eq!(count(&store), 1);
        assert!(dir.path().join(DB_NAME).exists());
        assert!(!dir.path().join(LEGACY_DB_NAME).exists());
        assert!(!dir.path().join(format!("{LEGACY_DB_NAME}-wal")).exists());
        drop(store);
        assert_eq!(count(&Store::open(dir.path()).unwrap()), 1, "opening again changes nothing");
    }

    /// A rename interrupted after the log moved is finished on the next open.
    #[test]
    fn an_interrupted_adoption_is_finished() {
        let dir = tempfile::tempdir().unwrap();
        drop(Store::open(dir.path()).unwrap());
        std::fs::rename(dir.path().join(DB_NAME), dir.path().join(LEGACY_DB_NAME)).unwrap();
        std::fs::write(dir.path().join(format!("{DB_NAME}-shm")), b"").unwrap();
        drop(Store::open(dir.path()).unwrap());
        assert!(dir.path().join(DB_NAME).exists() && !dir.path().join(LEGACY_DB_NAME).exists());
    }

    /// With both files present the current one is used and the old one stays.
    #[test]
    fn a_current_database_wins_over_a_former_one() {
        let dir = tempfile::tempdir().unwrap();
        drop(Store::open(dir.path()).unwrap());
        std::fs::write(dir.path().join(LEGACY_DB_NAME), b"left alone").unwrap();
        drop(Store::open(dir.path()).unwrap());
        assert_eq!(std::fs::read(dir.path().join(LEGACY_DB_NAME)).unwrap(), b"left alone");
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
