//! Lists of senders: the blocked ones, those whose remote content always
//! loads and those the user unsubscribed from.
//!
//! The lists are global, not per account. A list has each mailbox once
//! (`rimu_model::mailbox_key`) and keeps the address as it was given, tidied
//! (`rimu_model::mailbox_as_kept`). They are short, so they are searched row
//! by row.

use rimu_model::{mailbox_as_kept, same_mailbox};
use rusqlite::{params, Connection, Transaction};

use crate::error::Result;

/// One of the lists.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SenderList {
    /// Senders whose new Inbox mail goes to Junk.
    Blocked,
    /// Senders whose remote content always loads.
    Remote,
    /// Senders the user unsubscribed from.
    Unsubscribed,
}

impl SenderList {
    /// The table that holds the list.
    fn table(self) -> &'static str {
        match self {
            SenderList::Blocked => "blocked_sender",
            SenderList::Remote => "remote_sender",
            SenderList::Unsubscribed => "unsubscribe_request",
        }
    }

    /// Every sender on the list, each once.
    ///
    /// Input: a connection. Returns the addresses in order, each with the
    /// time it was added, Unix seconds. An older list may hold one mailbox in
    /// two spellings: the one added first stands for both.
    pub(crate) fn all(self, conn: &Connection) -> Result<Vec<(String, i64)>> {
        let mut listed: Vec<(String, i64)> = Vec::new();
        for (email, added_at) in self.rows(conn)? {
            match listed.iter_mut().find(|(known, _)| same_mailbox(known, &email)) {
                Some(known) if added_at < known.1 => *known = (email, added_at),
                Some(_) => {}
                None => listed.push((email, added_at)),
            }
        }
        listed.sort();
        Ok(listed)
    }

    /// The rows of the list as stored, in order of the address.
    ///
    /// Input: a connection.
    fn rows(self, conn: &Connection) -> Result<Vec<(String, i64)>> {
        let mut stmt = conn.prepare_cached(&format!("SELECT email, added_at FROM {} ORDER BY email", self.table()))?;
        let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    }

    /// Whether a sender is on the list.
    ///
    /// Inputs: a connection and the address, in any spelling of its mailbox.
    pub(crate) fn contains(self, conn: &Connection, email: &str) -> Result<bool> {
        Ok(self.all(conn)?.iter().any(|(listed, _)| same_mailbox(listed, email)))
    }

    /// Add a sender. One that is listed stays as it is.
    ///
    /// Inputs: the transaction, the address and the time, Unix seconds.
    /// Returns whether it was not listed before.
    pub(crate) fn add(self, tx: &Transaction<'_>, email: &str, added_at: i64) -> Result<bool> {
        if self.contains(tx, email)? {
            return Ok(false);
        }
        tx.prepare_cached(&format!("INSERT INTO {} (email, added_at) VALUES (?1, ?2)", self.table()))?
            .execute(params![mailbox_as_kept(email), added_at])?;
        Ok(true)
    }

    /// Take a sender off the list.
    ///
    /// Inputs: the transaction and the address, in any spelling of its
    /// mailbox. Returns the entry [`SenderList::all`] has for it, or `None`
    /// when it was not listed.
    pub(crate) fn remove(self, tx: &Transaction<'_>, email: &str) -> Result<Option<(String, i64)>> {
        let removed = self.all(tx)?.into_iter().find(|(listed, _)| same_mailbox(listed, email));
        for (listed, _) in self.rows(tx)?.iter().filter(|(listed, _)| same_mailbox(listed, email)) {
            tx.prepare_cached(&format!("DELETE FROM {} WHERE email = ?1", self.table()))?.execute([listed])?;
        }
        Ok(removed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::Store;

    #[test]
    fn a_mailbox_listed_twice_is_one_entry() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        store
            .write(|tx| {
                Ok(tx.execute_batch(
                    "INSERT INTO blocked_sender (email, added_at) VALUES
                         ('sales@b\u{fc}cher.example', 9), ('sales@xn--bcher-kva.example', 5), ('zed@example.test', 1)",
                )?)
            })
            .unwrap();
        let older = ("sales@xn--bcher-kva.example".to_string(), 5);
        let other = ("zed@example.test".to_string(), 1);
        let listed = || store.read(|conn| SenderList::Blocked.all(conn)).unwrap();
        assert_eq!(listed(), [older.clone(), other.clone()]);
        let removed = store.write(|tx| SenderList::Blocked.remove(tx, "sales@b\u{fc}cher.example")).unwrap();
        assert_eq!(removed, Some(older));
        assert_eq!(listed(), [other]);
    }

    #[test]
    fn a_domain_ending_in_sigma_is_blocked_once() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let address = "sales@example.\u{392}\u{38c}\u{39b}\u{39f}\u{3a3}";
        assert!(store.block_sender(address, 1).unwrap());
        assert!(store.is_blocked_sender(address).unwrap());
        assert!(!store.block_sender(address, 2).unwrap());
    }

    #[test]
    fn a_list_holds_mailboxes_not_spellings() {
        for list in [SenderList::Blocked, SenderList::Remote, SenderList::Unsubscribed] {
            let dir = tempfile::tempdir().unwrap();
            let store = Store::open(dir.path()).unwrap();
            let add = |email: &str, at: i64| store.write(|tx| list.add(tx, email, at)).unwrap();
            let has = |email: &str| store.read(|conn| list.contains(conn, email)).unwrap();
            assert!(add(" R\u{e9}mi@B\u{fc}cher.Example ", 100));
            assert!(has("R\u{e9}mi@xn--bcher-kva.example"), "{list:?}: the domain in its other spelling");
            assert!(!has("r\u{e9}mi@b\u{fc}cher.example"), "{list:?}: another mailbox");
            assert!(!has("Re\u{301}mi@b\u{fc}cher.example"), "{list:?}: another mailbox");
            assert!(!add("R\u{e9}mi@xn--bcher-kva.example", 200), "{list:?}: listed already");
            assert!(add("r\u{e9}mi@b\u{fc}cher.example", 300));

            let removed = store.write(|tx| list.remove(tx, "R\u{e9}mi@xn--bcher-kva.example")).unwrap();
            assert_eq!(removed, Some(("R\u{e9}mi@b\u{fc}cher.example".to_string(), 100)), "{list:?}");
            let left = store.read(|conn| list.all(conn)).unwrap();
            assert_eq!(left, [("r\u{e9}mi@b\u{fc}cher.example".to_string(), 300)], "{list:?}");
        }
    }
}
