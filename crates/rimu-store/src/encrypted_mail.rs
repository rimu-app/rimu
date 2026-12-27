//! What the store keeps about encrypted mail: which messages are
//! encrypted, and the row of one when what may be shown of it changes.
//! Also the named settings the core reads while mail is synced.

use rimu_model::{DocId, ParsedMessage};
use rusqlite::{params, Connection, OptionalExtension, Transaction};

use crate::db::Store;
use crate::error::Result;
use crate::stale_index::note_stale;
use crate::withheld::TextSource;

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
    files_differ(conn, id, parsed)
}

/// Whether other files are listed for a message than its parsed form has.
///
/// Inputs: a connection, the message's row id and its parsed form. The
/// names, types, sizes, places and number of the files are compared.
fn files_differ(conn: &Connection, id: i64, parsed: &ParsedMessage) -> Result<bool> {
    let mut stmt =
        conn.prepare_cached("SELECT filename, mime, size, inline FROM attachment WHERE message_id = ?1 ORDER BY ord")?;
    let listed: Vec<(Option<String>, String, i64, bool)> = stmt
        .query_map([id], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let wanted: Vec<(Option<String>, String, i64, bool)> =
        parsed.attachments.iter().map(|a| (a.filename.clone(), a.mime.clone(), a.size as i64, a.inline)).collect();
    Ok(listed != wanted)
}

/// List the files of a message's parsed form in its rows.
///
/// Inputs: the write transaction, the message's row id and its parsed form.
/// Rows that list the same files stay, and with them what hangs on them: the
/// text recognized in a scan, or that nothing more is tried with it. Otherwise
/// all are replaced, and that goes.
fn write_files(tx: &Transaction<'_>, id: i64, parsed: &ParsedMessage) -> Result<()> {
    if !files_differ(tx, id, parsed)? {
        let mut update = tx.prepare_cached(
            "UPDATE attachment SET content_id = ?3 WHERE message_id = ?1 AND ord = ?2 AND content_id IS NOT ?3",
        )?;
        for (ord, att) in parsed.attachments.iter().enumerate() {
            update.execute(params![id, ord as i64, att.content_id])?;
        }
        return Ok(());
    }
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

/// Write what a message's row says about its content, and queue the
/// message for the keyword index and the system's search again.
///
/// Inputs: the write transaction, the message's row id, its parsed form and
/// where that is from, which is stored with it. The columns
/// [`content_differs`] compares are replaced, what the search
/// indexes hold counts as stale (`stale_index`), and a note is left
/// that the system's search must drop what it holds of the message first
/// (see [`Store::relist_message`]).
pub(crate) fn write_content(tx: &Transaction<'_>, id: i64, parsed: &ParsedMessage, source: TextSource) -> Result<()> {
    let has_attachments = parsed.attachments.iter().any(|a| !a.inline);
    tx.execute(
        "UPDATE message SET subject = ?2, preview = ?3, has_attachments = ?4, has_html = ?5, indexed = 0
         WHERE id = ?1",
        params![id, parsed.subject, parsed.preview, has_attachments, parsed.has_html],
    )?;
    write_source(tx, id, source)?;
    leave_system_search(tx, id)?;
    note_stale(tx, id)?;
    write_files(tx, id, parsed)
}

/// Store where the text in a message's row is from.
///
/// Inputs: the write transaction, the message's row id and the source.
fn write_source(tx: &Transaction<'_>, id: i64, source: TextSource) -> Result<()> {
    tx.execute(
        "UPDATE message SET encrypted = ?2, encryption_known = ?3, outside_only = ?4 WHERE id = ?1",
        params![id, source.is_encrypted(), source.is_known(), source.is_outside_only()],
    )?;
    Ok(())
}

/// Have the system's search drop what it holds of a message, which then
/// waits to be handed to it again.
///
/// Inputs: the write transaction and the message's row id. The removal is
/// noted even when the message is not marked as listed: a batch with the old
/// content may be on its way to the system.
pub(crate) fn leave_system_search(tx: &Transaction<'_>, id: i64) -> Result<()> {
    tx.execute("UPDATE message SET system_search = 0 WHERE id = ?1 AND system_search <> 0", [id])?;
    tx.execute("INSERT OR IGNORE INTO system_search_removed (message_id) VALUES (?1)", [id])?;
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
    /// Some messages were looked at and are not encrypted.
    ///
    /// Input: the messages; an unknown one is ignored. What their rows say
    /// may be shown.
    pub fn found_not_encrypted(&self, ids: &[DocId]) -> Result<()> {
        if ids.is_empty() {
            return Ok(());
        }
        self.write(|tx| ids.iter().try_for_each(|id| write_source(tx, *id as i64, TextSource::Plain)))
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
    /// Inputs: the message, its parsed form as it should be listed now
    /// (for encrypted mail: with or without what is inside) and where that is
    /// from. The subject,
    /// the preview, whether it has an HTML body, and its attachments are
    /// replaced; who it is from, its date and its thread stay. The system's
    /// search must drop what it holds of the message before it gets the new
    /// content: a removal note is left (see
    /// [`Store::system_search_removed`]), which also holds when the message
    /// is trashed or deleted before it is listed again. An unknown message
    /// is ignored. Returns whether the row said something else
    /// before; when it did not, only the source is written, and what the
    /// search indexes hold counts as stale when the message was not known to
    /// be encrypted.
    pub fn relist_message(&self, doc_id: DocId, parsed: &ParsedMessage, source: TextSource) -> Result<bool> {
        let id = doc_id as i64;
        self.write(|tx| {
            let marked: Option<bool> =
                tx.query_row("SELECT encrypted FROM message WHERE id = ?1", [id], |row| row.get(0)).optional()?;
            let Some(marked) = marked else { return Ok(false) };
            if content_differs(tx, id, parsed)? {
                write_content(tx, id, parsed, source)?;
                return Ok(true);
            }
            write_source(tx, id, source)?;
            if source.is_encrypted() && !marked {
                note_stale(tx, id)?;
            }
            Ok(false)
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

    use crate::{Arrival, Flags, IndexKind, Location, MailboxRole, Store, TextSource};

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

    /// What is stored of a message says from the start whether it is
    /// encrypted, or that nobody looked; a look settles that once.
    #[test]
    fn whether_a_message_is_encrypted_is_stored_or_looked_up() {
        let (store, _dir, id) = store_with_a_message();
        let mailbox = store.mailboxes(store.accounts().unwrap()[0].id).unwrap()[0].id;
        let known = |uid: u32, source: TextSource| {
            let at = Location { mailbox, uid, flags: Flags::default(), modseq: None };
            let parsed = ParsedMessage { message_id: format!("{uid}@x"), ..Default::default() };
            store.ingest_known(&at, format!("raw {uid}").as_bytes(), &parsed, source, Arrival::New).unwrap().doc_id
        };
        let (secret, plain) = (known(2, TextSource::Outside), known(3, TextSource::Plain));
        assert_eq!(store.encrypted_messages().unwrap(), vec![secret]);
        assert_eq!(store.messages_to_look_at().unwrap(), vec![id]);

        store.set_setting_against_encrypted_text("search-encrypted-mail", "0").unwrap();
        let mut stale = store.stale_messages(IndexKind::Keywords).unwrap();
        stale.sort_unstable();
        assert_eq!(stale, vec![id, secret], "not the plain one, {plain}");

        let row = ParsedMessage { subject: "...".into(), preview: "Encrypted message".into(), ..Default::default() };
        assert!(!store.relist_message(id, &row, TextSource::Outside).unwrap(), "it said so before");
        assert_eq!(store.encrypted_messages().unwrap(), vec![id, secret]);
        assert!(store.messages_to_look_at().unwrap().is_empty());
    }

    /// A message filed after sending that gets the bytes of the server's copy
    /// is known by those: what was known of its own says nothing any more.
    #[test]
    fn a_sent_message_is_known_by_the_bytes_the_server_has() {
        for (source, expected) in [(TextSource::Outside, 1), (TextSource::Plain, 0)] {
            let dir = tempfile::tempdir().unwrap();
            let store = Store::open(dir.path()).unwrap();
            let account = store.add_account("me@example.com", "Me").unwrap();
            let sent = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
            let parsed = ParsedMessage { message_id: "a@example.com".into(), ..Default::default() };
            let filed = store.file_sent_locally(account, crate::OutboxId(1), b"sent", &parsed).unwrap().unwrap();
            store.found_not_encrypted(&[filed.doc_id]).unwrap();
            let at = Location { mailbox: sent, uid: 1, flags: Flags::default(), modseq: None };
            let copy = store.ingest_known(&at, b"as filed", &parsed, source, Arrival::Existing).unwrap();
            assert_eq!(copy.doc_id, filed.doc_id);
            assert_eq!(store.encrypted_messages().unwrap().len(), expected);
            assert!(!store.is_to_be_looked_at(copy.doc_id).unwrap());
        }
    }

    /// Finding out that a message is not encrypted changes nothing else.
    #[test]
    fn a_message_found_not_encrypted_is_only_known_to_be_so() {
        let (store, _dir, id) = store_with_a_message();
        store.mark_indexed(&[id]).unwrap();
        store.found_not_encrypted(&[]).unwrap();
        store.found_not_encrypted(&[id, id + 100]).unwrap();
        assert!(store.messages_to_look_at().unwrap().is_empty() && store.encrypted_messages().unwrap().is_empty());
        assert!(store.stale_entries().unwrap().is_empty() && store.unindexed(10).unwrap().is_empty());
    }

    #[test]
    fn a_relisted_message_shows_its_new_content_and_waits_for_the_index() {
        let (store, _dir, id) = store_with_a_message();
        store.set_setting("search-encrypted-mail", "1").unwrap();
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
        assert!(store.relist_message(id, &opened, TextSource::Inside).unwrap());
        let summary = store.summaries(&[id]).unwrap().remove(0);
        assert_eq!(summary.subject, "Offer for the studio");
        assert_eq!(summary.preview, "The offer is 4,200 euros.");
        assert!(summary.has_attachments);
        assert_eq!(store.unindexed(10).unwrap(), vec![id]);

        // The same again changes nothing and queues nothing.
        store.mark_indexed(&[id]).unwrap();
        assert!(!store.relist_message(id, &opened, TextSource::Inside).unwrap());
        assert!(store.unindexed(10).unwrap().is_empty());

        // And back.
        let closed = ParsedMessage {
            message_id: "a@example.com".into(),
            subject: "...".into(),
            preview: "Encrypted message".into(),
            ..Default::default()
        };
        assert!(store.relist_message(id, &closed, TextSource::Outside).unwrap());
        let summary = store.summaries(&[id]).unwrap().remove(0);
        assert_eq!(
            (summary.subject.as_str(), summary.preview.as_str(), summary.has_attachments),
            ("...", "Encrypted message", false)
        );
        assert!(
            !store.relist_message(id + 100, &closed, TextSource::Outside).unwrap(),
            "an unknown message is ignored"
        );
    }

    #[test]
    fn a_relisted_message_leaves_the_systems_search_before_it_waits_again() {
        let (store, _dir, id) = store_with_a_message();
        store.set_setting("search-encrypted-mail", "1").unwrap();
        store.mark_system_search_listed(&[id]).unwrap();
        let opened = ParsedMessage {
            message_id: "a@example.com".into(),
            subject: "Offer for the studio".into(),
            preview: "The offer is 4,200 euros.".into(),
            ..Default::default()
        };
        assert!(store.relist_message(id, &opened, TextSource::Inside).unwrap());
        assert_eq!(store.system_search_removed(10).unwrap(), vec![id]);
        assert!(store.system_search_waiting(10).unwrap().is_empty(), "the old entry goes first");
        // A batch read before the change is reported only now: the message
        // does not count as listed.
        store.mark_system_search_listed(&[id]).unwrap();
        store.forget_system_search_removed(&[id]).unwrap();
        assert_eq!(store.system_search_waiting(10).unwrap(), vec![id]);

        // The same again changes nothing and queues nothing.
        store.mark_system_search_listed(&[id]).unwrap();
        assert!(!store.relist_message(id, &opened, TextSource::Inside).unwrap());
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
