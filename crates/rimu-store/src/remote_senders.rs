//! Senders whose remote content always loads.

use crate::db::Store;
use crate::error::Result;
use crate::sender_list::SenderList;

impl Store {
    /// Always load remote content from a sender.
    ///
    /// Inputs: the sender's address (in any spelling of its mailbox) and the current
    /// time in Unix seconds. Adding a sender twice keeps the first rule.
    pub fn allow_remote_sender(&self, email: &str, now: i64) -> Result<()> {
        self.write(|tx| SenderList::Remote.add(tx, email, now))?;
        Ok(())
    }

    /// Stop always loading remote content from a sender.
    ///
    /// Input: the sender's address. Returns whether there was such a rule.
    pub fn forget_remote_sender(&self, email: &str) -> Result<bool> {
        Ok(self.write(|tx| SenderList::Remote.remove(tx, email))?.is_some())
    }

    /// Whether remote content from a sender always loads.
    ///
    /// Input: the sender's address (in any spelling of its mailbox).
    pub fn is_remote_sender(&self, email: &str) -> Result<bool> {
        self.read(|conn| SenderList::Remote.contains(conn, email))
    }

    /// Every sender whose remote content always loads, by address.
    pub fn remote_senders(&self) -> Result<Vec<String>> {
        Ok(self.read(|conn| SenderList::Remote.all(conn))?.into_iter().map(|(email, _)| email).collect())
    }
}
