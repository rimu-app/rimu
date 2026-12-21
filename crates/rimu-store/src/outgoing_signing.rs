//! Signing outgoing mail: an account's choice, and what a queued message
//! still waits for.
//!
//! A message is signed when it is handed to the server, not when it is
//! queued: until then it can be edited, and the private key is asked for
//! once, for mail that really goes. The outbox entry carries the way it is
//! to be signed from the moment it is queued, so a change of the account's
//! choice meanwhile does not change mail already on its way.

use rusqlite::{params, OptionalExtension, Transaction};

use crate::db::Store;
use crate::drafts::DraftId;
use crate::error::{Result, StoreError};
use crate::outbox::OutboxId;
use crate::types::AccountId;

/// A way of signing outgoing mail.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum OutgoingSigning {
    /// With the S/MIME certificate of the sending address.
    Smime,
    /// With the OpenPGP key of the sending address.
    Pgp,
}

impl OutgoingSigning {
    /// Every way, for iteration in tests.
    pub const ALL: [OutgoingSigning; 2] = [OutgoingSigning::Smime, OutgoingSigning::Pgp];

    /// The way's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            OutgoingSigning::Smime => "smime",
            OutgoingSigning::Pgp => "pgp",
        }
    }

    /// Parse a stored name.
    ///
    /// Input: the database text. Returns the way, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        OutgoingSigning::ALL
            .into_iter()
            .find(|way| way.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("signing {text:?}")))
    }
}

/// What `draft.cancelled_sign` holds for a message that was queued
/// unsigned.
const UNSIGNED: &str = "none";

/// Note on a draft how the outbox message it is made from was to be
/// signed, in the transaction that takes the message out of the outbox.
/// Call it before the outbox row is deleted.
///
/// Inputs: the transaction, the outbox id, the new draft and how the
/// stored message itself is signed, as its bytes show (`None` for a
/// message that is not `multipart/signed`). The requirement is what the
/// message was queued with: its `sign`; or what it was signed as when an
/// attempt to send it got that far (`signed_as`); or, for a message
/// signed before `signed_as` existed (migration 0045 could not fill it
/// in), what its bytes show. Only a message that is none of these was
/// queued unsigned.
pub(crate) fn remember_cancelled_sign(
    tx: &Transaction<'_>,
    id: OutboxId,
    draft: DraftId,
    signed: Option<OutgoingSigning>,
) -> Result<()> {
    tx.execute(
        "UPDATE draft SET cancelled_sign =
             COALESCE((SELECT COALESCE(sign, signed_as) FROM outbox WHERE id = ?1), ?3, ?4)
         WHERE id = ?2",
        params![id.0, draft.0, signed.map(OutgoingSigning::as_str), UNSIGNED],
    )?;
    Ok(())
}

/// Note on a draft the signature the core had put after the quoted
/// original of the outbox message it is made from, in the transaction
/// that takes the message out of the outbox.
///
/// Inputs: the transaction, the new draft and the signature: the block
/// as written (`-- ` line first), an empty text for a message with an
/// original and no signature after it, or `None` when the message does
/// not say (no original), which leaves the draft to follow the account.
pub(crate) fn remember_cancelled_footer(tx: &Transaction<'_>, draft: DraftId, footer: Option<&str>) -> Result<()> {
    tx.execute("UPDATE draft SET cancelled_footer = ?2 WHERE id = ?1", params![draft.0, footer])?;
    Ok(())
}

/// Read a draft's stored `cancelled_sign`.
///
/// Input: the column's value. Returns `None` for NULL (not a cancelled
/// message any more), `Some(None)` for one that was queued unsigned and
/// `Some(Some(way))` for one that was to be signed.
pub(crate) fn cancelled_requirement(stored: Option<&str>) -> Result<Option<Option<OutgoingSigning>>> {
    match stored {
        None => Ok(None),
        Some(UNSIGNED) => Ok(Some(None)),
        Some(name) => Ok(Some(Some(OutgoingSigning::parse(name)?))),
    }
}

/// Parse a stored, optional name.
///
/// Input: the column's value. Returns `None` for NULL, else as
/// [`OutgoingSigning::parse`].
fn parse_optional(text: Option<String>) -> Result<Option<OutgoingSigning>> {
    text.as_deref().map(OutgoingSigning::parse).transpose()
}

impl Store {
    /// How an account signs the mail it sends.
    ///
    /// Input: the account. Returns its choice, `None` for off (which every
    /// account starts with), or [`StoreError::NotFound`] if the account
    /// does not exist.
    pub fn sign_outgoing(&self, account: AccountId) -> Result<Option<OutgoingSigning>> {
        let stored: Option<String> = self.read(|conn| {
            conn.query_row("SELECT sign_outgoing FROM account WHERE id = ?1", [account.0], |row| row.get(0))
                .optional()?
                .ok_or(StoreError::NotFound("account"))
        })?;
        parse_optional(stored)
    }

    /// Choose how an account signs the mail it sends.
    ///
    /// Inputs: the account and the way, `None` for off. Mail already
    /// queued keeps what it was queued with. Returns
    /// [`StoreError::NotFound`] if the account does not exist.
    pub fn set_sign_outgoing(&self, account: AccountId, signing: Option<OutgoingSigning>) -> Result<()> {
        self.write(|tx| {
            let changed = tx.execute(
                "UPDATE account SET sign_outgoing = ?2 WHERE id = ?1",
                params![account.0, signing.map(OutgoingSigning::as_str)],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("account"));
            }
            Ok(())
        })
    }

    /// How a queued message is still to be signed.
    ///
    /// Input: the outbox id. Returns the way, or `None` for a message that
    /// goes unsigned, one that is signed already, and an unknown id.
    pub fn outgoing_signing(&self, id: OutboxId) -> Result<Option<OutgoingSigning>> {
        let stored: Option<String> = self.read(|conn| {
            Ok(conn
                .query_row("SELECT sign FROM outbox WHERE id = ?1", [id.0], |row| row.get(0))
                .optional()?
                .flatten())
        })?;
        parse_optional(stored)
    }

    /// How a draft's message was to be signed when it was taken back out
    /// of the Outbox.
    ///
    /// Input: the draft. Returns `None` for a draft that is not such a
    /// message any more (never was, or was changed since, or is gone);
    /// else the requirement: `Some(None)` for a message that was queued
    /// unsigned, `Some(Some(way))` for one that was to be signed or was
    /// signed already.
    pub fn draft_cancelled_sign(&self, draft: DraftId) -> Result<Option<Option<OutgoingSigning>>> {
        let stored: Option<String> = self.read(|conn| {
            Ok(conn
                .query_row("SELECT cancelled_sign FROM draft WHERE id = ?1", [draft.0], |row| row.get(0))
                .optional()?
                .flatten())
        })?;
        cancelled_requirement(stored.as_deref())
    }

    /// The signature the core had put after the quoted original of a
    /// draft's message when it was taken back out of the Outbox.
    ///
    /// Input: the draft. Returns `None` for a draft that is not such a
    /// message any more (never was, or was changed since, or is gone),
    /// for one whose message did not say, and for one cancelled before
    /// this was kept; else the block as written, empty for a message
    /// that had none.
    pub fn draft_cancelled_footer(&self, draft: DraftId) -> Result<Option<String>> {
        self.read(|conn| {
            Ok(conn
                .query_row("SELECT cancelled_footer FROM draft WHERE id = ?1", [draft.0], |row| row.get(0))
                .optional()?
                .flatten())
        })
    }

    /// Replace the raw bytes of a message claimed with
    /// [`Store::claim_outgoing`] by its signed form, and note that it
    /// waits for no signature any more, in one transaction: a message is
    /// never signed twice, whatever becomes of this attempt to send it.
    ///
    /// Inputs: the outbox id and the signed message. The old file goes
    /// unless something else uses it. Returns false, changing nothing,
    /// when the message is not being sent.
    pub fn replace_outgoing_signed(&self, id: OutboxId, raw: &[u8]) -> Result<bool> {
        let hash = self.blobs.put(raw)?;
        let old: Option<Vec<u8>> = self.write(|tx| {
            self.blobs.put_hashed(&hash, raw)?;
            let old: Option<Vec<u8>> = tx
                .query_row("SELECT content_hash FROM outbox WHERE id = ?1 AND state = 'sending'", [id.0], |row| row.get(0))
                .optional()?;
            if old.is_some() {
                tx.execute(
                    "UPDATE outbox SET content_hash = ?2, signed_as = sign, sign = NULL WHERE id = ?1",
                    params![id.0, &hash.0[..]],
                )?;
            }
            Ok(old)
        })?;
        match old {
            Some(old) => {
                if old[..] != hash.0[..] {
                    self.discard_stored_hash(&old);
                }
                Ok(true)
            }
            None => {
                self.discard_blob_if_unused(&hash);
                Ok(false)
            }
        }
    }
}
