//! Checks that the statements run for every message, or for the first list
//! the app shows, find their rows through an index.
//!
//! A statement that reads a whole table is not wrong, only slow, and only
//! with a lot of mail, so no other test notices. These read SQLite's own
//! description of how it would run each statement (`EXPLAIN QUERY PLAN`).

use rusqlite::{Connection, ToSql};

use crate::db::Store;
use crate::outbox::BLOB_IN_USE;
use crate::outgoing_threads::FILED_BY_HEADER_ID;

/// An empty store with the current schema.
///
/// Returns the store and the directory it lives in.
fn store() -> (tempfile::TempDir, Store) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    (dir, store)
}

/// How SQLite would run a statement.
///
/// Inputs: a connection, the statement and its parameters. Returns the
/// steps of the plan, one line each.
fn plan(conn: &Connection, sql: &str, params: &[&dyn ToSql]) -> Vec<String> {
    let mut stmt = conn.prepare(&format!("EXPLAIN QUERY PLAN {sql}")).unwrap();
    stmt.query_map(params, |row| row.get(3)).unwrap().collect::<rusqlite::Result<Vec<String>>>().unwrap()
}

/// Whether a step of a plan reads a whole table (or a whole index of it).
///
/// Inputs: the plan and the table's name or alias in the statement.
fn scans(plan: &[String], table: &str) -> bool {
    plan.iter().any(|step| step == &format!("SCAN {table}") || step.starts_with(&format!("SCAN {table} ")))
}

/// The lookups of a message by its Message-ID use the index on it: the one
/// made for every downloaded message, and the ones for the message a draft
/// answers or forwards (as written in `drafts.rs`).
#[test]
fn a_message_id_is_looked_up_through_its_index() {
    const ANSWERED: &str = "SELECT id FROM message WHERE account_id = ?1 AND message_id = ?2 ORDER BY id LIMIT 1";
    let (_dir, store) = store();
    let uses_index =
        |plan: &[String]| plan.iter().any(|step| step.contains("message_by_header_id (account_id=? AND message_id=?)"));
    store
        .read(|conn| {
            let filed = plan(conn, FILED_BY_HEADER_ID, &[&1i64, &"a@x", &-1i64]);
            assert!(uses_index(&filed) && !scans(&filed, "m"), "{filed:#?}");
            let answered = plan(conn, ANSWERED, &[&1i64, &"a@x"]);
            assert!(uses_index(&answered) && !scans(&answered, "message"), "{answered:#?}");
            Ok(())
        })
        .unwrap();
}

/// Checking whether a file is still used, which happens for every deleted
/// message, does not read the whole message table.
#[test]
fn a_files_use_is_checked_without_reading_every_message() {
    let (_dir, store) = store();
    store
        .read(|conn| {
            let steps = plan(conn, BLOB_IN_USE, &[&&[0u8; 32][..]]);
            assert!(steps.iter().any(|step| step.contains("(account_id=? AND content_hash=?)")), "{steps:#?}");
            assert!(!scans(&steps, "message") && !scans(&steps, "m"), "{steps:#?}");
            Ok(())
        })
        .unwrap();
}
