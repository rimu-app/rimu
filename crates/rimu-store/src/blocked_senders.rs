//! Blocked senders: new Inbox mail from them goes to Junk, unannounced.
//!
//! The list is global, not per account, and holds mailboxes: see
//! `sender_list`. What blocking does to arriving mail is decided by the rules
//! step in `rimu-core`; this module only keeps the list.

use crate::db::Store;
use crate::error::Result;
use crate::sender_list::SenderList;

/// One blocked sender.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BlockedSender {
    /// The address (`rimu_model::mailbox_as_kept`).
    pub email: String,
    /// When it was blocked, Unix seconds.
    pub added_at: i64,
}

impl Store {
    /// Block a sender.
    ///
    /// Inputs: the sender's address (in any spelling of its
    /// mailbox) and the time to record, Unix seconds: the current time for a
    /// new block, or the `added_at` of a [`BlockedSender`] that was removed,
    /// to put it back as it was (undo). Blocking a sender twice keeps the
    /// first time. Returns whether the sender was not blocked before.
    pub fn block_sender(&self, email: &str, added_at: i64) -> Result<bool> {
        self.write(|tx| SenderList::Blocked.add(tx, email, added_at))
    }

    /// Unblock a sender.
    ///
    /// Input: the sender's address (in any spelling of its mailbox). Returns the
    /// removed entry, so that it can be put back with its time, or `None`
    /// when the sender was not blocked.
    pub fn unblock_sender(&self, email: &str) -> Result<Option<BlockedSender>> {
        let removed = self.write(|tx| SenderList::Blocked.remove(tx, email))?;
        Ok(removed.map(|(email, added_at)| BlockedSender { email, added_at }))
    }

    /// Whether a sender is blocked.
    ///
    /// Input: the sender's address (in any spelling of its
    /// mailbox). Returns true when it is on the list.
    pub fn is_blocked_sender(&self, email: &str) -> Result<bool> {
        self.read(|conn| SenderList::Blocked.contains(conn, email))
    }

    /// Every blocked sender, by address.
    ///
    /// Returns the entries ordered by address, each with the time it was
    /// blocked.
    pub fn blocked_senders(&self) -> Result<Vec<BlockedSender>> {
        let listed = self.read(|conn| SenderList::Blocked.all(conn))?;
        Ok(listed.into_iter().map(|(email, added_at)| BlockedSender { email, added_at }).collect())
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
