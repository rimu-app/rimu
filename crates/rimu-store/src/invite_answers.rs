//! The user's answers to meeting invitations.
//!
//! One row per account and event (`UID`), or per instance of a repeating
//! event (`UID` and `RECURRENCE-ID`), in the `invite_answer` table
//! (migration 0033). A row remembers which version of the invitation
//! (`SEQUENCE`) was answered, so an update can be told apart from the
//! invitation already answered. Rows go with their account. See "Calendar
//! invites" in `docs/architecture.md`.

use rusqlite::{params, OptionalExtension, Transaction};

use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::outbox::{take_waiting, NewOutgoing, OutboxId};
use crate::types::AccountId;

/// The user's answer to an invitation.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum InviteAnswer {
    /// "Yes" (`PARTSTAT=ACCEPTED`).
    Accepted,
    /// "Maybe" (`PARTSTAT=TENTATIVE`).
    Maybe,
    /// "No" (`PARTSTAT=DECLINED`).
    Declined,
}

impl InviteAnswer {
    /// The number the answer is stored as. Returns 0, 1 or 2.
    fn code(self) -> i64 {
        match self {
            InviteAnswer::Accepted => 0,
            InviteAnswer::Maybe => 1,
            InviteAnswer::Declined => 2,
        }
    }

    /// The answer a stored number stands for.
    ///
    /// Input: the stored number. Returns the answer, or
    /// [`StoreError::Corrupt`] for a number no answer is stored as.
    pub(crate) fn from_code(code: i64) -> Result<InviteAnswer> {
        match code {
            0 => Ok(InviteAnswer::Accepted),
            1 => Ok(InviteAnswer::Maybe),
            2 => Ok(InviteAnswer::Declined),
            // Deliberate fallback: the column is an open integer domain.
            other => Err(StoreError::Corrupt(format!("invite answer {other}"))),
        }
    }
}

/// An answer as it is remembered.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StoredInviteAnswer {
    /// The `SEQUENCE` of the invitation that was answered.
    pub sequence: u32,
    /// The answer.
    pub answer: InviteAnswer,
    /// When it was given, Unix seconds.
    pub answered_at: i64,
}

/// Which event an answer belongs to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct InviteKey<'a> {
    /// The account that holds the invitation.
    pub account: AccountId,
    /// The event's `UID`, as written.
    pub uid: &'a str,
    /// The raw `RECURRENCE-ID` of one instance; empty for the whole event.
    pub recurrence_id: &'a str,
}

/// Read the answer stored for an event inside a connection or transaction.
///
/// Inputs: the connection and the event. Returns the answer, or `None`.
fn read_answer(conn: &rusqlite::Connection, key: &InviteKey<'_>) -> Result<Option<StoredInviteAnswer>> {
    let row: Option<(i64, i64, i64)> = conn
        .query_row(
            "SELECT sequence, answer, answered_at FROM invite_answer
             WHERE account_id = ?1 AND uid = ?2 AND recurrence_id = ?3",
            params![key.account.0, key.uid, key.recurrence_id],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .optional()?;
    let Some((sequence, answer, answered_at)) = row else {
        return Ok(None);
    };
    let sequence = u32::try_from(sequence).map_err(|_| StoreError::Corrupt(format!("invite sequence {sequence}")))?;
    Ok(Some(StoredInviteAnswer { sequence, answer: InviteAnswer::from_code(answer)?, answered_at }))
}

/// Write (insert or replace) the answer for an event inside a transaction.
///
/// Inputs: the transaction, the event and the answer.
fn write_answer(tx: &Transaction<'_>, key: &InviteKey<'_>, stored: &StoredInviteAnswer) -> Result<()> {
    tx.execute(
        "INSERT INTO invite_answer (account_id, uid, recurrence_id, sequence, answer, answered_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT (account_id, uid, recurrence_id)
         DO UPDATE SET sequence = excluded.sequence, answer = excluded.answer, answered_at = excluded.answered_at",
        params![
            key.account.0,
            key.uid,
            key.recurrence_id,
            i64::from(stored.sequence),
            stored.answer.code(),
            stored.answered_at
        ],
    )?;
    Ok(())
}

/// Write back what was remembered for an event before an answer, inside a
/// transaction.
///
/// Inputs: the transaction, the event and the earlier answer: `Some` writes
/// it back, `None` deletes the event's row.
fn put_back(tx: &Transaction<'_>, key: &InviteKey<'_>, previous: Option<&StoredInviteAnswer>) -> Result<()> {
    match previous {
        Some(stored) => write_answer(tx, key, stored)?,
        None => {
            tx.execute(
                "DELETE FROM invite_answer WHERE account_id = ?1 AND uid = ?2 AND recurrence_id = ?3",
                params![key.account.0, key.uid, key.recurrence_id],
            )?;
        }
    }
    Ok(())
}

impl Store {
    /// Queue the reply that answers an event and remember the answer, in one
    /// transaction: either both happen or neither does, so trying again
    /// after an error never leaves two replies.
    ///
    /// Inputs: the reply with its envelope, the event, the answer, the
    /// current time in Unix seconds and the undo-send delay in seconds.
    /// Returns the outbox id and the answer it replaced (for
    /// [`Store::cancel_invite_answer`]), or [`StoreError::NotFound`] when
    /// the reply has no recipients.
    pub fn enqueue_invite_answer(
        &self,
        reply: &NewOutgoing<'_>,
        key: &InviteKey<'_>,
        stored: &StoredInviteAnswer,
        now: i64,
        delay: i64,
    ) -> Result<(OutboxId, Option<StoredInviteAnswer>)> {
        let queued = self.enqueue_with(reply, None, now, now + delay, false, |tx| {
            let previous = read_answer(tx, key)?;
            write_answer(tx, key, stored)?;
            Ok(previous)
        })?;
        // Only a message that replaces a version of a draft can be left unqueued.
        queued.ok_or(StoreError::NotFound("draft"))
    }

    /// Take a queued answer back out of the outbox and put back what was
    /// remembered for its event before, in one transaction (undo).
    ///
    /// Inputs: the outbox id, the event and the earlier answer: `Some` is
    /// written back, `None` forgets the event's answer. Returns true when
    /// the reply was still waiting and is gone, false, with nothing changed,
    /// when it is being sent, sent or gone already. Its file goes too unless
    /// something else uses it; a failure there is logged, not returned.
    pub fn cancel_invite_answer(
        &self,
        id: OutboxId,
        key: &InviteKey<'_>,
        previous: Option<&StoredInviteAnswer>,
    ) -> Result<bool> {
        let hash = self.write(|tx| {
            let hash = take_waiting(tx, id)?;
            if hash.is_some() {
                put_back(tx, key, previous)?;
            }
            Ok(hash)
        })?;
        if let Some(hash) = &hash {
            self.discard_stored_hash(hash);
        }
        Ok(hash.is_some())
    }

    /// The answer the user gave to an event.
    ///
    /// Input: the event (account, `UID`, `RECURRENCE-ID` or empty).
    /// Returns the stored answer, `None` when there is none, or
    /// [`StoreError::Corrupt`] for an unreadable row.
    pub fn invite_answer(&self, key: &InviteKey<'_>) -> Result<Option<StoredInviteAnswer>> {
        self.read(|conn| read_answer(conn, key))
    }

    /// Remember the user's answer to an event, replacing an earlier one.
    ///
    /// Inputs: the event and the answer. Returns the answer it replaced (for
    /// undo), or `None` when there was none.
    pub fn set_invite_answer(
        &self,
        key: &InviteKey<'_>,
        stored: &StoredInviteAnswer,
    ) -> Result<Option<StoredInviteAnswer>> {
        self.write(|tx| {
            let previous = read_answer(tx, key)?;
            write_answer(tx, key, stored)?;
            Ok(previous)
        })
    }

    /// Put back what was remembered for an event before an answer (undo).
    ///
    /// Inputs: the event and the earlier answer: `Some` writes it back,
    /// `None` deletes the event's row.
    pub fn restore_invite_answer(&self, key: &InviteKey<'_>, previous: Option<&StoredInviteAnswer>) -> Result<()> {
        self.write(|tx| put_back(tx, key, previous))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An empty store in a fresh directory with one account.
    fn fixture() -> (tempfile::TempDir, Store, AccountId) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        (dir, store, account)
    }

    /// An answer given at a time.
    fn answer(sequence: u32, answer: InviteAnswer, answered_at: i64) -> StoredInviteAnswer {
        StoredInviteAnswer { sequence, answer, answered_at }
    }

    #[test]
    fn every_answer_is_stored_and_read_back() {
        let (_dir, store, account) = fixture();
        for (n, kind) in [InviteAnswer::Accepted, InviteAnswer::Maybe, InviteAnswer::Declined].into_iter().enumerate() {
            let uid = format!("u{n}");
            let key = InviteKey { account, uid: &uid, recurrence_id: "" };
            assert_eq!(store.invite_answer(&key).unwrap(), None);
            assert_eq!(store.set_invite_answer(&key, &answer(3, kind, 100)).unwrap(), None);
            assert_eq!(store.invite_answer(&key).unwrap(), Some(answer(3, kind, 100)));
        }
    }

    #[test]
    fn answers_are_kept_per_instance_and_per_account() {
        let (_dir, store, account) = fixture();
        let other = store.add_account("other@example.com", "Other").unwrap();
        let whole = InviteKey { account, uid: "u", recurrence_id: "" };
        let instance = InviteKey { account, uid: "u", recurrence_id: "20261216T100000" };
        let elsewhere = InviteKey { account: other, uid: "u", recurrence_id: "" };
        store.set_invite_answer(&whole, &answer(0, InviteAnswer::Accepted, 1)).unwrap();
        store.set_invite_answer(&instance, &answer(1, InviteAnswer::Declined, 2)).unwrap();
        assert_eq!(store.invite_answer(&whole).unwrap(), Some(answer(0, InviteAnswer::Accepted, 1)));
        assert_eq!(store.invite_answer(&instance).unwrap(), Some(answer(1, InviteAnswer::Declined, 2)));
        assert_eq!(store.invite_answer(&elsewhere).unwrap(), None);
    }

    #[test]
    fn a_new_answer_returns_the_one_it_replaced_and_restore_puts_it_back() {
        let (_dir, store, account) = fixture();
        let key = InviteKey { account, uid: "u", recurrence_id: "" };
        let first = answer(0, InviteAnswer::Accepted, 10);
        let second = answer(2, InviteAnswer::Maybe, 20);
        assert_eq!(store.set_invite_answer(&key, &first).unwrap(), None);
        assert_eq!(store.set_invite_answer(&key, &second).unwrap(), Some(first));
        store.restore_invite_answer(&key, Some(&first)).unwrap();
        assert_eq!(store.invite_answer(&key).unwrap(), Some(first));
        store.restore_invite_answer(&key, None).unwrap();
        assert_eq!(store.invite_answer(&key).unwrap(), None);
        store.restore_invite_answer(&key, None).unwrap();
        assert_eq!(store.invite_answer(&key).unwrap(), None, "deleting twice changes nothing");
    }

    #[test]
    fn answers_go_with_their_account() {
        let (_dir, store, account) = fixture();
        let key = InviteKey { account, uid: "u", recurrence_id: "" };
        store.set_invite_answer(&key, &answer(0, InviteAnswer::Accepted, 1)).unwrap();
        store.remove_account(account).unwrap();
        let rows: i64 =
            store.read(|conn| Ok(conn.query_row("SELECT COUNT(*) FROM invite_answer", [], |row| row.get(0))?)).unwrap();
        assert_eq!(rows, 0);
    }

    #[test]
    fn an_unknown_stored_answer_is_reported_as_corrupt() {
        let (_dir, store, account) = fixture();
        store
            .write(|tx| {
                tx.execute(
                    "INSERT INTO invite_answer (account_id, uid, sequence, answer, answered_at) VALUES (?1, 'u', 0, 7, 0)",
                    [account.0],
                )?;
                Ok(())
            })
            .unwrap();
        let key = InviteKey { account, uid: "u", recurrence_id: "" };
        assert!(matches!(store.invite_answer(&key), Err(StoreError::Corrupt(_))));
    }

    #[test]
    fn every_answer_round_trips_through_its_code() {
        for kind in [InviteAnswer::Accepted, InviteAnswer::Maybe, InviteAnswer::Declined] {
            assert_eq!(InviteAnswer::from_code(kind.code()).unwrap(), kind);
        }
    }
}
