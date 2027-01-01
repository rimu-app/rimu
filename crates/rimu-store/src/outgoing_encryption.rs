//! Encrypting outgoing mail: what a queued message still waits for, and
//! the keys known for the people it goes to.
//!
//! A message is encrypted when it is handed to the server. Until the
//! server has it the outbox keeps the readable message, which can become a
//! draft again; from then on it keeps what was sent, and nothing readable
//! is left behind.

use rimu_model::mailbox_as_kept;
use rusqlite::{params, OptionalExtension};

use crate::attached_files::drop_attached;
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::outbox::{OutboxId, OutboxState};
use crate::signing_keys::PgpKeySource;

/// A way of encrypting outgoing mail.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum OutgoingEncryption {
    /// OpenPGP (PGP/MIME), signed with the same kind.
    Pgp,
    /// S/MIME, signed with the same kind.
    Smime,
}

impl OutgoingEncryption {
    /// Every way, for code that must handle each.
    pub const ALL: [OutgoingEncryption; 2] = [OutgoingEncryption::Pgp, OutgoingEncryption::Smime];

    /// The name the way is stored under.
    pub fn as_str(self) -> &'static str {
        match self {
            OutgoingEncryption::Pgp => "pgp",
            OutgoingEncryption::Smime => "smime",
        }
    }

    /// Parse a stored name.
    ///
    /// Input: the name. Returns the way, or an error for an unknown name:
    /// a message that is to be encrypted in a way this build does not know
    /// must never be taken for one that goes readable.
    pub fn parse(text: &str) -> Result<Self> {
        match text {
            "pgp" => Ok(OutgoingEncryption::Pgp),
            "smime" => Ok(OutgoingEncryption::Smime),
            other => Err(StoreError::Corrupt(format!("encryption {other:?}"))),
        }
    }
}

/// An OpenPGP key stored for an address, for writing to it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecipientPgpKey {
    /// The primary key's fingerprint, upper-case hex.
    pub fingerprint: String,
    /// The key, binary.
    pub key: Vec<u8>,
    /// Where the key came from for this address.
    pub source: PgpKeySource,
    /// When the address announced it last (the date of that mail), or when
    /// the user added its file, Unix seconds.
    pub announced_at: i64,
    /// When a message to the address was last encrypted to it, if ever.
    pub encrypted_at: Option<i64>,
}

impl Store {
    /// The OpenPGP keys stored for an address, for writing to it.
    ///
    /// Input: the address (case does not matter). Returns them with the
    /// newest announcement first. A key from a source this build does not
    /// know is left out.
    pub fn pgp_keys_for(&self, email: &str) -> Result<Vec<RecipientPgpKey>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT k.fingerprint, k.key, a.source, COALESCE(a.announced_at, a.first_seen) AS announced,
                        a.encrypted_at
                 FROM pgp_key_address a JOIN pgp_key k ON k.fingerprint = a.fingerprint
                 WHERE a.email = ?1 ORDER BY announced DESC, k.fingerprint",
            )?;
            let rows = stmt
                .query_map(params![mailbox_as_kept(email)], |row| {
                    let source: String = row.get(2)?;
                    Ok(PgpKeySource::from_str(&source).map(|source| -> rusqlite::Result<RecipientPgpKey> {
                        Ok(RecipientPgpKey {
                            fingerprint: row.get(0)?,
                            key: row.get(1)?,
                            source,
                            announced_at: row.get(3)?,
                            encrypted_at: row.get(4)?,
                        })
                    }))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows.into_iter().flatten().collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    /// Record that a message was sent encrypted to people's keys.
    ///
    /// Inputs: the address and the key's fingerprint for each, and the
    /// current time in Unix seconds. A key not stored for its address (the
    /// user's own) is passed over.
    pub fn note_encrypted_to(&self, keys: &[(String, String)], now: i64) -> Result<()> {
        self.write(|tx| {
            for (email, fingerprint) in keys {
                tx.execute(
                    "UPDATE pgp_key_address SET encrypted_at = ?3 WHERE email = ?1 AND fingerprint = ?2",
                    params![mailbox_as_kept(email), fingerprint, now],
                )?;
            }
            Ok(())
        })
    }

    /// How a queued message is to be encrypted.
    ///
    /// Input: the outbox id. Returns the way, `None` for a message that
    /// goes readable and for an unknown id, and an error for a way this
    /// build does not know.
    pub fn outgoing_encryption(&self, id: OutboxId) -> Result<Option<OutgoingEncryption>> {
        let stored: Option<String> = self.read(|conn| {
            Ok(conn
                .query_row("SELECT encrypt FROM outbox WHERE id = ?1", [id.0], |row| row.get(0))
                .optional()?
                .flatten())
        })?;
        stored.as_deref().map(OutgoingEncryption::parse).transpose()
    }

    /// Record that the server accepted a message that was encrypted for
    /// it, as [`Store::mark_outgoing_sent`] does for one sent as stored.
    ///
    /// Inputs: the outbox id, the message as it was sent, the subject that
    /// one shows and whether a copy must still be put in the Sent mailbox.
    /// In one transaction the entry becomes the message as sent, so the copy
    /// in Sent is that one, and the readable message is given up; its
    /// subject and its text go from the entry too.
    /// Returns false, changing nothing, when the message is not being sent.
    pub fn mark_outgoing_sent_encrypted(
        &self,
        id: OutboxId,
        sent: &[u8],
        subject: &str,
        needs_copy: bool,
    ) -> Result<bool> {
        if !needs_copy {
            return self.mark_outgoing_sent(id, false);
        }
        let hash = self.blobs.put(sent)?;
        let unused = self.write(|tx| {
            self.blobs.put_hashed(&hash, sent)?;
            let readable: Option<Vec<u8>> = tx
                .query_row(
                    "SELECT content_hash FROM outbox WHERE id = ?1 AND state = ?2",
                    params![id.0, OutboxState::Sending.as_str()],
                    |row| row.get(0),
                )
                .optional()?;
            let Some(readable) = readable else { return Ok(None) };
            tx.execute(
                "UPDATE outbox SET content_hash = ?2, state = ?3, subject = ?4, preview = '', footer = NULL,
                                   last_error = NULL, delivery_doubt = 0, handed_over = 0
                 WHERE id = ?1",
                params![id.0, &hash.0[..], OutboxState::Sent.as_str(), subject],
            )?;
            let mut unused = drop_attached(tx, id)?;
            unused.push(readable);
            Ok(Some(unused))
        })?;
        match unused {
            Some(unused) => {
                unused.iter().for_each(|hash| self.discard_stored_hash(hash));
                Ok(true)
            }
            None => {
                self.discard_blob_if_unused(&hash);
                Ok(false)
            }
        }
    }
}

#[cfg(test)]
#[path = "outgoing_encryption_tests.rs"]
mod tests;
