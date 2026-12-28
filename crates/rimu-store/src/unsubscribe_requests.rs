//! Senders the user unsubscribed from.
//!
//! The list is global, not per account, and holds mailboxes: see
//! `sender_list`. An entry only records that a request was made (a one-click POST that
//! succeeded, or an unsubscribe message queued); whether the sender stops is
//! up to the sender.

use crate::db::Store;
use crate::error::Result;
use crate::sender_list::SenderList;

impl Store {
    /// Record that the user unsubscribed from a sender.
    ///
    /// Inputs: the sender's address (in any spelling of its
    /// mailbox) and the time of the request, Unix seconds. A second request
    /// keeps the first time. Returns whether the sender was not recorded
    /// before.
    pub fn add_unsubscribe_request(&self, email: &str, added_at: i64) -> Result<bool> {
        self.write(|tx| SenderList::Unsubscribed.add(tx, email, added_at))
    }

    /// Forget an unsubscribe request (for undo).
    ///
    /// Input: the sender's address (in any spelling of its mailbox). Returns whether
    /// it was recorded.
    pub fn remove_unsubscribe_request(&self, email: &str) -> Result<bool> {
        Ok(self.write(|tx| SenderList::Unsubscribed.remove(tx, email))?.is_some())
    }

    /// Whether the user unsubscribed from a sender.
    ///
    /// Input: the sender's address (in any spelling of its
    /// mailbox). Returns true when it is recorded.
    pub fn is_unsubscribe_requested(&self, email: &str) -> Result<bool> {
        self.read(|conn| SenderList::Unsubscribed.contains(conn, email))
    }

    /// Every sender the user unsubscribed from.
    ///
    /// Returns the addresses, ordered.
    pub fn unsubscribe_requests(&self) -> Result<Vec<String>> {
        Ok(self.read(|conn| SenderList::Unsubscribed.all(conn))?.into_iter().map(|(email, _)| email).collect())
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
