//! The feed for the operating system's search (Spotlight on macOS).
//!
//! The store only keeps the books: which messages the app has handed to the
//! system's index (`message.system_search`), which ones the index must drop
//! (`system_search_removed`), and the token that ties the index to this
//! store. The app does the talking to the system.
//!
//! What belongs in the system's index is what a conversation shows: mail
//! with a copy outside Trash and Junk that is not a draft (the rule of
//! [`hidden_from_threads`]).

use rimu_model::DocId;
use rusqlite::{params, OptionalExtension};

use crate::db::Store;
use crate::error::Result;
use crate::query::hidden_from_threads;
use crate::withheld::withheld;

impl Store {
    /// The token of the system index this store was last fed into.
    ///
    /// Returns the token, or `None` when the store feeds no index.
    pub fn system_search_token(&self) -> Result<Option<String>> {
        self.read(|conn| {
            Ok(conn.query_row("SELECT token FROM system_search WHERE id = 1", [], |row| row.get(0)).optional()?)
        })
    }

    /// Start the feed over: nothing is in the system's index any more.
    ///
    /// Input: the token of the emptied index that will be fed from now on,
    /// or `None` when the feed is switched off. Every message waits again
    /// and the removal notes are dropped.
    pub fn reset_system_search(&self, token: Option<&str>) -> Result<()> {
        self.write(|tx| {
            tx.execute("UPDATE message SET system_search = 0 WHERE system_search <> 0", [])?;
            tx.execute("DELETE FROM system_search_removed", [])?;
            tx.execute("DELETE FROM system_search", [])?;
            if let Some(token) = token {
                tx.execute("INSERT INTO system_search (id, token) VALUES (1, ?1)", params![token])?;
            }
            Ok(())
        })
    }

    /// Messages that belong in the system's index and are not there yet,
    /// newest date first.
    ///
    /// Input: the maximum number of ids. Mail only in Trash or Junk and
    /// drafts never wait, a message with a removal note waits only once
    /// the system dropped its old entry, and one whose text is withheld
    /// ([`Store::withheld_messages`]) once it is known what may be shown.
    /// Returns the ids.
    pub fn system_search_waiting(&self, limit: usize) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let sql = format!(
                "SELECT m.id FROM message m
                 WHERE m.system_search = 0 AND NOT {hidden} AND NOT {withheld}
                   AND NOT EXISTS (SELECT 1 FROM system_search_removed r WHERE r.message_id = m.id)
                 ORDER BY m.date DESC LIMIT ?1",
                hidden = hidden_from_threads("m"),
                withheld = withheld!("m")
            );
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt
                .query_map([limit as i64], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Record that messages are in the system's index.
    ///
    /// Input: their ids. Call after the system accepted them. A message
    /// deleted from the store meanwhile gets a removal note instead, so the
    /// entry just written is taken out again. One that got a removal note
    /// meanwhile (its content was replaced, see [`Store::relist_message`])
    /// is not marked: the entry just written holds the old content, is taken
    /// out by that note, and the message waits again.
    pub fn mark_system_search_listed(&self, ids: &[DocId]) -> Result<()> {
        self.write(|tx| {
            let mut mark = tx.prepare_cached(
                "UPDATE message SET system_search = 1
                 WHERE id = ?1 AND NOT EXISTS (SELECT 1 FROM system_search_removed WHERE message_id = ?1)",
            )?;
            let mut note = tx.prepare_cached("INSERT OR IGNORE INTO system_search_removed (message_id) VALUES (?1)")?;
            for id in ids {
                if mark.execute([*id as i64])? == 0 {
                    note.execute([*id as i64])?;
                }
            }
            Ok(())
        })
    }

    /// Note for removal every message in the system's index that no longer
    /// belongs there: mail now only in Trash or Junk, and drafts.
    ///
    /// Such a message waits again once it is restored. Returns how many
    /// messages were noted.
    pub fn withdraw_hidden_from_system_search(&self) -> Result<usize> {
        self.write(|tx| {
            // Start from the few mailboxes that hide mail (and the messages
            // being deleted from them), not from every message: CROSS JOIN keeps SQLite to this order.
            let sql = format!(
                "SELECT DISTINCT m.id
                 FROM (SELECT mm.message_id AS id
                       FROM mailbox b CROSS JOIN mailbox_message mm ON mm.mailbox_id = b.id
                       WHERE b.role IN ('drafts', 'trash', 'junk')
                       UNION ALL
                       SELECT message_id FROM action WHERE kind = 'delete') c
                 CROSS JOIN message m ON m.id = c.id
                 WHERE m.system_search = 1 AND {hidden}",
                hidden = hidden_from_threads("m")
            );
            let ids: Vec<i64> =
                tx.prepare(&sql)?.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
            let mut note = tx.prepare_cached("INSERT OR IGNORE INTO system_search_removed (message_id) VALUES (?1)")?;
            let mut unmark = tx.prepare_cached("UPDATE message SET system_search = 0 WHERE id = ?1")?;
            for id in &ids {
                note.execute([id])?;
                unmark.execute([id])?;
            }
            Ok(ids.len())
        })
    }

    /// Messages the system's index must drop, lowest id first.
    ///
    /// Input: the maximum number of ids. Returns the ids; pass them to
    /// [`Store::forget_system_search_removed`] once the system dropped them.
    pub fn system_search_removed(&self, limit: usize) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let mut stmt =
                conn.prepare_cached("SELECT message_id FROM system_search_removed ORDER BY message_id LIMIT ?1")?;
            let rows = stmt
                .query_map([limit as i64], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Drop removal notes the system's index has acted on.
    ///
    /// Input: the ids returned by [`Store::system_search_removed`].
    pub fn forget_system_search_removed(&self, ids: &[DocId]) -> Result<()> {
        self.write(|tx| {
            let mut stmt = tx.prepare_cached("DELETE FROM system_search_removed WHERE message_id = ?1")?;
            for id in ids {
                stmt.execute([*id as i64])?;
            }
            Ok(())
        })
    }
}
