//! Senders whose remote content always loads.

use rusqlite::params;

use crate::db::Store;
use crate::error::Result;

impl Store {
    /// Always load remote content from a sender.
    ///
    /// Inputs: the sender's address (case does not matter) and the current
    /// time in Unix seconds. Adding a sender twice keeps the first rule.
    pub fn allow_remote_sender(&self, email: &str, now: i64) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "INSERT OR IGNORE INTO remote_sender (email, added_at) VALUES (?1, ?2)",
                params![email.trim().to_lowercase(), now],
            )?;
            Ok(())
        })
    }

    /// Stop always loading remote content from a sender.
    ///
    /// Input: the sender's address. Returns whether there was such a rule.
    pub fn forget_remote_sender(&self, email: &str) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute("DELETE FROM remote_sender WHERE email = ?1", params![email.trim().to_lowercase()])? > 0)
        })
    }

    /// Whether remote content from a sender always loads.
    ///
    /// Input: the sender's address (case does not matter).
    pub fn is_remote_sender(&self, email: &str) -> Result<bool> {
        self.read(|conn| {
            Ok(conn.query_row(
                "SELECT EXISTS (SELECT 1 FROM remote_sender WHERE email = ?1)",
                params![email.trim().to_lowercase()],
                |row| row.get(0),
            )?)
        })
    }

    /// Every sender whose remote content always loads, by address.
    pub fn remote_senders(&self) -> Result<Vec<String>> {
        self.read(|conn| {
            let mut stmt = conn.prepare("SELECT email FROM remote_sender ORDER BY email")?;
            let rows = stmt.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<Vec<String>>>()?;
            Ok(rows)
        })
    }
}
