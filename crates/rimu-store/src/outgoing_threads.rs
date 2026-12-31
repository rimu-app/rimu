//! Outgoing mail inside its conversation.
//!
//! A reply or forward waiting in the outbox belongs to the conversation of
//! the message it answers (its `thread_anchor`, looked up through
//! `thread_ref` when read). Once the SMTP server accepts it, it is filed in
//! the account's Sent mailbox at once as a placeholder copy with a UID below
//! `-LOCAL_SENT_UID_BASE`, so the conversation shows it before the server's
//! copy is downloaded. When that copy arrives it takes over: the same bytes
//! join the stored message, and different bytes with the same Message-ID
//! replace the stored ones (see [`adopt_local_sent`]); the placeholder is
//! then dropped, so the message is never shown twice.

use rimu_model::{same_mailbox, Address, DocId, ParsedMessage};
use rusqlite::{params, OptionalExtension, Transaction};

use crate::addresses::{count_delivered, keep_envelope};
use crate::db::Store;
use crate::error::Result;
use crate::outbox::{OutboxId, OutboxItem};
use crate::types::{AccountId, Flags, Ingested, MailboxId, MailboxRole, ThreadId};

/// Placeholder copies of sent mail filed locally have UIDs at or below
/// `-LOCAL_SENT_UID_BASE` (`-(base + outbox id)`), far from the `-action id`
/// placeholders of pending moves.
pub(crate) const LOCAL_SENT_UID_BASE: i64 = 1 << 40;

/// The SQL expression for the thread of the outbox row aliased `o`.
pub(crate) const OUTBOX_THREAD: &str =
    "(SELECT tr.thread_id FROM thread_ref tr WHERE tr.account_id = o.account_id AND tr.ref = o.thread_anchor)";

/// The statement [`adopt_local_sent`] finds a filed message with.
///
/// Parameters: the account, the Message-ID and the highest placeholder UID.
/// It runs for every downloaded message, so it must use the index on the
/// Message-ID (migration 0050; checked in `query_plans.rs`).
pub(crate) const FILED_BY_HEADER_ID: &str = "SELECT m.id, m.thread_id, m.content_hash FROM message m
     WHERE m.account_id = ?1 AND m.message_id = ?2
       AND EXISTS (SELECT 1 FROM mailbox_message mm WHERE mm.message_id = m.id AND mm.uid <= ?3)
       AND NOT EXISTS (SELECT 1 FROM mailbox_message mm WHERE mm.message_id = m.id AND mm.uid > ?3)
     LIMIT 1";

/// The stored copies of a message by the Message-ID it was sent with, which a
/// server may have replaced.
///
/// Parameters: the account and that Message-ID. Two queries, because `OR` made
/// SQLite read the whole account (checked in `query_plans.rs`).
pub(crate) const SENT_UNDER: &str = "SELECT id FROM message WHERE account_id = ?1 AND message_id = ?2
     UNION ALL SELECT id FROM message WHERE account_id = ?1 AND sent_as = ?2";

impl Store {
    /// The messages of a conversation still waiting to go out (queued, being
    /// sent or failed), oldest first.
    ///
    /// Input: the thread. Returns the outbox entries whose anchor belongs to
    /// it; messages already accepted by the server are left out (they are in
    /// the thread as stored messages).
    pub fn outgoing_in_thread(&self, thread: ThreadId) -> Result<Vec<OutboxItem>> {
        let condition = format!(
            "state IN ('queued', 'sending', 'failed') AND EXISTS (SELECT 1 FROM outbox o WHERE o.id = outbox.id AND {OUTBOX_THREAD} = ?1)"
        );
        self.outbox_query(&condition, params![thread.0])
    }

    /// The conversation an outbox entry belongs to.
    ///
    /// Input: the outbox id. Returns the thread, or `None` for mail that
    /// starts a conversation, an anchor no longer stored, or an unknown entry.
    pub fn outgoing_thread(&self, id: OutboxId) -> Result<Option<ThreadId>> {
        self.read(|conn| {
            let sql = format!("SELECT {OUTBOX_THREAD} FROM outbox o WHERE o.id = ?1");
            Ok(conn.query_row(&sql, [id.0], |row| row.get::<_, Option<i64>>(0)).optional()?.flatten().map(ThreadId))
        })
    }

    /// The Message-ID of a stored message.
    ///
    /// Input: the message id. Returns the header value, or `None` for an unknown message.
    pub fn message_header_id(&self, doc_id: DocId) -> Result<Option<String>> {
        self.read(|conn| {
            Ok(conn
                .query_row("SELECT message_id FROM message WHERE id = ?1", [doc_id as i64], |row| row.get(0))
                .optional()?)
        })
    }

    /// Everybody an outbox entry goes to, `Bcc` included.
    ///
    /// Input: the outbox id. Returns them without names; none for an unknown entry.
    fn envelope_recipients(&self, id: OutboxId) -> Result<Vec<Address>> {
        self.read(|conn| {
            let lines: Option<String> =
                conn.query_row("SELECT rcpt_to FROM outbox WHERE id = ?1", [id.0], |row| row.get(0)).optional()?;
            let lines = lines.unwrap_or_default();
            Ok(lines.lines().map(|email| Address { name: None, email: Some(email.to_owned()) }).collect())
        })
    }

    /// The server's copy of a message sent from here, if it is stored already.
    ///
    /// Inputs: the account, its Sent mailbox and the message as it was sent.
    /// The copy has its Message-ID or names it as the original one. Copies in
    /// the Inbox are what was delivered to the user, not what was filed, and
    /// are left out. Returns the stored message with its thread, and whether
    /// it is in Sent; one that is comes first.
    fn copy_on_server(
        &self,
        account: AccountId,
        sent: MailboxId,
        parsed: &ParsedMessage,
    ) -> Result<Option<(DocId, ThreadId, bool)>> {
        if parsed.message_id.is_empty() {
            return Ok(None);
        }
        let sender = parsed.from.iter().find_map(|author| author.email.as_deref()).unwrap_or_default();
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(&format!(
                "SELECT m.id, m.thread_id, max(mm.mailbox_id = ?4) AS filed, coalesce(m.from_email, '')
                 FROM message m JOIN mailbox_message mm ON mm.message_id = m.id JOIN mailbox b ON b.id = mm.mailbox_id
                 WHERE m.id IN ({SENT_UNDER}) AND mm.uid > 0 AND mm.flags & ?3 = 0
                   AND coalesce(b.role, '') NOT IN ('drafts', 'inbox')
                 GROUP BY m.id ORDER BY filed DESC, m.id"
            ))?;
            let copies = stmt
                .query_map(params![account.0, parsed.message_id, Flags::DRAFT.0, sent.0], |row| {
                    let found = (row.get::<_, i64>(0)? as DocId, ThreadId(row.get(1)?), row.get(2)?);
                    Ok((found, row.get::<_, String>(3)?))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(copies.into_iter().find(|(_, author)| same_mailbox(author, sender)).map(|(found, _)| found))
        })
    }

    /// File a message the SMTP server has just accepted in the account's
    /// Sent mailbox, before the server's copy is downloaded.
    ///
    /// Inputs: the account, the outbox id, the raw bytes and their parsed
    /// form. Whether it is encrypted stays unknown, for the core to look.
    /// The copy is a read placeholder (`-(LOCAL_SENT_UID_BASE + id)`) that
    /// sync never removes; the server's copy replaces it. Everybody the
    /// message went to, as its outbox entry says, is counted in the address
    /// book. Returns the stored message, or `None` when the account has no Sent
    /// mailbox yet; they are counted with the server's copy then. When the
    /// server's copy is stored already, that message gets the placeholder, or
    /// none when it is in Sent.
    pub fn file_sent_locally(
        &self,
        account: AccountId,
        id: OutboxId,
        raw: &[u8],
        parsed: &ParsedMessage,
    ) -> Result<Option<Ingested>> {
        let sent = self.mailboxes(account)?.into_iter().find(|m| m.role == Some(MailboxRole::Sent));
        let envelope = self.envelope_recipients(id)?;
        let Some(sent) = sent else {
            self.write(|tx| keep_envelope(tx, account, parsed, &envelope))?;
            return Ok(None);
        };
        let uid = -(LOCAL_SENT_UID_BASE + id.0);
        let on_server = match self.copy_on_server(account, sent.id, parsed)? {
            Some((message, thread, true)) => {
                self.write(|tx| count_delivered(tx, message as i64, parsed, &envelope))?;
                return Ok(Some(Ingested { doc_id: message, thread, is_new: false }));
            }
            Some((message, _, false)) => self.raw_message(message).ok(),
            None => None,
        };
        let raw = on_server.as_deref().unwrap_or(raw);
        let filed =
            self.ingest_at(sent.id, uid, Flags::SEEN, None, raw, parsed, None, crate::rule_queue::Arrival::Existing)?;
        self.write(|tx| count_delivered(tx, filed.doc_id as i64, parsed, &envelope))?;
        Ok(Some(filed))
    }
}

/// Whether a message is known only as the copy filed after sending it.
///
/// Inputs: the transaction and the message. Returns true when the message
/// has a placeholder copy from [`Store::file_sent_locally`] and no copy the
/// server has shown yet, so a server copy stored next is the first one.
pub(crate) fn only_filed_after_sending(tx: &Transaction<'_>, message: i64) -> Result<bool> {
    let (filed, on_server): (i64, i64) = tx.query_row(
        "SELECT COALESCE(SUM(uid <= ?2), 0), COALESCE(SUM(uid > 0), 0) FROM mailbox_message WHERE message_id = ?1",
        params![message, -LOCAL_SENT_UID_BASE],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    Ok(filed > 0 && on_server == 0)
}

/// Find a message filed locally after sending that a server copy with other
/// bytes but the same Message-ID stands for, and give it the new bytes.
///
/// Inputs: the transaction, the account, the Message-ID, the new content
/// hash and size. Only a message whose every copy is a local placeholder is
/// adopted. Returns its id, thread and old content hash (whose file the
/// caller removes if unused), or `None`.
pub(crate) fn adopt_local_sent(
    tx: &Transaction<'_>,
    account: AccountId,
    message_id: &str,
    hash: &[u8],
    size: usize,
) -> Result<Option<(i64, ThreadId, Vec<u8>)>> {
    if message_id.is_empty() {
        return Ok(None);
    }
    let found: Option<(i64, i64, Vec<u8>)> = tx
        .query_row(FILED_BY_HEADER_ID, params![account.0, message_id, -LOCAL_SENT_UID_BASE], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })
        .optional()?;
    let Some((id, thread, old_hash)) = found else {
        return Ok(None);
    };
    tx.execute("UPDATE message SET content_hash = ?2, size = ?3 WHERE id = ?1", params![id, hash, size as i64])?;
    Ok(Some((id, ThreadId(thread), old_hash)))
}

/// The Message-ID a message was sent with, when the server replaced it.
///
/// Outlook.com files sent mail under a Message-ID of its own and keeps the
/// sender's in `X-Microsoft-Original-Message-ID`. Input: the raw message.
/// Returns that header's value without angle brackets (read from the header
/// block only, a folded value included), or `None` when there is none.
pub(crate) fn original_message_id(raw: &[u8]) -> Option<String> {
    const NAME: &[u8] = b"x-microsoft-original-message-id:";
    let mut value: Option<Vec<u8>> = None;
    for line in raw.split(|&b| b == b'\n') {
        let line = line.strip_suffix(b"\r").unwrap_or(line);
        if line.is_empty() {
            break;
        }
        let continues = line[0] == b' ' || line[0] == b'\t';
        match &mut value {
            Some(found) if continues => found.extend_from_slice(line),
            Some(_) => break,
            None if !continues && line.len() >= NAME.len() && line[..NAME.len()].eq_ignore_ascii_case(NAME) => {
                value = Some(line[NAME.len()..].to_vec());
            }
            None => {}
        }
    }
    let text = String::from_utf8(value?).ok()?;
    let id = rimu_model::message_id_as_kept(&text);
    (!id.is_empty()).then_some(id)
}

/// Drop the local placeholder of a sent message from the mailbox the server
/// has shown a copy in.
///
/// Inputs: the transaction, the mailbox and the message with that copy. The
/// placeholder ([`Store::file_sent_locally`]) is the message's own or that of
/// another copy, which the server keeps elsewhere with other bytes.
pub(crate) fn drop_placeholder_in(tx: &Transaction<'_>, mailbox: MailboxId, message: i64) -> Result<()> {
    let filed = tx
        .prepare_cached(
            "SELECT mm.uid, coalesce(o.from_email, ''), coalesce(m.from_email, '')
             FROM mailbox_message mm JOIN message o ON o.id = mm.message_id JOIN message m ON m.id = ?3
             WHERE mm.mailbox_id = ?1 AND mm.uid <= ?2
               AND (o.id = m.id OR m.message_id != ''
                    AND coalesce(o.sent_as, o.message_id) = coalesce(m.sent_as, m.message_id))",
        )?
        .query_map(params![mailbox.0, -LOCAL_SENT_UID_BASE, message], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        })?
        .collect::<rusqlite::Result<Vec<(i64, String, String)>>>()?;
    for (uid, _, _) in filed.iter().filter(|(_, sender, author)| same_mailbox(sender, author)) {
        tx.execute("DELETE FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2", params![mailbox.0, uid])?;
    }
    Ok(())
}

/// Give a message adopted by its original Message-ID the server's one.
///
/// Inputs: the transaction, the account, the message, its thread and the
/// Message-ID the server filed it under. The id is stored on the message
/// and made a reference of the thread, so answers naming it join the
/// conversation; a thread already known by that id (the copy delivered to
/// oneself arrived first) is merged into the older of the two, taking a
/// snooze of the merged thread along. Returns the
/// thread the message is in afterwards.
pub(crate) fn rename_adopted(
    tx: &Transaction<'_>,
    account: AccountId,
    message: i64,
    thread: ThreadId,
    server_id: &str,
) -> Result<ThreadId> {
    tx.execute("UPDATE message SET sent_as = message_id, message_id = ?2 WHERE id = ?1", params![message, server_id])?;
    let known: Option<i64> = tx
        .query_row(
            "SELECT thread_id FROM thread_ref WHERE account_id = ?1 AND ref = ?2",
            params![account.0, server_id],
            |row| row.get(0),
        )
        .optional()?;
    let kept = match known {
        Some(other) if other != thread.0 => {
            let (kept, gone) = (other.min(thread.0), other.max(thread.0));
            tx.execute("UPDATE message SET thread_id = ?1 WHERE thread_id = ?2", params![kept, gone])?;
            tx.execute("UPDATE thread_ref SET thread_id = ?1 WHERE thread_id = ?2", params![kept, gone])?;
            crate::snooze::follow_thread_merge(tx, kept, gone)?;
            tx.execute("DELETE FROM thread WHERE id = ?1", [gone])?;
            kept
        }
        Some(_) | None => thread.0,
    };
    tx.execute(
        "INSERT INTO thread_ref (account_id, ref, thread_id) VALUES (?1, ?2, ?3)
         ON CONFLICT (account_id, ref) DO UPDATE SET thread_id = excluded.thread_id",
        params![account.0, server_id, kept],
    )?;
    Ok(ThreadId(kept))
}

/// Drop the local placeholder copies of a message once the server holds a copy.
///
/// Inputs: the transaction and the message row id. Returns an error if the delete fails.
pub(crate) fn drop_local_sent_copies(tx: &Transaction<'_>, message: i64) -> Result<()> {
    tx.execute(
        "DELETE FROM mailbox_message WHERE message_id = ?1 AND uid <= ?2",
        params![message, -LOCAL_SENT_UID_BASE],
    )?;
    Ok(())
}
