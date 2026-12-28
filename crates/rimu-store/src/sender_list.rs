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

    /// Every sender on the list.
    ///
    /// Input: a connection. Returns the addresses in order, each with the
    /// time it was added, Unix seconds.
    pub(crate) fn all(self, conn: &Connection) -> Result<Vec<(String, i64)>> {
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
    /// mailbox. Returns the address as it was listed and the time it was
    /// added, or `None` when it was not listed.
    pub(crate) fn remove(self, tx: &Transaction<'_>, email: &str) -> Result<Option<(String, i64)>> {
        let mut removed = None;
        for (listed, added_at) in self.all(tx)?.into_iter().filter(|(listed, _)| same_mailbox(listed, email)) {
            tx.prepare_cached(&format!("DELETE FROM {} WHERE email = ?1", self.table()))?.execute([&listed])?;
            removed = removed.or(Some((listed, added_at)));
        }
        Ok(removed)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::Store;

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
