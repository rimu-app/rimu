//! Answered and forwarded marks: a message is marked once a reply to it, or
//! a forward of it, was really sent from here.
//!
//! The mark is kept in two places. `message.sent_marks` is what this app
//! knows it sent; nothing the server says takes it away. The copies' flags
//! (`\Answered`, `$Forwarded`) are what the server knows; they are changed
//! through the action queue like a star, and come back with every sync. A
//! message counts as marked when either says so, for any of its copies, so
//! every list shows the same.
//!
//! A message can be on its way to another mailbox when the reply goes out
//! (answer, then archive). It has no copy the server could be told about
//! then: the mark waits in `message.marks_waiting` and is queued by
//! [`Store::queue_waiting_marks`] once a copy is known.

use rimu_model::DocId;
use rusqlite::{params, OptionalExtension, Transaction};

use crate::actions::{queue_set_flags, CopyRow};
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::outbox::OutboxItem;
use crate::types::{AccountId, Flags, MailboxId};

/// How an outgoing message marks the message it was written from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SentMark {
    /// It is a reply: the original was answered.
    Answered,
    /// It is a forward: the original was forwarded.
    Forwarded,
}

impl SentMark {
    /// Every mark.
    pub const ALL: [SentMark; 2] = [SentMark::Answered, SentMark::Forwarded];

    /// The mark's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            SentMark::Answered => "answered",
            SentMark::Forwarded => "forwarded",
        }
    }

    /// Parse a stored mark name.
    ///
    /// Input: the database text. Returns the mark, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        SentMark::ALL
            .into_iter()
            .find(|mark| mark.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("sent mark {text:?}")))
    }

    /// The flag that stands for the mark on a copy.
    pub fn flag(self) -> Flags {
        match self {
            SentMark::Answered => Flags::ANSWERED,
            SentMark::Forwarded => Flags::FORWARDED,
        }
    }
}

/// The message an outgoing one was written from and the mark it gets once
/// the outgoing one was sent.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OriginalMark {
    /// The original, in whichever account it is; `None` when it is not
    /// stored (any more). It is then looked for by its Message-ID.
    pub original: Option<DocId>,
    /// The mark.
    pub mark: SentMark,
}

/// SQL for the flags a row shows: those given, and the answered and
/// forwarded marks of the message `m` as a whole.
///
/// Input: the SQL of the flags of one copy, or of a conversation. Returns
/// the expression; it reads the copies of `m` through their message index.
pub(crate) fn with_marks(flags: &str) -> String {
    format!(
        "(({flags}) | m.sent_marks | coalesce((SELECT max(fc.flags & {answered}) | max(fc.flags & {forwarded})
                                               FROM mailbox_message fc WHERE fc.message_id = m.id), 0))",
        answered = Flags::ANSWERED.0,
        forwarded = Flags::FORWARDED.0,
    )
}

impl Store {
    /// Mark the message a sent one answers or forwards.
    ///
    /// Inputs: the outbox entry as it was read before sending, and the
    /// current time in Unix seconds. Call it only once the server accepted
    /// the message. The original is found by its id, or, when it was
    /// deleted meanwhile, by its Message-ID in the sending account; every
    /// stored message of its account with that Message-ID is marked with it
    /// (a list's copy and one's own, say). The mark shows at once and is
    /// queued for the server copies. Returns how many messages were marked:
    /// 0 when the message marks nothing or the original is not stored.
    pub fn mark_original(&self, sent: &OutboxItem, now: i64) -> Result<usize> {
        let Some(OriginalMark { original, mark }) = sent.marks else { return Ok(0) };
        self.write(|tx| {
            let messages = originals(tx, original, sent.account, sent.thread_anchor.as_deref())?;
            for id in &messages {
                tx.execute(
                    "UPDATE message SET sent_marks = sent_marks | ?2, marks_waiting = marks_waiting | ?2 WHERE id = ?1",
                    params![id, mark.flag().0],
                )?;
                queue_marks(tx, *id, now)?;
            }
            Ok(messages.len())
        })
    }

    /// Queue the marks that waited for a server copy of their message.
    ///
    /// Inputs: the account and the current time in Unix seconds. Called
    /// before the queued actions are read. A mark whose message still has
    /// no server copy goes on waiting. Returns the number of messages that
    /// had marks waiting.
    pub fn queue_waiting_marks(&self, account: AccountId, now: i64) -> Result<usize> {
        const WAITING: &str = "SELECT id FROM message WHERE account_id = ?1 AND marks_waiting != 0";
        let any: bool = self.read(|conn| Ok(conn.prepare_cached(WAITING)?.exists([account.0])?))?;
        if !any {
            return Ok(0);
        }
        self.write(|tx| {
            let waiting: Vec<i64> = tx
                .prepare_cached(WAITING)?
                .query_map([account.0], |row| row.get(0))?
                .collect::<rusqlite::Result<_>>()?;
            for id in &waiting {
                queue_marks(tx, *id, now)?;
            }
            Ok(waiting.len())
        })
    }
}

/// The stored messages an outgoing message's mark goes to.
///
/// Inputs: the transaction, the original's id if known, the sending account
/// and the original's Message-ID if known. Returns the message ids: those
/// with the original's Message-ID in its own account.
fn originals(
    tx: &Transaction<'_>,
    original: Option<DocId>,
    account: AccountId,
    header_id: Option<&str>,
) -> Result<Vec<i64>> {
    let stored: Option<(i64, String)> = match original {
        Some(id) => tx
            .query_row("SELECT account_id, message_id FROM message WHERE id = ?1", [id as i64], |row| {
                Ok((row.get(0)?, row.get(1)?))
            })
            .optional()?,
        None => None,
    };
    let (account, header_id) = match (stored, header_id) {
        (Some(stored), _) => stored,
        (None, Some(header_id)) => (account.0, header_id.to_string()),
        (None, None) => return Ok(Vec::new()),
    };
    let mut stmt = tx.prepare_cached("SELECT id FROM message WHERE account_id = ?1 AND message_id = ?2 ORDER BY id")?;
    let ids = stmt.query_map(params![account, header_id], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
    Ok(ids)
}

/// Queue a message's waiting marks for the copies the server knows.
///
/// Inputs: the transaction, the message and the current time in Unix
/// seconds. Copies that carry the marks already are left alone; on Gmail one
/// copy stands for all. The marks stop waiting once every copy is a server
/// copy (on Gmail, once one is). Returns an error if a statement fails.
fn queue_marks(tx: &Transaction<'_>, message: i64, now: i64) -> Result<()> {
    let (waiting, gmail): (u32, bool) =
        tx.query_row("SELECT marks_waiting, gm_msgid IS NOT NULL FROM message WHERE id = ?1", [message], |row| {
            Ok((row.get(0)?, row.get(1)?))
        })?;
    let copies: Vec<(i64, i64)> = tx
        .prepare_cached("SELECT mailbox_id, uid FROM mailbox_message WHERE message_id = ?1 ORDER BY mailbox_id, uid")?
        .query_map([message], |row| Ok((row.get(0)?, row.get(1)?)))?
        .collect::<rusqlite::Result<_>>()?;
    let on_server = copies.iter().filter(|(_, uid)| *uid > 0).count();
    for (mailbox, uid) in copies.iter().filter(|(_, uid)| *uid > 0) {
        // Read one by one: on Gmail the first change is on every copy.
        let copy = tx.query_row(
            "SELECT b.account_id, mm.uid, mm.flags FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
             WHERE mm.mailbox_id = ?1 AND mm.uid = ?2",
            params![mailbox, uid],
            CopyRow::from_row,
        )?;
        queue_set_flags(tx, &copy, MailboxId(*mailbox), message as DocId, Flags(waiting), Flags::default(), now)?;
    }
    if on_server == copies.len() && on_server > 0 || gmail && on_server > 0 {
        tx.execute("UPDATE message SET marks_waiting = 0 WHERE id = ?1", [message])?;
    }
    Ok(())
}
