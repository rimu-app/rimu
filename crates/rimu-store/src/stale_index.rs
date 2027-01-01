//! Which messages the search indexes may hold an old text of.
//!
//! The keyword index and the vector store are written after the store, so
//! for a while, and longer when a write fails or the vectors are out of
//! reach, they hold what a message said before it was changed or deleted.
//! The change notes that here in its own transaction (a deletion by a
//! trigger, see migration 0071), and the note goes when the index is known
//! not to have the old text any more.

use rimu_model::DocId;
use rusqlite::{params, Transaction};

use crate::db::Store;
use crate::error::Result;
use crate::withheld::withheld;

/// A message whose text changed after it was indexed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StaleEntry {
    /// The message.
    pub doc: DocId,
    /// Which change this is about: another one gives another number.
    pub change: i64,
    /// Whether the keyword index may hold the old text.
    pub keywords: bool,
    /// Whether the vector store may hold vectors of the old text.
    pub vectors: bool,
    /// Whether the message was deleted.
    pub deleted: bool,
}

/// One of the two search indexes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IndexKind {
    /// The keyword index.
    Keywords,
    /// The vector store.
    Vectors,
}

impl IndexKind {
    /// The index's column in `stale_index`.
    fn column(self) -> &'static str {
        match self {
            Self::Keywords => "keywords",
            Self::Vectors => "vectors",
        }
    }
}

/// Note that both indexes may hold an old text of a message.
///
/// Inputs: the transaction that changes the text and the message's row id.
pub(crate) fn note_stale(tx: &Transaction<'_>, id: i64) -> Result<()> {
    tx.prepare_cached(
        "INSERT OR REPLACE INTO stale_index (message_id, change, keywords, vectors) VALUES (?1, random(), 1, 1)",
    )?
    .execute([id])?;
    Ok(())
}

impl Store {
    /// Everything noted, in no set order.
    ///
    /// Returns the entries; none when both indexes are up to date.
    pub fn stale_entries(&self) -> Result<Vec<StaleEntry>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT message_id, change, keywords, vectors,
                        NOT EXISTS (SELECT 1 FROM message WHERE message.id = stale_index.message_id)
                 FROM stale_index",
            )?;
            let entries = stmt
                .query_map([], |row| {
                    Ok(StaleEntry {
                        doc: row.get::<_, i64>(0)? as DocId,
                        change: row.get(1)?,
                        keywords: row.get(2)?,
                        vectors: row.get(3)?,
                        deleted: row.get(4)?,
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(entries)
        })
    }

    /// The messages of which a search may not use what one index holds: it may
    /// hold an old text of them, or they are withheld
    /// ([`Store::withheld_messages`]) and the text may be from inside.
    ///
    /// Input: the index. Returns their ids, for a search to pass over. A
    /// withheld one is found again as soon as it is known what may be shown,
    /// without being indexed anew.
    pub fn stale_messages(&self, index: IndexKind) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let sql = format!(
                "SELECT message_id FROM stale_index WHERE {} = 1 UNION SELECT m.id FROM message m WHERE {}",
                index.column(),
                withheld!("m")
            );
            let ids = conn
                .prepare_cached(&sql)?
                .query_map([], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(ids)
        })
    }

    /// An index has no old text of some messages any more.
    ///
    /// Inputs: the index and the entries as they were read before the index
    /// was changed; a message that was changed again since stays noted. Call
    /// it once the index has stored that. A message that left the keyword
    /// index and still exists is queued for it again.
    pub fn stale_removed(&self, index: IndexKind, entries: &[StaleEntry]) -> Result<()> {
        if entries.is_empty() {
            return Ok(());
        }
        self.write(|tx| {
            let clear = format!("UPDATE stale_index SET {} = 0 WHERE message_id = ?1 AND change = ?2", index.column());
            let mut clear = tx.prepare_cached(&clear)?;
            let mut forget = tx.prepare_cached(
                "DELETE FROM stale_index WHERE message_id = ?1 AND change = ?2 AND keywords = 0 AND vectors = 0",
            )?;
            let mut queue = tx.prepare_cached("UPDATE message SET indexed = 0 WHERE id = ?1 AND indexed <> 0")?;
            for entry in entries {
                let id = entry.doc as i64;
                clear.execute(params![id, entry.change])?;
                forget.execute(params![id, entry.change])?;
                match index {
                    IndexKind::Keywords => queue.execute([id])?,
                    IndexKind::Vectors => 0,
                };
            }
            Ok(())
        })
    }

    /// Note messages whose old entries were found in an index.
    ///
    /// Input: their ids. As for a change, both indexes count as stale.
    pub fn note_stale_messages(&self, ids: &[DocId]) -> Result<()> {
        self.write(|tx| ids.iter().try_for_each(|id| note_stale(tx, *id as i64)))
    }

    /// Store a setting that forbids what is stored of the inside of encrypted
    /// mail, and note every encrypted message, and every message nobody
    /// looked at yet to tell, in one transaction. The indexes count as stale
    /// for them, and the system's search is to drop those that are withheld
    /// from now on; it gets them again once it is known what may be shown.
    /// Undos that were given up keep no subject from inside (`lost_undos`).
    ///
    /// Inputs: the setting's name and value, as [`Store::set_setting`].
    pub fn set_setting_against_encrypted_text(&self, name: &str, value: &str) -> Result<()> {
        self.write(|tx| {
            crate::encrypted_mail::write_setting(tx, name, value)?;
            tx.execute(
                "INSERT OR REPLACE INTO stale_index (message_id, change, keywords, vectors)
                 SELECT id, random(), 1, 1 FROM message
                 WHERE encrypted = 1 OR encryption_known = 0",
                [],
            )?;
            let withheld: Vec<i64> = tx
                .prepare(concat!("SELECT m.id FROM message m WHERE ", withheld!("m")))?
                .query_map([], |row| row.get(0))?
                .collect::<rusqlite::Result<_>>()?;
            withheld.into_iter().try_for_each(|id| crate::encrypted_mail::leave_system_search(tx, id))?;
            crate::lost_undos::forget_encrypted_subjects(tx)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Flags, Location, MailboxRole, TextSource};

    /// A store with two messages. Returns it, its directory and the ids.
    fn two_messages() -> (Store, tempfile::TempDir, Vec<DocId>) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let mailbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let ids = (1..=2)
            .map(|uid| {
                let parsed = rimu_model::ParsedMessage {
                    message_id: format!("{uid}@x"),
                    subject: "Before".into(),
                    ..Default::default()
                };
                let at = Location { mailbox, uid, flags: Flags::default(), modseq: None };
                store.ingest(&at, format!("raw {uid}").as_bytes(), &parsed).unwrap().doc_id
            })
            .collect();
        (store, dir, ids)
    }

    /// A change is noted with it, and cleared per index; a later change
    /// stays noted when the index only followed the earlier one.
    #[test]
    fn a_change_stays_noted_until_both_indexes_followed_it() {
        let (store, _dir, ids) = two_messages();
        store.mark_indexed(&ids).unwrap();
        assert_eq!(store.stale_entries().unwrap(), vec![]);
        let relist = |subject: &str| {
            let parsed = rimu_model::ParsedMessage { subject: subject.into(), ..Default::default() };
            assert!(store.relist_message(ids[0], &parsed, TextSource::Plain).unwrap());
        };
        relist("After");
        let first = store.stale_entries().unwrap();
        assert_eq!((first.len(), first[0].doc, first[0].deleted), (1, ids[0], false));
        store.mark_indexed(&ids).unwrap();
        store.stale_removed(IndexKind::Keywords, &first).unwrap();
        assert_eq!(store.unindexed(10).unwrap(), vec![ids[0]], "queued again");
        assert!(store.stale_messages(IndexKind::Keywords).unwrap().is_empty());
        assert_eq!(store.stale_messages(IndexKind::Vectors).unwrap(), vec![ids[0]]);

        relist("Later");
        store.stale_removed(IndexKind::Vectors, &first).unwrap();
        let second = store.stale_entries().unwrap();
        assert!(second[0].keywords && second[0].vectors, "the later change is another one");
        for index in [IndexKind::Vectors, IndexKind::Keywords] {
            store.stale_removed(index, &second).unwrap();
        }
        assert_eq!(store.stale_entries().unwrap(), vec![]);
    }

    /// Every deletion is noted, also one that comes with the account's.
    #[test]
    fn a_deleted_message_is_noted() {
        let (store, _dir, ids) = two_messages();
        let account = store.accounts().unwrap()[0].id;
        store.remove_account(account).unwrap();
        let mut noted = store.stale_entries().unwrap();
        noted.sort_by_key(|entry| entry.doc);
        assert_eq!(noted.iter().map(|entry| entry.doc).collect::<Vec<_>>(), ids);
        assert!(noted.iter().all(|entry| entry.deleted && entry.keywords && entry.vectors));
    }
}
