//! What the store keeps about encrypted mail: which messages are
//! encrypted, and the row of one when what may be shown of it changes.
//! Also the named settings the core reads while mail is synced.

use rimu_model::{DocId, ParsedMessage};
use rusqlite::{params, Connection, OptionalExtension, Transaction};

use crate::db::Store;
use crate::error::Result;
use crate::stale_index::note_stale;

/// Whether a message's row says something else about its content than its
/// parsed form does.
///
/// Inputs: a connection, the message's row id and its parsed form. The
/// subject, the preview, whether it has an HTML body and its attachments
/// are compared. Returns false for an unknown message.
pub(crate) fn content_differs(conn: &Connection, id: i64, parsed: &ParsedMessage) -> Result<bool> {
    let Some(current) = conn
        .query_row("SELECT subject, preview, has_attachments, has_html FROM message WHERE id = ?1", [id], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?, row.get::<_, bool>(2)?, row.get::<_, bool>(3)?))
        })
        .optional()?
    else {
        return Ok(false);
    };
    let has_attachments = parsed.attachments.iter().any(|a| !a.inline);
    if current != (parsed.subject.clone(), parsed.preview.clone(), has_attachments, parsed.has_html) {
        return Ok(true);
    }
    let mut stmt =
        conn.prepare_cached("SELECT filename, mime, size, inline FROM attachment WHERE message_id = ?1 ORDER BY ord")?;
    let listed: Vec<(Option<String>, String, i64, bool)> = stmt
        .query_map([id], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let wanted: Vec<(Option<String>, String, i64, bool)> =
        parsed.attachments.iter().map(|a| (a.filename.clone(), a.mime.clone(), a.size as i64, a.inline)).collect();
    Ok(listed != wanted)
}

/// Write what a message's row says about its content, and queue the
/// message for the keyword index and the system's search again.
///
/// Inputs: the write transaction, the message's row id and its parsed form.
/// The columns [`content_differs`] compares are replaced, what the search
/// indexes hold counts as stale (`stale_index`), and a note is left
/// that the system's search must drop what it holds of the message first
/// (see [`Store::relist_message`]).
pub(crate) fn write_content(tx: &Transaction<'_>, id: i64, parsed: &ParsedMessage) -> Result<()> {
    let has_attachments = parsed.attachments.iter().any(|a| !a.inline);
    tx.execute(
        "UPDATE message SET subject = ?2, preview = ?3, has_attachments = ?4, has_html = ?5, indexed = 0,
                system_search = 0
         WHERE id = ?1",
        params![id, parsed.subject, parsed.preview, has_attachments, parsed.has_html],
    )?;
    // Noted even when the message is not marked as listed: a batch
    // with the old content may be on its way to the system.
    tx.execute("INSERT OR IGNORE INTO system_search_removed (message_id) VALUES (?1)", [id])?;
    note_stale(tx, id)?;
    tx.execute("DELETE FROM attachment WHERE message_id = ?1", [id])?;
    let mut insert = tx.prepare_cached(
        "INSERT INTO attachment (message_id, ord, filename, mime, size, content_id, inline)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
    )?;
    for (ord, att) in parsed.attachments.iter().enumerate() {
        insert.execute(params![id, ord as i64, att.filename, att.mime, att.size as i64, att.content_id, att.inline])?;
    }
    Ok(())
}

/// Store a named setting in a transaction.
///
/// Inputs: the transaction, the name and the value, which replaces any
/// earlier one.
pub(crate) fn write_setting(tx: &Transaction<'_>, name: &str, value: &str) -> Result<()> {
    tx.execute(
        "INSERT INTO setting (name, value) VALUES (?1, ?2)
         ON CONFLICT (name) DO UPDATE SET value = excluded.value",
        params![name, value],
    )?;
    Ok(())
}

impl Store {
    /// Mark a message as encrypted.
    ///
    /// Input: the message. An unknown message is ignored. Returns an
    /// error if the update fails.
    pub fn mark_encrypted(&self, doc_id: DocId) -> Result<()> {
        self.write(|tx| {
            tx.execute("UPDATE message SET encrypted = 1 WHERE id = ?1 AND encrypted = 0", [doc_id as i64])?;
            Ok(())
        })
    }

    /// The messages marked as encrypted, oldest id first.
    ///
    /// Returns their ids.
    pub fn encrypted_messages(&self) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached("SELECT id FROM message WHERE encrypted = 1 ORDER BY id")?;
            let ids = stmt
                .query_map([], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(ids)
        })
    }

    /// Replace what a message's row says about its content, and queue the
    /// message for the keyword index and the system's search again.
    ///
    /// Inputs: the message and its parsed form as it should be listed now
    /// (for encrypted mail: with or without what is inside). The subject,
    /// the preview, whether it has an HTML body, and its attachments are
    /// replaced; who it is from, its date and its thread stay. The system's
    /// search must drop what it holds of the message before it gets the new
    /// content: a removal note is left (see
    /// [`Store::system_search_removed`]), which also holds when the message
    /// is trashed or deleted before it is listed again. An unknown message
    /// is ignored. Returns whether the row said something else
    /// before; when it did not, nothing is written or queued.
    pub fn relist_message(&self, doc_id: DocId, parsed: &ParsedMessage) -> Result<bool> {
        let id = doc_id as i64;
        self.write(|tx| {
            if !content_differs(tx, id, parsed)? {
                return Ok(false);
            }
            write_content(tx, id, parsed)?;
            Ok(true)
        })
    }

    /// Read a named setting.
    ///
    /// Input: its name. Returns the stored value, or `None` when it was
    /// never set.
    pub fn setting(&self, name: &str) -> Result<Option<String>> {
        self.read(|conn| {
            Ok(conn.query_row("SELECT value FROM setting WHERE name = ?1", [name], |row| row.get(0)).optional()?)
        })
    }

    /// Store a named setting.
    ///
    /// Inputs: its name and the value, which replaces any earlier one.
    /// Returns an error if the write fails.
    pub fn set_setting(&self, name: &str, value: &str) -> Result<()> {
        self.write(|tx| write_setting(tx, name, value))
    }
}

#[cfg(test)]
mod tests {
    use rimu_model::{ParsedAttachment, ParsedMessage};

    use crate::{Flags, Location, MailboxRole, Store};

    /// A store with one account, one mailbox and one stored message.
    ///
    /// Returns the store (in a temporary directory that lives as long as
    /// the second value) and the message's id.
    fn store_with_a_message() -> (Store, tempfile::TempDir, u64) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let mailbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let parsed = ParsedMessage {
            message_id: "a@example.com".into(),
            subject: "...".into(),
            preview: "Encrypted message".into(),
            ..Default::default()
        };
        let location = Location { mailbox, uid: 1, flags: Flags::default(), modseq: None };
        let ingested = store.ingest(&location, b"Subject: ...\r\n\r\nx", &parsed).unwrap();
        (store, dir, ingested.doc_id)
    }

    #[test]
    fn encrypted_messages_are_marked_and_listed() {
        let (store, _dir, id) = store_with_a_message();
        assert!(store.encrypted_messages().unwrap().is_empty());
        store.mark_encrypted(id).unwrap();
        store.mark_encrypted(id).unwrap();
        store.mark_encrypted(id + 100).unwrap();
        assert_eq!(store.encrypted_messages().unwrap(), vec![id]);
    }

    #[test]
    fn a_relisted_message_shows_its_new_content_and_waits_for_the_index() {
        let (store, _dir, id) = store_with_a_message();
        store.mark_indexed(&[id]).unwrap();
        let opened = ParsedMessage {
            message_id: "a@example.com".into(),
            subject: "Offer for the studio".into(),
            preview: "The offer is 4,200 euros.".into(),
            attachments: vec![ParsedAttachment {
                filename: Some("terms.txt".into()),
                mime: "text/plain".into(),
                size: 12,
                ..Default::default()
            }],
            ..Default::default()
        };
        assert!(store.relist_message(id, &opened).unwrap());
        let summary = store.summaries(&[id]).unwrap().remove(0);
        assert_eq!(summary.subject, "Offer for the studio");
        assert_eq!(summary.preview, "The offer is 4,200 euros.");
        assert!(summary.has_attachments);
        assert_eq!(store.unindexed(10).unwrap(), vec![id]);

        // The same again changes nothing and queues nothing.
        store.mark_indexed(&[id]).unwrap();
        assert!(!store.relist_message(id, &opened).unwrap());
        assert!(store.unindexed(10).unwrap().is_empty());

        // And back.
        let closed = ParsedMessage {
            message_id: "a@example.com".into(),
            subject: "...".into(),
            preview: "Encrypted message".into(),
            ..Default::default()
        };
        assert!(store.relist_message(id, &closed).unwrap());
        let summary = store.summaries(&[id]).unwrap().remove(0);
        assert_eq!((summary.subject.as_str(), summary.preview.as_str(), summary.has_attachments), ("...", "Encrypted message", false));
        assert!(!store.relist_message(id + 100, &closed).unwrap(), "an unknown message is ignored");
    }

    #[test]
    fn a_relisted_message_leaves_the_systems_search_before_it_waits_again() {
        let (store, _dir, id) = store_with_a_message();
        store.mark_system_search_listed(&[id]).unwrap();
        let opened = ParsedMessage {
            message_id: "a@example.com".into(),
            subject: "Offer for the studio".into(),
            preview: "The offer is 4,200 euros.".into(),
            ..Default::default()
        };
        assert!(store.relist_message(id, &opened).unwrap());
        assert_eq!(store.system_search_removed(10).unwrap(), vec![id]);
        assert!(store.system_search_waiting(10).unwrap().is_empty(), "the old entry goes first");
        // A batch read before the change is reported only now: the message
        // does not count as listed.
        store.mark_system_search_listed(&[id]).unwrap();
        store.forget_system_search_removed(&[id]).unwrap();
        assert_eq!(store.system_search_waiting(10).unwrap(), vec![id]);

        // The same again changes nothing and queues nothing.
        store.mark_system_search_listed(&[id]).unwrap();
        assert!(!store.relist_message(id, &opened).unwrap());
        assert!(store.system_search_removed(10).unwrap().is_empty());
        assert!(store.system_search_waiting(10).unwrap().is_empty());
    }

    #[test]
    fn settings_are_kept_by_name() {
        let (store, _dir, _) = store_with_a_message();
        assert_eq!(store.setting("search-encrypted-mail").unwrap(), None);
        store.set_setting("search-encrypted-mail", "1").unwrap();
        store.set_setting("search-encrypted-mail", "0").unwrap();
        assert_eq!(store.setting("search-encrypted-mail").unwrap().as_deref(), Some("0"));
    }
}
