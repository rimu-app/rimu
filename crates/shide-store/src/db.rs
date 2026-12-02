//! The [`Store`] handle: one writer connection plus a pool of readers.

use std::path::{Path, PathBuf};
use std::sync::Mutex;

use rusqlite::{Connection, OpenFlags, Transaction};

use crate::blobs::BlobStore;
use crate::error::{Result, StoreError};
use crate::schema;

/// File name of the SQLite database inside the store directory.
const DB_NAME: &str = "shide.db";
/// Directory of raw message files inside the store directory.
const BLOBS_DIR: &str = "messages";
/// Readers kept open for reuse.
const MAX_IDLE_READERS: usize = 4;

/// Shide's local store.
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
