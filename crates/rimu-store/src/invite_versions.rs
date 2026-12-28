//! The newest version seen of each meeting event.
//!
//! One row per account, event and sender in the `invite_version` table
//! (migration 0055), kept when the message it was read from is deleted. The
//! core records a version only for a sender the provider vouched for. See
//! "Calendar invites" in `docs/architecture.md`.

use rimu_model::{mailbox_key, DocId};
use rusqlite::params;

use crate::db::Store;
use crate::error::Result;
use crate::invite_answers::InviteKey;

/// A version of an event. Versions are ordered by `SEQUENCE`, then by when
/// they were written.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct InviteVersion {
    /// The event's `SEQUENCE`.
    pub sequence: u32,
    /// Its `DTSTAMP`, Unix seconds; 0 when it has none that can be read.
    pub stamped_at: i64,
    /// Whether this version cancels the event.
    pub cancelled: bool,
}

impl Store {
    /// Record a version of an event, unless a newer one is known.
    ///
    /// Inputs: the event, the sender's address and the version.
    pub fn note_invite_version(&self, key: &InviteKey<'_>, sender: &str, version: InviteVersion) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "INSERT INTO invite_version (account_id, uid, recurrence_id, sender, sequence, stamped_at, cancelled)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                 ON CONFLICT (account_id, uid, recurrence_id, sender) DO UPDATE SET
                     sequence = excluded.sequence, stamped_at = excluded.stamped_at, cancelled = excluded.cancelled
                 WHERE (excluded.sequence, excluded.stamped_at, excluded.cancelled)
                     > (invite_version.sequence, invite_version.stamped_at, invite_version.cancelled)",
                params![
                    key.account.0,
                    key.uid,
                    key.recurrence_id,
                    mailbox_key(sender),
                    version.sequence,
                    version.stamped_at,
                    version.cancelled
                ],
            )?;
            Ok(())
        })
    }

    /// Forget a version of an event that was kept under a wrong address.
    ///
    /// Inputs: the event, the address exactly as kept, and the version.
    /// Another version kept there stays.
    pub fn forget_invite_version(&self, key: &InviteKey<'_>, kept_as: &str, version: InviteVersion) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "DELETE FROM invite_version WHERE account_id = ?1 AND uid = ?2 AND recurrence_id = ?3 AND sender = ?4
                     AND sequence = ?5 AND stamped_at = ?6 AND cancelled = ?7",
                params![
                    key.account.0,
                    key.uid,
                    key.recurrence_id,
                    kept_as,
                    version.sequence,
                    version.stamped_at,
                    version.cancelled
                ],
            )?;
            Ok(())
        })
    }

    /// The newest version of an event known from any of some senders.
    ///
    /// Inputs: the event and the senders' addresses. Returns
    /// `None` when none of them sent one.
    pub fn newest_invite_version(&self, key: &InviteKey<'_>, senders: &[&str]) -> Result<Option<InviteVersion>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT sequence, stamped_at, cancelled FROM invite_version
                 WHERE account_id = ?1 AND uid = ?2 AND recurrence_id = ?3 AND sender = ?4",
            )?;
            let mut newest = None;
            for sender in senders {
                let versions = stmt
                    .query_map(params![key.account.0, key.uid, key.recurrence_id, mailbox_key(sender)], |row| {
                        Ok(InviteVersion { sequence: row.get(0)?, stamped_at: row.get(1)?, cancelled: row.get(2)? })
                    })?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                newest = newest.max(versions.into_iter().max());
            }
            Ok(newest)
        })
    }

    /// The stored messages with a calendar file, in id order.
    ///
    /// Told by the attachments' types and names.
    pub fn messages_with_calendars(&self) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let mut stmt = conn.prepare(
                "SELECT DISTINCT message_id FROM attachment
                 WHERE mime LIKE 'text/calendar%' OR mime LIKE 'application/ics%' OR filename LIKE '%.ics'
                 ORDER BY message_id",
            )?;
            let ids = stmt
                .query_map([], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(ids)
        })
    }
}
