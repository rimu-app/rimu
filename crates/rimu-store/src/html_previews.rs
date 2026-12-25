//! Finding and replacing list previews that show HTML tags.
//!
//! Some senders put a whole HTML document in the plain-text part of a
//! message, and the parser once took it as text, so the row's preview
//! starts with `<html>`. The preview is too short to clean by itself: the
//! core reads such a message again and hands the new preview here.

use rimu_model::DocId;
use rusqlite::{params, OptionalExtension};

use crate::db::Store;
use crate::error::Result;

impl Store {
    /// The messages whose list preview starts like an HTML document.
    ///
    /// Returns, oldest id first, those whose preview starts with `<html` or
    /// `<!doctype html` in any letter case (SQLite's `LIKE` ignores the case
    /// of ASCII letters). A longer word (`<htmlish>`) is among them: the
    /// caller reads the message itself before it changes anything.
    pub fn messages_with_html_previews(&self) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let mut stmt = conn.prepare(
                "SELECT id FROM message WHERE preview LIKE '<html%' OR preview LIKE '<!doctype html%' ORDER BY id",
            )?;
            let ids = stmt
                .query_map([], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(ids)
        })
    }

    /// Replace a message's list preview, and queue the message for the
    /// keyword index and the system's search again.
    ///
    /// Inputs: the message and its new preview. Nothing else of the row
    /// changes. An unknown message is ignored. Returns whether the preview
    /// was another one before; when it was not, nothing is written or
    /// queued.
    pub fn replace_preview(&self, doc_id: DocId, preview: &str) -> Result<bool> {
        let id = doc_id as i64;
        self.write(|tx| {
            let current: Option<String> =
                tx.query_row("SELECT preview FROM message WHERE id = ?1", [id], |row| row.get(0)).optional()?;
            if current.is_none_or(|current| current == preview) {
                return Ok(false);
            }
            tx.execute(
                "UPDATE message SET preview = ?2, indexed = 0, system_search = 0 WHERE id = ?1",
                params![id, preview],
            )?;
            // The text it was read as changed with it.
            crate::stale_index::note_stale(tx, id)?;
            Ok(true)
        })
    }
}

#[cfg(test)]
mod tests {
    use rimu_model::{DocId, ParsedMessage};

    use crate::{Flags, Location, MailboxRole, Store};

    /// A store with one message per preview, all in the Inbox and all
    /// handed to the keyword index and the system's search.
    ///
    /// Input: the previews. Returns the store, its temporary directory
    /// (which must live as long as the store) and the messages' ids.
    fn store_with_previews(previews: &[&str]) -> (Store, tempfile::TempDir, Vec<DocId>) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let mailbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let mut ids = Vec::new();
        for (uid, preview) in (1..).zip(previews) {
            let parsed = ParsedMessage {
                message_id: format!("{uid}@example.com"),
                subject: "Event notification".into(),
                preview: preview.to_string(),
                ..Default::default()
            };
            let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
            let raw = format!("Subject: Event notification\r\n\r\n{uid}");
            ids.push(store.ingest(&location, raw.as_bytes(), &parsed).unwrap().doc_id);
        }
        store.mark_indexed(&ids).unwrap();
        store.mark_system_search_listed(&ids).unwrap();
        (store, dir, ids)
    }

    #[test]
    fn previews_that_start_like_an_html_document_are_found() {
        let (store, _dir, ids) = store_with_previews(&[
            "<html>A login event",
            "A login event",
            "<HTML lang=\"en\"> A login event",
            "<!DOCTYPE html> <html> A login event",
            "Start with <html>",
            "",
        ]);
        assert_eq!(store.messages_with_html_previews().unwrap(), vec![ids[0], ids[2], ids[3]]);
    }

    #[test]
    fn a_replaced_preview_waits_for_both_indexes_once() {
        let (store, _dir, ids) = store_with_previews(&["<html>A login event", "Lunch at noon?"]);
        assert!(store.replace_preview(ids[0], "A login event").unwrap());
        let summary = store.summaries(&[ids[0]]).unwrap().remove(0);
        assert_eq!((summary.preview.as_str(), summary.subject.as_str()), ("A login event", "Event notification"));
        assert_eq!(store.unindexed(10).unwrap(), vec![ids[0]]);
        assert_eq!(store.system_search_waiting(10).unwrap(), vec![ids[0]]);

        // The same again changes nothing and queues nothing.
        store.mark_indexed(&ids).unwrap();
        store.mark_system_search_listed(&ids).unwrap();
        assert!(!store.replace_preview(ids[0], "A login event").unwrap());
        assert!(!store.replace_preview(ids[1] + 100, "x").unwrap(), "an unknown message is ignored");
        assert!(store.unindexed(10).unwrap().is_empty());
        assert!(store.system_search_waiting(10).unwrap().is_empty());
    }
}
