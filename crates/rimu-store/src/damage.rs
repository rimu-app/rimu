//! Telling why the database cannot be used, and noticing damage.
//!
//! [`StoreError::problem`] sorts an error by what can be done about it. Only
//! [`StoreProblem::Damaged`] is a case for recovery (`backup/recovery.rs`).
//!
//! Two checks look for damage. [`check`] runs whenever the store is opened
//! and takes a few milliseconds whatever the size of the database: it reads
//! the header, the schema, every row of the small tables that exist only on
//! this Mac, and both ends of the two big tables of mail. A file that is
//! empty, cut short, overwritten at its start or no database at all is
//! caught, and so is a bad page under the local-only data. A bad page in the
//! middle of the mail tables, in an index, or in a long text's overflow
//! pages is not; SQLite reports that when it reads the page. The store then
//! leaves a mark ([`DAMAGE_SEEN`]), and the next open runs SQLite's full
//! check, which takes seconds on a large database.

use std::path::Path;

use rusqlite::{Connection, ErrorCode};

use crate::error::{Result, StoreError};

/// The file in the store directory that says damage was seen while running.
pub(crate) const DAMAGE_SEEN: &str = "damage-seen";

/// The tables every migrated database has.
const ALWAYS_THERE: [&str; 4] = ["account", "mailbox", "message", "mailbox_message"];

/// Why the database cannot be used, by what can be done about it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum StoreProblem {
    /// Its content is damaged. Recovery helps.
    Damaged,
    /// A newer version of Rimu wrote it. Updating Rimu helps.
    NewerVersion,
    /// Rimu may not read or write the file or its folder.
    NoPermission,
    /// The disk is full.
    DiskFull,
    /// Another process is using it.
    InUse,
}

impl StoreProblem {
    /// Every problem, for iteration in tests.
    pub const ALL: [StoreProblem; 5] = [
        StoreProblem::Damaged,
        StoreProblem::NewerVersion,
        StoreProblem::NoPermission,
        StoreProblem::DiskFull,
        StoreProblem::InUse,
    ];

    /// The problem an I/O error stands for, by its kind.
    ///
    /// Input: the error. Returns `None` for every other kind of failure.
    pub fn of_io(error: &std::io::Error) -> Option<Self> {
        match error.kind() {
            std::io::ErrorKind::PermissionDenied | std::io::ErrorKind::ReadOnlyFilesystem => {
                Some(StoreProblem::NoPermission)
            }
            std::io::ErrorKind::StorageFull | std::io::ErrorKind::QuotaExceeded => Some(StoreProblem::DiskFull),
            // Deliberate fallback: the system has many kinds and adds new ones.
            _ => None,
        }
    }
}

impl StoreError {
    /// What kind of trouble with the database or the disk an error is.
    ///
    /// Returns the problem, or `None` for an error that says nothing about
    /// the database as a whole (a missing row, a value this build does not
    /// know, a statement that failed) and for I/O errors of no known kind.
    pub fn problem(&self) -> Option<StoreProblem> {
        match self {
            StoreError::Sqlite(error) => sqlite_problem(error),
            StoreError::Io { source, .. } => StoreProblem::of_io(source),
            StoreError::SchemaTooNew { .. } => Some(StoreProblem::NewerVersion),
            StoreError::Damaged(_) => Some(StoreProblem::Damaged),
            StoreError::NotFound(_)
            | StoreError::MovePending
            | StoreError::NotDeletable
            | StoreError::Corrupt(_) => None,
        }
    }
}

/// The problem an SQLite error stands for, by its result code.
fn sqlite_problem(error: &rusqlite::Error) -> Option<StoreProblem> {
    match error.sqlite_error()?.code {
        ErrorCode::DatabaseCorrupt | ErrorCode::NotADatabase => Some(StoreProblem::Damaged),
        ErrorCode::DatabaseBusy | ErrorCode::DatabaseLocked | ErrorCode::FileLockingProtocolFailed => {
            Some(StoreProblem::InUse)
        }
        ErrorCode::DiskFull => Some(StoreProblem::DiskFull),
        ErrorCode::CannotOpen | ErrorCode::PermissionDenied | ErrorCode::ReadOnly => Some(StoreProblem::NoPermission),
        // Deliberate fallback: the enum may grow, and every other code is
        // about one statement or a fault of the disk that has no own answer.
        _ => None,
    }
}

/// Check the database file before SQLite sees it: SQLite would make a new,
/// empty database in place of one that is gone.
///
/// Inputs: the database file and the directory of message files. Returns
/// [`StoreError::Damaged`] when the file is missing or empty although there
/// is mail, or the I/O error when it cannot be told whether there is.
pub(crate) fn check_file(db: &Path, messages: &Path) -> Result<()> {
    let length = match std::fs::metadata(db) {
        Ok(found) => found.len(),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => 0,
        Err(e) => return Err(StoreError::io(db, e)),
    };
    if length > 0 {
        return Ok(());
    }
    let mut has_mail = false;
    match std::fs::read_dir(messages) {
        Ok(entries) => {
            for entry in entries {
                let kind = entry.and_then(|entry| entry.file_type()).map_err(|e| StoreError::io(messages, e))?;
                has_mail |= kind.is_dir();
            }
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(StoreError::io(messages, e)),
    }
    // An empty file with a log beside it is a database whose first commits
    // are still in the log.
    let mut log = db.as_os_str().to_os_string();
    log.push("-wal");
    let has_log = match std::fs::metadata(&log) {
        Ok(log) => log.len() > 0,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => false,
        Err(e) => return Err(StoreError::io(Path::new(&log), e)),
    };
    if has_mail && !has_log {
        return Err(StoreError::Damaged("the database file is missing or empty, but there is mail".into()));
    }
    Ok(())
}

/// Look for damage in an open database.
///
/// Inputs: the connection and whether to run SQLite's full check
/// (`integrity_check`), whose time grows with the database, instead of the
/// quick look described at the top. Returns [`StoreError::Damaged`] when
/// something is wrong, or the error of a statement: a code that means
/// damage is told by [`StoreError::problem`].
pub(crate) fn check(conn: &Connection, full: bool) -> Result<()> {
    let version = crate::schema::version_of(conn)?;
    let tables: Vec<String> = conn
        .prepare("SELECT name FROM sqlite_master WHERE type = 'table'")?
        .query_map([], |row| row.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    let has = |name: &str| tables.iter().any(|table| table == name);
    if version > 0 {
        if let Some(gone) = ALWAYS_THERE.iter().find(|name| !has(name)) {
            return Err(StoreError::Damaged(format!("the table {gone} is gone")));
        }
    }
    if full {
        let found: String = conn.query_row("PRAGMA integrity_check(1)", [], |row| row.get(0))?;
        return if found == "ok" { Ok(()) } else { Err(StoreError::Damaged(found)) };
    }
    for table in crate::backup::local_tables().filter(|name| has(name)) {
        read_all(conn, &format!("SELECT * FROM \"{table}\" NOT INDEXED"))?;
    }
    for table in ["message", "mailbox_message"].into_iter().filter(|name| has(name)) {
        let key = if table == "message" { "id" } else { "mailbox_id" };
        for direction in ["ASC", "DESC"] {
            read_all(conn, &format!("SELECT * FROM {table} NOT INDEXED ORDER BY {key} {direction} LIMIT 1"))?;
        }
    }
    Ok(())
}

/// Read every value a query returns, long texts to their end, and drop them.
///
/// Inputs: the connection and the query. Returns the first error.
fn read_all(conn: &Connection, sql: &str) -> Result<()> {
    let mut stmt = conn.prepare(sql)?;
    let columns = stmt.column_count();
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        for column in 0..columns {
            row.get_ref(column)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An SQLite failure with a result code.
    fn sqlite(code: i32) -> StoreError {
        StoreError::Sqlite(rusqlite::Error::SqliteFailure(rusqlite::ffi::Error::new(code), None))
    }

    /// An I/O failure with a system error number.
    fn io(number: i32) -> StoreError {
        StoreError::io("x", std::io::Error::from_raw_os_error(number))
    }

    /// Every problem is told from at least one error, and only damage from
    /// the codes that mean damage.
    #[test]
    fn errors_are_sorted_by_what_can_be_done() {
        use rusqlite::ffi;
        for problem in StoreProblem::ALL {
            let errors = match problem {
                StoreProblem::Damaged => vec![
                    sqlite(ffi::SQLITE_CORRUPT),
                    sqlite(ffi::SQLITE_CORRUPT_INDEX),
                    sqlite(ffi::SQLITE_NOTADB),
                    StoreError::Damaged("x".into()),
                ],
                StoreProblem::NewerVersion => vec![StoreError::SchemaTooNew { found: 2, supported: 1 }],
                StoreProblem::NoPermission => {
                    vec![sqlite(ffi::SQLITE_CANTOPEN), sqlite(ffi::SQLITE_READONLY), io(13 /* EACCES */)]
                }
                StoreProblem::DiskFull => vec![sqlite(ffi::SQLITE_FULL), io(28 /* ENOSPC */)],
                StoreProblem::InUse => vec![sqlite(ffi::SQLITE_BUSY), sqlite(ffi::SQLITE_LOCKED)],
            };
            for error in errors {
                assert_eq!(error.problem(), Some(problem), "{error:?}");
            }
        }
        for other in [
            sqlite(ffi::SQLITE_CONSTRAINT),
            sqlite(ffi::SQLITE_IOERR),
            StoreError::Corrupt("x".into()),
            StoreError::NotFound("x"),
            StoreError::MovePending,
        ] {
            assert_eq!(other.problem(), None, "{other:?}");
        }
    }

    /// Without a database, a directory of messages that cannot be read is
    /// not one without mail.
    #[cfg(unix)]
    #[test]
    fn messages_that_cannot_be_read_are_not_no_messages() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let (db, messages) = (dir.path().join("rimu.db"), dir.path().join("messages"));
        check_file(&db, &messages).unwrap();
        std::fs::create_dir(&messages).unwrap();
        check_file(&db, &messages).unwrap();
        let mode = |mode| std::fs::set_permissions(&messages, std::fs::Permissions::from_mode(mode)).unwrap();
        mode(0o000);
        let refused = check_file(&db, &messages).unwrap_err();
        mode(0o700);
        assert_eq!(refused.problem(), Some(StoreProblem::NoPermission), "{refused:?}");
        std::fs::create_dir(messages.join("ab")).unwrap();
        assert_eq!(check_file(&db, &messages).unwrap_err().problem(), Some(StoreProblem::Damaged));
    }
}
