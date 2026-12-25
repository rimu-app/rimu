//! Which messages the rules still have to look at, and what they left behind.
//!
//! Rules run once on a message, when it first reaches the Inbox through
//! sync. `message.rules_state` records where a message stands, written in the
//! same transaction that stores the message or its Inbox copy, so a crash
//! between storing and running the rules only delays them:
//!
//! - settled (0): the rules will not run on their own. This is mail stored
//!   before rules existed, mail found by a mailbox's first sync (it was
//!   there before the account was added), and mail the rules have seen.
//! - fresh (1): stored by a later sync, but outside the Inbox. On Gmail a
//!   new message can be downloaded from All Mail a moment before its Inbox
//!   copy is seen; when that copy turns up the message becomes pending.
//!   A full sync pass settles the fresh messages that its look at the Inbox
//!   did not find there, so mail the user moves into the Inbox much later is
//!   left alone.
//! - pending (2): in the Inbox, waiting for the rules step.
//!
//! `message.quiet` is the mark of the "don't notify" action.

use std::collections::HashMap;

use rimu_model::DocId;
use rusqlite::{params, OptionalExtension, Transaction};

use crate::db::Store;
use crate::error::Result;
use crate::snooze::end_snooze_of_message;
use crate::types::{AccountId, MailboxId, MailboxRole, ThreadId};
use crate::withheld::{shown_has_attachments, shown_subject, unknown_to_rules, withheld};

/// `rules_state` of a message the rules will not run on by themselves.
const SETTLED: i64 = 0;
/// `rules_state` of a new message that has not been seen in the Inbox yet.
const FRESH: i64 = 1;
/// `rules_state` of a message in the Inbox that waits for the rules step.
const PENDING: i64 = 2;

/// How sync came across a copy it stores.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Arrival {
    /// It was already on the server when its mailbox was first synced (or
    /// the copy is recorded outside sync): rules do not run on it.
    Existing,
    /// It turned up in a mailbox that had been synced before: new mail.
    New,
}

impl Arrival {
    /// Every way of arriving, for iteration in tests.
    pub const ALL: [Arrival; 2] = [Arrival::Existing, Arrival::New];
}

/// One message in an account's Inbox, as far as rules need it from the rows.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct InboxMessage {
    /// The message.
    pub doc_id: DocId,
    /// Its conversation.
    pub thread: ThreadId,
    /// The Inbox mailbox holding the copy to act on.
    pub mailbox: MailboxId,
    /// Sender display name.
    pub from_name: Option<String>,
    /// Sender address.
    pub from_email: Option<String>,
    /// Subject; empty when it is unknown.
    pub subject: String,
    /// Whether the message has attachments; false when that is unknown.
    pub has_attachments: bool,
    /// Whether the subject and the attachments are unknown, so that no rule may go
    /// by them: they may be from inside an encrypted message and are withheld
    /// ([`Store::withheld_messages`]), or stand in for a header that could not
    /// be read ([`crate::TextSource::StandIn`]). The sender is always known.
    pub is_unknown: bool,
}

/// Record where a just stored copy leaves its message with the rules.
///
/// Inputs: the transaction that stored the copy, the copy's mailbox, the
/// message, whether the message itself is new to the store and how sync came
/// across the copy. A new message becomes pending in the Inbox and fresh
/// elsewhere; a fresh message whose copy reaches the Inbox becomes pending;
/// an [`Arrival::Existing`] copy changes nothing. A message that becomes
/// pending is new mail in the Inbox: it ends the snooze (or removes the
/// returned marker) of its conversation. Returns an error if a statement
/// fails.
pub(crate) fn note_arrival(
    tx: &Transaction<'_>,
    mailbox: MailboxId,
    message: i64,
    is_new: bool,
    arrival: Arrival,
) -> Result<()> {
    match arrival {
        Arrival::Existing => Ok(()),
        Arrival::New => {
            let role: Option<String> = tx
                .query_row("SELECT role FROM mailbox WHERE id = ?1", [mailbox.0], |row| row.get(0))
                .optional()?
                .flatten();
            let in_inbox = role.as_deref() == Some(MailboxRole::Inbox.as_str());
            let reached_inbox = if is_new {
                let state = if in_inbox { PENDING } else { FRESH };
                tx.execute("UPDATE message SET rules_state = ?2 WHERE id = ?1", params![message, state])?;
                in_inbox
            } else if in_inbox {
                tx.execute(
                    "UPDATE message SET rules_state = ?2 WHERE id = ?1 AND rules_state = ?3",
                    params![message, PENDING, FRESH],
                )? > 0
            } else {
                false
            };
            // New mail in a snoozed conversation ends the snooze, as new
            // mail would (and takes a returned marker off).
            if reached_inbox {
                end_snooze_of_message(tx, message)?;
            }
            Ok(())
        }
    }
}

impl Store {
    /// The messages of an account that wait for the rules step, oldest
    /// stored first.
    ///
    /// Input: the account. Returns each pending message with its Inbox copy.
    /// A pending message that has left the Inbox is not listed; see
    /// [`Store::drop_rules_pending_outside_inbox`].
    pub fn rules_pending(&self, account: AccountId) -> Result<Vec<InboxMessage>> {
        // Start from the few pending messages, not from the whole Inbox:
        // CROSS JOIN keeps the order as written, and `rules_state != 0` is
        // spelled out so that the partial index on it is used.
        self.inbox_messages_from(
            account,
            "message m
             CROSS JOIN mailbox_message mm ON mm.message_id = m.id
             JOIN mailbox b ON b.id = mm.mailbox_id",
            "AND m.account_id = ?1 AND m.rules_state != 0 AND m.rules_state = 2",
        )
    }

    /// Every message in an account's Inbox, oldest stored first.
    ///
    /// Input: the account. A message is listed once; copies the server has
    /// not confirmed yet (a move into the Inbox that is still queued) are
    /// left out, since nothing can act on them.
    pub fn inbox_messages(&self, account: AccountId) -> Result<Vec<InboxMessage>> {
        self.inbox_messages_from(
            account,
            "mailbox_message mm
             JOIN mailbox b ON b.id = mm.mailbox_id
             JOIN message m ON m.id = mm.message_id",
            "",
        )
    }

    /// Inbox messages of an account, read through a given join.
    ///
    /// Inputs: the account, the `FROM` clause joining the copies `mm`, their
    /// mailboxes `b` and the messages `m` in the order to walk them, and a
    /// fragment appended to the `WHERE` clause. Returns the rows by message
    /// id.
    fn inbox_messages_from(
        &self,
        account: AccountId,
        from: &'static str,
        extra: &'static str,
    ) -> Result<Vec<InboxMessage>> {
        self.read(|conn| {
            let sql = format!(
                "SELECT m.id, m.thread_id, min(mm.mailbox_id), m.from_name, m.from_email, {subject}, {has_attachments},
                        {unknown}
                 FROM {from}
                 WHERE b.account_id = ?1 AND b.role = 'inbox' AND mm.uid > 0 {extra}
                 GROUP BY m.id
                 ORDER BY m.id",
                subject = shown_subject!("m"),
                has_attachments = shown_has_attachments!("m"),
                unknown = unknown_to_rules!("m"),
            );
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt
                .query_map([account.0], |row| {
                    Ok(InboxMessage {
                        doc_id: row.get::<_, i64>(0)? as DocId,
                        thread: ThreadId(row.get(1)?),
                        mailbox: MailboxId(row.get(2)?),
                        from_name: row.get(3)?,
                        from_email: row.get(4)?,
                        subject: row.get(5)?,
                        has_attachments: row.get(6)?,
                        is_unknown: row.get(7)?,
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// The attachment file names of every message in an account's Inbox.
    ///
    /// Input: the account. Inline parts and parts without a name are left
    /// out, and so are the names that are withheld. Returns the names by message,
    /// in MIME order; a message without named attachments has no entry.
    pub fn inbox_attachment_names(&self, account: AccountId) -> Result<HashMap<DocId, Vec<String>>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(concat!(
                "SELECT a.message_id, a.filename FROM attachment a JOIN message m ON m.id = a.message_id
                 WHERE a.inline = 0 AND a.filename IS NOT NULL AND a.message_id IN (
                     SELECT mm.message_id FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
                     WHERE b.account_id = ?1 AND b.role = 'inbox' AND mm.uid > 0)
                   AND NOT ",
                withheld!("m"),
                " ORDER BY a.message_id, a.ord"
            ))?;
            let rows = stmt
                .query_map([account.0], |row| Ok((row.get::<_, i64>(0)? as DocId, row.get::<_, String>(1)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            let mut names: HashMap<DocId, Vec<String>> = HashMap::new();
            for (doc_id, name) in rows {
                names.entry(doc_id).or_default().push(name);
            }
            Ok(names)
        })
    }

    /// Record that the rules step is done with messages.
    ///
    /// Input: the messages. Each stops being pending; one that is not
    /// pending is left as it is. Returns an error if the update fails.
    pub fn finish_rules(&self, ids: &[DocId]) -> Result<()> {
        self.write(|tx| {
            let mut stmt =
                tx.prepare_cached("UPDATE message SET rules_state = ?2 WHERE id = ?1 AND rules_state = ?3")?;
            for id in ids {
                stmt.execute(params![*id as i64, SETTLED, PENDING])?;
            }
            Ok(())
        })
    }

    /// Settle pending messages of an account that are no longer in its
    /// Inbox (moved or deleted before the rules step got to them).
    ///
    /// Input: the account. One that is on its way back into the Inbox, or
    /// was moved there since the Inbox was last read to its end, goes on
    /// waiting. Returns how many were settled.
    pub fn drop_rules_pending_outside_inbox(&self, account: AccountId) -> Result<usize> {
        self.write(|tx| {
            Ok(tx.execute(
                "UPDATE message SET rules_state = ?2
                 WHERE account_id = ?1 AND rules_state != 0 AND rules_state = ?3 AND NOT EXISTS (
                     SELECT 1 FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
                     WHERE mm.message_id = message.id AND b.role = 'inbox' AND mm.uid > 0)
                   AND NOT EXISTS (
                     SELECT 1 FROM action a JOIN mailbox b ON b.id = a.dest_mailbox_id
                     WHERE a.message_id = message.id AND b.role = 'inbox'
                       AND (a.state = 'pending' OR a.answered_at >= b.read_at))",
                params![account.0, SETTLED, PENDING],
            )?)
        })
    }

    /// Settle the fresh messages of an account that a look at its Inbox did
    /// not find there.
    ///
    /// Inputs: the account and the highest message id that existed before
    /// that look at the Inbox began ([`Store::latest_message_id`]). A fresh
    /// message stored later may still have an Inbox copy the look missed and
    /// stays fresh. Returns how many were settled.
    pub fn settle_fresh_arrivals(&self, account: AccountId, up_to: DocId) -> Result<usize> {
        self.write(|tx| {
            Ok(tx.execute(
                "UPDATE message SET rules_state = ?3
                 WHERE account_id = ?1 AND rules_state != 0 AND rules_state = ?4 AND id <= ?2",
                params![account.0, up_to as i64, SETTLED, FRESH],
            )?)
        })
    }

    /// Leave a message out of new-mail notifications.
    ///
    /// Input: the message. Returns true when the mark was set now, false
    /// when the message already had it or does not exist.
    pub fn set_quiet(&self, doc_id: DocId) -> Result<bool> {
        self.write(
            |tx| Ok(tx.execute("UPDATE message SET quiet = 1 WHERE id = ?1 AND quiet = 0", [doc_id as i64])? > 0),
        )
    }

    /// Whether a message is left out of new-mail notifications.
    ///
    /// Input: the message. Returns false for an unknown message.
    pub fn is_quiet(&self, doc_id: DocId) -> Result<bool> {
        self.read(|conn| {
            Ok(conn
                .query_row("SELECT quiet FROM message WHERE id = ?1", [doc_id as i64], |row| row.get(0))
                .optional()?
                .unwrap_or(false))
        })
    }
}
