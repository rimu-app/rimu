//! The outbox: mail waiting to be sent.
//!
//! A message is queued with its undo-send delay, sent by the sync engine when
//! due, and then (on servers that do not do it themselves) copied into the
//! Sent mailbox. Until it is sent it can be cancelled.

use rusqlite::{params, OptionalExtension, Row};

use crate::blobs::ContentHash;
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::types::AccountId;

/// Row id of an outbox entry.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct OutboxId(pub i64);

/// Where an outgoing message is on its way out.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum OutboxState {
    /// Waiting to be handed to the SMTP server.
    Queued,
    /// Accepted by the SMTP server; still to be copied to the Sent mailbox.
    Sent,
    /// Refused for good; kept so the user can see why and edit or discard it.
    Failed,
}

impl OutboxState {
    /// Every state, for iteration in tests.
    pub const ALL: [OutboxState; 3] = [OutboxState::Queued, OutboxState::Sent, OutboxState::Failed];

    /// The state's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            OutboxState::Queued => "queued",
            OutboxState::Sent => "sent",
            OutboxState::Failed => "failed",
        }
    }

    /// Parse a stored state name.
    ///
    /// Input: the database text. Returns the state, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        OutboxState::ALL
            .into_iter()
            .find(|state| state.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("outbox state {text:?}")))
    }
}

/// One outgoing message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutboxItem {
    /// Row id.
    pub id: OutboxId,
    /// Sending account.
    pub account: AccountId,
    /// Envelope sender address.
    pub mail_from: String,
    /// Envelope recipient addresses (To, Cc and Bcc).
    pub rcpt_to: Vec<String>,
    /// Subject, for display.
    pub subject: String,
    /// Where the message is on its way out.
    pub state: OutboxState,
    /// How many times sending was attempted.
    pub attempts: u32,
    /// Why the last attempt failed, if it did.
    pub last_error: Option<String>,
    /// When it was queued, Unix seconds (0 for entries older than this field).
    pub queued_at: i64,
    /// Unix seconds before which it is not sent (the undo-send delay).
    pub not_before: i64,
    /// When sending was last attempted and failed, Unix seconds.
    pub last_attempt: Option<i64>,
    /// The start of its text, shown in its thread and conversation row while it waits.
    pub preview: String,
}

/// A message to put in the outbox.
#[derive(Debug, Clone, Copy)]
pub struct NewOutgoing<'a> {
    /// Sending account.
    pub account: AccountId,
    /// The complete raw message.
    pub raw: &'a [u8],
    /// Envelope sender address.
    pub mail_from: &'a str,
    /// Envelope recipient addresses (To, Cc and Bcc).
    pub rcpt_to: &'a [String],
    /// Subject, for display.
    pub subject: &'a str,
    /// The Message-ID of the message it replies to or forwards, which puts
    /// it in that conversation; `None` for mail that starts one.
    pub thread_anchor: Option<&'a str>,
    /// The start of its text.
    pub preview: &'a str,
}

/// Columns selected for an [`OutboxItem`], in the order [`item_from_row`] reads them.
const ITEM_COLUMNS: &str = "id, account_id, mail_from, rcpt_to, subject, state, attempts, last_error, queued_at, \
     not_before, last_attempt, preview";

impl Store {
    /// Queue a message for sending.
    ///
    /// Inputs: the message with its envelope, the current time in Unix
    /// seconds and the undo-send delay in seconds. Returns the outbox id, or
    /// [`StoreError::NotFound`] when there are no recipients.
    pub fn enqueue_outgoing(&self, message: &NewOutgoing<'_>, now: i64, delay: i64) -> Result<OutboxId> {
        let NewOutgoing { account, raw, mail_from, rcpt_to, subject, thread_anchor, preview } = *message;
        if rcpt_to.is_empty() {
            return Err(StoreError::NotFound("recipient"));
        }
        let hash = self.blobs.put(raw)?;
        self.write(|tx| {
            tx.execute(
                "INSERT INTO outbox (account_id, content_hash, mail_from, rcpt_to, subject, not_before, queued_at,
                                     thread_anchor, preview)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
                params![
                    account.0,
                    &hash.0[..],
                    mail_from,
                    rcpt_to.join("\n"),
                    subject,
                    now + delay,
                    now,
                    thread_anchor,
                    preview
                ],
            )?;
            Ok(OutboxId(tx.last_insert_rowid()))
        })
    }

    /// Cancel a queued message (undo send).
    ///
    /// Input: the outbox id. Returns true when the message was still queued
    /// (or failed) and is now gone, false when it has already been sent.
    pub fn cancel_outgoing(&self, id: OutboxId) -> Result<bool> {
        let hash: Option<Vec<u8>> = self.write(|tx| {
            Ok(tx
                .query_row(
                    "DELETE FROM outbox WHERE id = ?1 AND state IN ('queued', 'failed') RETURNING content_hash",
                    [id.0],
                    |row| row.get(0),
                )
                .optional()?)
        })?;
        match hash {
            Some(hash) => {
                self.remove_blob_if_unused(&ContentHash::from_slice(&hash)?)?;
                Ok(true)
            }
            None => Ok(false),
        }
    }

    /// One outbox entry.
    ///
    /// Input: its id. Returns the entry, or `None` when it is gone (sent and
    /// filed, or cancelled).
    pub fn outgoing(&self, id: OutboxId) -> Result<Option<OutboxItem>> {
        Ok(self.outbox_query("id = ?1", params![id.0])?.into_iter().next())
    }

    /// Everything still waiting to go out, across accounts, newest first:
    /// queued and failed messages (sent ones that only await their copy in
    /// the Sent mailbox are left out).
    pub fn waiting_outgoing(&self) -> Result<Vec<OutboxItem>> {
        let mut items = self.outbox_query("state IN ('queued', 'failed') AND ?1", params![true])?;
        items.reverse();
        Ok(items)
    }

    /// Put a queued or failed message at the front of the line: it becomes
    /// due at once and a permanent failure is cleared for another attempt.
    ///
    /// Input: the outbox id. Returns false when the message is no longer
    /// waiting (already sent or cancelled).
    pub fn retry_outgoing(&self, id: OutboxId) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute(
                "UPDATE outbox SET state = 'queued', not_before = 0 WHERE id = ?1 AND state IN ('queued', 'failed')",
                [id.0],
            )? > 0)
        })
    }

    /// Every outbox entry of an account, oldest first.
    pub fn outbox(&self, account: AccountId) -> Result<Vec<OutboxItem>> {
        self.outbox_query("account_id = ?1", params![account.0])
    }

    /// Queued messages of an account that are due, oldest first.
    ///
    /// Inputs: the account and the current time in Unix seconds. Messages
    /// still inside their undo-send delay are left out.
    pub fn due_outgoing(&self, account: AccountId, now: i64) -> Result<Vec<OutboxItem>> {
        self.outbox_query("account_id = ?1 AND state = 'queued' AND not_before <= ?2", params![account.0, now])
    }

    /// Sent messages of an account still to be copied to the Sent mailbox.
    pub fn outgoing_awaiting_copy(&self, account: AccountId) -> Result<Vec<OutboxItem>> {
        self.outbox_query("account_id = ?1 AND state = 'sent'", params![account.0])
    }

    /// Read the raw bytes of an outbox entry.
    ///
    /// Input: the outbox id. Returns the message, or [`StoreError::NotFound`].
    pub fn outgoing_raw(&self, id: OutboxId) -> Result<Vec<u8>> {
        let hash: Vec<u8> = self.read(|conn| {
            conn.query_row("SELECT content_hash FROM outbox WHERE id = ?1", [id.0], |row| row.get(0))
                .optional()?
                .ok_or(StoreError::NotFound("outbox entry"))
        })?;
        self.blobs.get(&ContentHash::from_slice(&hash)?)
    }

    /// Record that the SMTP server accepted a message.
    ///
    /// Inputs: the outbox id and whether a copy must still be put in the Sent
    /// mailbox (false for servers such as Gmail that keep one themselves).
    /// Without a copy to make the entry is removed.
    pub fn mark_outgoing_sent(&self, id: OutboxId, needs_copy: bool) -> Result<()> {
        if needs_copy {
            self.write(|tx| {
                tx.execute("UPDATE outbox SET state = 'sent', last_error = NULL WHERE id = ?1", [id.0])?;
                Ok(())
            })
        } else {
            self.finish_outgoing(id)
        }
    }

    /// Remove an outbox entry whose work is done.
    ///
    /// Input: the outbox id. The raw file goes too unless a synced message
    /// uses the same bytes. An unknown id is not an error.
    pub fn finish_outgoing(&self, id: OutboxId) -> Result<()> {
        let hash: Option<Vec<u8>> = self.write(|tx| {
            Ok(tx
                .query_row("DELETE FROM outbox WHERE id = ?1 RETURNING content_hash", [id.0], |row| row.get(0))
                .optional()?)
        })?;
        if let Some(hash) = hash {
            self.remove_blob_if_unused(&ContentHash::from_slice(&hash)?)?;
        }
        Ok(())
    }

    /// Record a failed attempt to send.
    ///
    /// Inputs: the outbox id, the error text and whether the failure is
    /// permanent (the server refused the message) or worth retrying.
    pub fn fail_outgoing(&self, id: OutboxId, error: &str, permanent: bool) -> Result<()> {
        let state = if permanent { OutboxState::Failed } else { OutboxState::Queued };
        self.write(|tx| {
            tx.execute(
                "UPDATE outbox SET attempts = attempts + 1, last_error = ?2, state = ?3,
                                   last_attempt = CAST(strftime('%s', 'now') AS INTEGER)
                 WHERE id = ?1",
                params![id.0, error, state.as_str()],
            )?;
            Ok(())
        })
    }

    /// Delete a stored file unless a message, an outbox entry or a draft
    /// attachment still uses it.
    ///
    /// Input: the content hash. Returns an error if the check or the delete fails.
    pub(crate) fn remove_blob_if_unused(&self, hash: &ContentHash) -> Result<()> {
        let used: bool = self.read(|conn| {
            Ok(conn.query_row(
                "SELECT EXISTS (SELECT 1 FROM message WHERE content_hash = ?1)
                     OR EXISTS (SELECT 1 FROM outbox WHERE content_hash = ?1)
                     OR EXISTS (SELECT 1 FROM draft_attachment WHERE content_hash = ?1)",
                [&hash.0[..]],
                |row| row.get(0),
            )?)
        })?;
        if !used {
            self.blobs.remove(hash)?;
        }
        Ok(())
    }

    /// Select outbox entries matching a condition, oldest first.
    ///
    /// Inputs: an SQL condition over the `outbox` table and its parameters.
    /// Returns the entries.
    pub(crate) fn outbox_query(&self, condition: &str, params: impl rusqlite::Params) -> Result<Vec<OutboxItem>> {
        self.read(|conn| {
            let sql = format!("SELECT {ITEM_COLUMNS} FROM outbox WHERE {condition} ORDER BY id");
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt.query_map(params, item_from_row)?.collect::<rusqlite::Result<Vec<_>>>()?;
            rows.into_iter().collect()
        })
    }
}

/// Build an [`OutboxItem`] from a row selected with [`ITEM_COLUMNS`].
///
/// Input: the row. Returns the entry; the inner error reports an unknown state.
fn item_from_row(row: &Row<'_>) -> rusqlite::Result<Result<OutboxItem>> {
    let state = match OutboxState::parse(&row.get::<_, String>(5)?) {
        Ok(state) => state,
        Err(e) => return Ok(Err(e)),
    };
    Ok(Ok(OutboxItem {
        id: OutboxId(row.get(0)?),
        account: AccountId(row.get(1)?),
        mail_from: row.get(2)?,
        rcpt_to: row.get::<_, String>(3)?.lines().map(String::from).collect(),
        subject: row.get(4)?,
        state,
        attempts: row.get(6)?,
        last_error: row.get(7)?,
        queued_at: row.get(8)?,
        not_before: row.get(9)?,
        last_attempt: row.get(10)?,
        preview: row.get(11)?,
    }))
}
