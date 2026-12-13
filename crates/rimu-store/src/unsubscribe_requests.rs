//! Senders the user unsubscribed from.
//!
//! The list is global, not per account, and holds addresses trimmed and
//! lower-cased, so every lookup ignores case and surrounding spaces. An
//! entry only records that a request was made (a one-click POST that
//! succeeded, or an unsubscribe message queued); whether the sender stops is
//! up to the sender.

use rusqlite::params;

use crate::db::Store;
use crate::error::Result;

/// The form an address is stored and looked up in.
///
/// Input: an address as typed or as read from a message. Returns it trimmed
/// and lower-cased.
fn key(email: &str) -> String {
    email.trim().to_lowercase()
}

impl Store {
    /// Record that the user unsubscribed from a sender.
    ///
    /// Inputs: the sender's address (case and surrounding spaces do not
    /// matter) and the time of the request, Unix seconds. A second request
    /// keeps the first time. Returns whether the sender was not recorded
    /// before.
    pub fn add_unsubscribe_request(&self, email: &str, added_at: i64) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute(
                "INSERT OR IGNORE INTO unsubscribe_request (email, added_at) VALUES (?1, ?2)",
                params![key(email), added_at],
            )? > 0)
        })
    }

    /// Forget an unsubscribe request (for undo).
    ///
    /// Input: the sender's address (case does not matter). Returns whether
    /// it was recorded.
    pub fn remove_unsubscribe_request(&self, email: &str) -> Result<bool> {
        self.write(|tx| Ok(tx.execute("DELETE FROM unsubscribe_request WHERE email = ?1", params![key(email)])? > 0))
    }

    /// Whether the user unsubscribed from a sender.
    ///
    /// Input: the sender's address (case and surrounding spaces do not
    /// matter). Returns true when it is recorded.
    pub fn is_unsubscribe_requested(&self, email: &str) -> Result<bool> {
        self.read(|conn| {
            Ok(conn.query_row(
                "SELECT EXISTS (SELECT 1 FROM unsubscribe_request WHERE email = ?1)",
                params![key(email)],
                |row| row.get(0),
            )?)
        })
    }

    /// Every sender the user unsubscribed from.
    ///
    /// Returns the addresses, trimmed and lower-cased, ordered by address.
    pub fn unsubscribe_requests(&self) -> Result<Vec<String>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached("SELECT email FROM unsubscribe_request ORDER BY email")?;
            let rows = stmt.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<Vec<String>>>()?;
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

    /// The stored time of one entry.
    fn added_at(store: &Store, email: &str) -> i64 {
        store
            .read(|conn| {
                Ok(conn.query_row("SELECT added_at FROM unsubscribe_request WHERE email = ?1", [email], |row| {
                    row.get(0)
                })?)
            })
            .unwrap()
    }

    #[test]
    fn requests_are_kept_by_address_ignoring_case() {
        let (_dir, store) = fixture();
        assert!(!store.is_unsubscribe_requested("news@example.com").unwrap());
        assert!(store.add_unsubscribe_request("  News@Example.COM ", 100).unwrap());
        assert!(store.is_unsubscribe_requested("NEWS@example.com").unwrap());
        assert!(!store.is_unsubscribe_requested("other@example.com").unwrap());
        assert_eq!(store.unsubscribe_requests().unwrap(), ["news@example.com"]);
    }

    #[test]
    fn a_second_request_keeps_the_first_time() {
        let (_dir, store) = fixture();
        assert!(store.add_unsubscribe_request("news@example.com", 100).unwrap());
        assert!(!store.add_unsubscribe_request("NEWS@example.com", 200).unwrap());
        assert_eq!(added_at(&store, "news@example.com"), 100);
    }

    #[test]
    fn the_list_is_ordered_by_address_and_removal_forgets() {
        let (_dir, store) = fixture();
        store.add_unsubscribe_request("zed@example.com", 1).unwrap();
        store.add_unsubscribe_request("anna@example.com", 3).unwrap();
        store.add_unsubscribe_request("Bob@example.com", 2).unwrap();
        assert_eq!(store.unsubscribe_requests().unwrap(), ["anna@example.com", "bob@example.com", "zed@example.com"]);

        assert!(store.remove_unsubscribe_request(" BOB@example.com").unwrap());
        assert!(!store.remove_unsubscribe_request("bob@example.com").unwrap(), "removing twice changes nothing");
        assert!(!store.is_unsubscribe_requested("bob@example.com").unwrap());
        assert_eq!(store.unsubscribe_requests().unwrap(), ["anna@example.com", "zed@example.com"]);
    }
}
