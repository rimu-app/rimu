//! Schema migrations, tracked by SQLite's `PRAGMA user_version`.

use rusqlite::Connection;

use crate::error::{Result, StoreError};

/// Migration scripts in order; script `i` upgrades version `i` to `i + 1`.
const MIGRATIONS: &[&str] = &[
    include_str!("../migrations/0001_init.sql"),
    include_str!("../migrations/0002_actions.sql"),
    include_str!("../migrations/0003_outbox.sql"),
    include_str!("../migrations/0004_signature.sql"),
    include_str!("../migrations/0005_addresses.sql"),
    include_str!("../migrations/0006_gmail_ids.sql"),
    include_str!("../migrations/0007_drafts.sql"),
    include_str!("../migrations/0008_done_actions.sql"),
    include_str!("../migrations/0009_server_drafts.sql"),
    include_str!("../migrations/0010_account_auth.sql"),
    include_str!("../migrations/0011_remote_senders.sql"),
    include_str!("../migrations/0012_account_username.sql"),
    include_str!("../migrations/0013_sender_addresses.sql"),
    include_str!("../migrations/0014_outbox_times.sql"),
    include_str!("../migrations/0015_draft_forward_of.sql"),
    include_str!("../migrations/0016_sender_logos.sql"),
    include_str!("../migrations/0017_tracker_list.sql"),
    include_str!("../migrations/0018_outbox_thread.sql"),
    include_str!("../migrations/0019_system_search.sql"),
];

/// Bring the database up to the newest schema version.
///
/// Input: an open connection. Each pending script runs in its own
/// transaction together with the version bump, so a failed migration leaves
/// the database at the previous version. Returns the resulting version, or
/// [`StoreError::SchemaTooNew`] if the file comes from a newer build.
pub(crate) fn migrate(conn: &mut Connection) -> Result<u32> {
    let supported = MIGRATIONS.len() as u32;
    let mut version: u32 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    if version > supported {
        return Err(StoreError::SchemaTooNew { found: version, supported });
    }
    while version < supported {
        let tx = conn.transaction()?;
        tx.execute_batch(MIGRATIONS[version as usize])?;
        version += 1;
        tx.pragma_update(None, "user_version", version)?;
        tx.commit()?;
    }
    Ok(version)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn migrates_fresh_database_and_is_idempotent() {
        let mut conn = Connection::open_in_memory().unwrap();
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        assert_eq!(migrate(&mut conn).unwrap(), MIGRATIONS.len() as u32);
        let tables: u32 = conn
            .query_row("SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = 'message'", [], |r| r.get(0))
            .unwrap();
        assert_eq!(tables, 1);
    }

    #[test]
    fn refuses_a_newer_schema() {
        let mut conn = Connection::open_in_memory().unwrap();
        conn.pragma_update(None, "user_version", 999).unwrap();
        assert!(matches!(migrate(&mut conn), Err(StoreError::SchemaTooNew { found: 999, .. })));
    }
}
