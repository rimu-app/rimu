//! Which came first: the server's answer to an action, or a sync's look at a
//! mailbox.
//!
//! A flush and a sync of the same account overlap. When a sync opened a
//! mailbox before the server answered an action, what it did not find there
//! may have been put there since. Both take a number from one counter in the
//! database (`reading_clock`, migration 0069): a mailbox keeps the one its
//! last whole reading began with, and an action the one of the server's last
//! word on it. Only a reading with the higher number can say that a copy the
//! action made is not there.

use rusqlite::{params, Transaction};

use crate::db::Store;
use crate::error::Result;
use crate::made_copies::record_findings;
use crate::types::MailboxId;

/// The place of a look at a mailbox in that order, taken before it is opened.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct ReadingStart(i64);

impl Store {
    /// Take a number for looks at mailboxes that begin now.
    ///
    /// To be called before the server is asked. Returns it for
    /// [`Store::mailbox_was_read`].
    pub fn start_reading(&self) -> Result<ReadingStart> {
        self.write(|tx| next_tick(tx).map(ReadingStart))
    }

    /// Record that a mailbox was read to its end: what the server had there
    /// is here, and nothing else is.
    ///
    /// Inputs: the mailbox, the number taken before it was opened and the
    /// UIDVALIDITY it was read under. Nothing is recorded for one that was
    /// renumbered or deleted here since. A later look that ended first keeps
    /// its number. What it shows of the copies that moves and added labels
    /// made there is recorded with it, for good.
    pub fn mailbox_was_read(&self, mailbox: MailboxId, start: ReadingStart, uidvalidity: Option<u32>) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE mailbox SET read_at = max(read_at, ?2) WHERE id = ?1 AND uidvalidity IS ?3",
                params![mailbox.0, start.0, uidvalidity],
            )?;
            record_findings(tx, mailbox)
        })
    }

    /// Record that the server does not have some mailboxes any more, so that
    /// there is nothing in them.
    ///
    /// Inputs: the mailboxes a complete listing did not name, as far as they
    /// are still stored, and the number taken before the server was asked for it.
    pub fn mailboxes_are_gone(&self, mailboxes: &[MailboxId], start: ReadingStart) -> Result<()> {
        self.write(|tx| {
            let mut stmt = tx.prepare_cached("UPDATE mailbox SET read_at = max(read_at, ?2) WHERE id = ?1")?;
            for mailbox in mailboxes {
                stmt.execute(params![mailbox.0, start.0])?;
                record_findings(tx, *mailbox)?;
            }
            Ok(())
        })
    }
}

/// The next number of the counter, in a transaction.
pub(crate) fn next_tick(tx: &Transaction<'_>) -> Result<i64> {
    Ok(tx.query_row("UPDATE reading_clock SET tick = tick + 1 RETURNING tick", [], |row| row.get(0))?)
}

/// Whether a mailbox was read to its end since the server's last word on an
/// action.
///
/// Inputs: the transaction, the mailbox and the action's number. A mailbox
/// that is gone was not.
pub(crate) fn read_since(tx: &Transaction<'_>, mailbox: MailboxId, answered_at: i64) -> Result<bool> {
    Ok(tx
        .prepare_cached("SELECT 1 FROM mailbox WHERE id = ?1 AND read_at > ?2")?
        .exists(params![mailbox.0, answered_at])?)
}
