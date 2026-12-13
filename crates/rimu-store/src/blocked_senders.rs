//! Blocked senders: new Inbox mail from them goes to Junk, unannounced.
//!
//! The list is global, not per account. Addresses are kept trimmed and
//! lower-cased, so every lookup ignores case and surrounding spaces. What
//! blocking does to arriving mail is decided by the rules step in
//! `rimu-core`; this module only keeps the list.

use rusqlite::params;

use crate::db::Store;
use crate::error::Result;

/// One blocked sender.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BlockedSender {
    /// The address, trimmed and lower-cased.
    pub email: String,
    /// When it was blocked, Unix seconds.
    pub added_at: i64,
}

/// The form an address is stored and looked up in.
///
/// Input: an address as typed or as read from a message. Returns it trimmed
/// and lower-cased.
fn key(email: &str) -> String {
    email.trim().to_lowercase()
}

impl Store {
    /// Block a sender.
    ///
    /// Inputs: the sender's address (case and surrounding spaces do not
    /// matter) and the time to record, Unix seconds: the current time for a
    /// new block, or the `added_at` of a [`BlockedSender`] that was removed,
    /// to put it back as it was (undo). Blocking a sender twice keeps the
    /// first time. Returns whether the sender was not blocked before.
    pub fn block_sender(&self, email: &str, added_at: i64) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute(
                "INSERT OR IGNORE INTO blocked_sender (email, added_at) VALUES (?1, ?2)",
                params![key(email), added_at],
            )? > 0)
        })
    }

    /// Unblock a sender.
    ///
    /// Input: the sender's address (case does not matter). Returns the
    /// removed entry, so that it can be put back with its time, or `None`
    /// when the sender was not blocked.
    pub fn unblock_sender(&self, email: &str) -> Result<Option<BlockedSender>> {
        self.write(|tx| {
            let mut stmt =
                tx.prepare_cached("DELETE FROM blocked_sender WHERE email = ?1 RETURNING email, added_at")?;
            let mut rows = stmt.query(params![key(email)])?;
            match rows.next()? {
                Some(row) => Ok(Some(BlockedSender { email: row.get(0)?, added_at: row.get(1)? })),
                None => Ok(None),
            }
        })
    }

    /// Whether a sender is blocked.
    ///
    /// Input: the sender's address (case and surrounding spaces do not
    /// matter). Returns true when it is on the list.
    pub fn is_blocked_sender(&self, email: &str) -> Result<bool> {
        self.read(|conn| {
            Ok(conn.query_row(
                "SELECT EXISTS (SELECT 1 FROM blocked_sender WHERE email = ?1)",
                params![key(email)],
                |row| row.get(0),
            )?)
        })
    }

    /// Every blocked sender, by address.
    ///
    /// Returns the entries ordered by address, each with the time it was
    /// blocked.
    pub fn blocked_senders(&self) -> Result<Vec<BlockedSender>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached("SELECT email, added_at FROM blocked_sender ORDER BY email")?;
            let rows = stmt
                .query_map([], |row| Ok(BlockedSender { email: row.get(0)?, added_at: row.get(1)? }))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An empty store in a fresh directory.
    fn fixture() -> (tempfile::TempDir, Store) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        (dir, store)
    }

    /// The listed addresses with their times.
    fn listed(store: &Store) -> Vec<(String, i64)> {
        store.blocked_senders().unwrap().into_iter().map(|b| (b.email, b.added_at)).collect()
    }

    #[test]
    fn blocking_is_kept_by_address_ignoring_case() {
        let (_dir, store) = fixture();
        assert!(!store.is_blocked_sender("spam@example.com").unwrap());
        assert!(store.block_sender("  Spam@Example.COM ", 100).unwrap());
        assert!(store.is_blocked_sender("SPAM@example.com").unwrap());
        assert!(store.is_blocked_sender(" spam@example.com").unwrap());
        assert!(!store.is_blocked_sender("other@example.com").unwrap());
        assert_eq!(listed(&store), [("spam@example.com".to_string(), 100)]);
    }

    #[test]
    fn blocking_twice_keeps_the_first_time() {
        let (_dir, store) = fixture();
        assert!(store.block_sender("spam@example.com", 100).unwrap());
        assert!(!store.block_sender("SPAM@example.com", 200).unwrap());
        assert_eq!(listed(&store), [("spam@example.com".to_string(), 100)]);
    }

    #[test]
    fn the_list_is_ordered_by_address() {
        let (_dir, store) = fixture();
        store.block_sender("zed@example.com", 1).unwrap();
        store.block_sender("anna@example.com", 3).unwrap();
        store.block_sender("Bob@example.com", 2).unwrap();
        assert_eq!(
            listed(&store),
            [
                ("anna@example.com".to_string(), 3),
                ("bob@example.com".to_string(), 2),
                ("zed@example.com".to_string(), 1)
            ]
        );
    }

    #[test]
    fn unblocking_returns_the_entry_and_undo_puts_it_back_as_it_was() {
        let (_dir, store) = fixture();
        store.block_sender("spam@example.com", 100).unwrap();
        let removed = store.unblock_sender("Spam@Example.com").unwrap();
        assert_eq!(removed, Some(BlockedSender { email: "spam@example.com".into(), added_at: 100 }));
        assert!(!store.is_blocked_sender("spam@example.com").unwrap());
        assert_eq!(store.unblock_sender("spam@example.com").unwrap(), None, "unblocking twice changes nothing");

        let removed = removed.unwrap();
        assert!(store.block_sender(&removed.email, removed.added_at).unwrap());
        assert_eq!(listed(&store), [("spam@example.com".to_string(), 100)]);
    }
}
