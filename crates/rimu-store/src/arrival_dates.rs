//! Dates for messages whose own date cannot be used.
//!
//! A message is listed by its `Date` header. One without a readable date
//! would sit at the bottom of every list, and one dated years ahead would
//! stay on top, so both get the time the server received them instead.

use rusqlite::{params, OptionalExtension};

use crate::types::MailboxId;
use crate::{Result, Store};

/// How far ahead of the clock a message's own date is believed, in seconds:
/// a day, for senders whose clock or time zone is wrong.
const BELIEVED_AHEAD_SECS: i64 = 86_400;

impl Store {
    /// The copies in a mailbox whose message has no usable date.
    ///
    /// Inputs: the mailbox and the current time in Unix seconds. Returns the
    /// UIDs of the server copies dated never, at or before 1970, or more
    /// than a day from now, in ascending order.
    pub fn misdated_copies(&self, mailbox: MailboxId, now: i64) -> Result<Vec<u32>> {
        self.read(|conn| {
            // One range of `mailbox_message_list` each.
            let mut stmt = conn.prepare_cached(
                "SELECT uid FROM mailbox_message WHERE mailbox_id = ?1 AND uid > 0 AND date IS NULL
                 UNION ALL SELECT uid FROM mailbox_message WHERE mailbox_id = ?1 AND uid > 0 AND date <= 0
                 UNION ALL SELECT uid FROM mailbox_message WHERE mailbox_id = ?1 AND uid > 0 AND date > ?2
                 ORDER BY uid",
            )?;
            let uids = stmt
                .query_map(params![mailbox.0, now + BELIEVED_AHEAD_SECS], |row| row.get(0))?
                .collect::<rusqlite::Result<Vec<u32>>>()?;
            Ok(uids)
        })
    }

    /// Date a message by the time the server received it.
    ///
    /// Inputs: the mailbox and UID of a copy [`Store::misdated_copies`]
    /// gave, when the server received it and the current time, both in Unix
    /// seconds; a time ahead of the current one counts as that. Every copy
    /// of the message gets the date, and the message is indexed again.
    /// Returns false when the copy is gone.
    pub fn date_by_arrival(&self, mailbox: MailboxId, uid: u32, received: i64, now: i64) -> Result<bool> {
        let date = received.min(now);
        self.write(|tx| {
            let message: Option<i64> = tx
                .query_row(
                    "SELECT message_id FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2",
                    params![mailbox.0, uid],
                    |row| row.get(0),
                )
                .optional()?;
            let Some(message) = message else { return Ok(false) };
            tx.execute(
                "UPDATE message SET date = ?2, indexed = 0, system_search = 0 WHERE id = ?1",
                params![message, date],
            )?;
            tx.execute("UPDATE mailbox_message SET date = ?2 WHERE message_id = ?1", params![message, date])?;
            Ok(true)
        })
    }
}
