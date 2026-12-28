//! Correcting rows whose text was stored garbled.
//!
//! Mail in the charsets of Chinese, Japanese and Korean was once read as
//! UTF-8, so its row holds a garbled subject, sender's name, preview or file
//! name. Migration 51 lists the messages that may be meant in the table
//! `garbled_text`; the core reads each one again and hands its parsed form
//! here. Migration 56 puts mail listed with a `winmail.dat` on the same list:
//! its row names that file instead of the ones inside it. Migration 86 adds
//! mail whose preview may show HTML tags. Nothing is added to the table
//! later, so the work ends.

use rimu_model::{DocId, ParsedMessage};
use rusqlite::{params, Connection, OptionalExtension, Transaction};

use crate::db::Store;
use crate::encrypted_mail::{content_differs, write_content};
use crate::error::Result;
use crate::withheld::TextSource;

/// The sender's name in a message's row.
///
/// Inputs: a connection and the row id. Returns the name, itself `None` for
/// a sender without one, or `None` for an unknown message.
fn stored_name(conn: &Connection, id: i64) -> Result<Option<Option<String>>> {
    Ok(conn.query_row("SELECT from_name FROM message WHERE id = ?1", [id], |row| row.get(0)).optional()?)
}

/// The name of a message's first `From` address, as a row holds it.
fn sender_name(parsed: &ParsedMessage) -> Option<&str> {
    parsed.from.first().and_then(|sender| sender.name.as_deref())
}

/// Correct the garbled names the address book has for a message's people.
///
/// Inputs: the write transaction, the message's row id, its parsed form and
/// the sender's name its row had before. The people are those of `From`,
/// `To`, `Cc` and `Bcc`. A name is replaced when it is the sender's old one
/// or holds a character only garbled text has (U+FFFD or ESC); any other
/// name, which another message may have given, stays. No counts and no
/// dates change.
fn correct_address_names(
    tx: &Transaction<'_>,
    id: i64,
    parsed: &ParsedMessage,
    old_sender_name: Option<&str>,
) -> Result<()> {
    let mut update = tx.prepare_cached(
        "UPDATE address SET name = ?3
         WHERE account_id = (SELECT account_id FROM message WHERE id = ?1) AND mailbox = ?2
           AND (name = ?4 OR instr(name, char(65533)) > 0 OR instr(name, char(27)) > 0)",
    )?;
    for (person, old_name) in parsed
        .from
        .iter()
        .map(|person| (person, old_sender_name))
        .chain(parsed.to.iter().chain(&parsed.cc).chain(&parsed.bcc).map(|person| (person, None)))
    {
        let (Some(name), Some(email)) = (&person.name, &person.email) else { continue };
        update.execute(params![id, rimu_model::mailbox_key(email), name, old_name])?;
    }
    Ok(())
}

impl Store {
    /// Messages whose stored row may be garbled, or name a `winmail.dat`
    /// instead of the files in it, and was not checked yet.
    ///
    /// Input: the most ids wanted. Returns them newest id first; none when
    /// the work is done.
    pub fn garbled_messages(&self, limit: usize) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let mut stmt =
                conn.prepare_cached("SELECT message_id FROM garbled_text ORDER BY message_id DESC LIMIT ?1")?;
            let ids = stmt
                .query_map([limit as i64], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(ids)
        })
    }

    /// Whether a message's row says something else than its parsed form.
    ///
    /// Inputs: the message and its parsed form as it is read now. The
    /// subject, the sender's name, the preview, whether it has an HTML body
    /// and its attachments are compared. Returns false for an unknown
    /// message.
    pub fn text_differs(&self, doc_id: DocId, parsed: &ParsedMessage) -> Result<bool> {
        let id = doc_id as i64;
        self.read(|conn| {
            let Some(name) = stored_name(conn, id)? else { return Ok(false) };
            Ok(name.as_deref() != sender_name(parsed) || content_differs(conn, id, parsed)?)
        })
    }

    /// Correct the row of a message whose stored text is garbled, and take
    /// it off the list of messages to check, in one transaction.
    ///
    /// Inputs: the message, its parsed form as it is read now and where that
    /// is from. The columns [`Store::text_differs`] compares are replaced and the message
    /// is queued for the keyword index and the system's search again; the
    /// garbled names of its people in the address book are corrected. The
    /// sender's address, the date, the thread, the copies and their flags
    /// stay. Returns whether the row said something else before; when it did
    /// not, the message only leaves the list.
    pub fn repair_garbled(&self, doc_id: DocId, parsed: &ParsedMessage, source: TextSource) -> Result<bool> {
        let id = doc_id as i64;
        self.write(|tx| {
            tx.execute("DELETE FROM garbled_text WHERE message_id = ?1", [id])?;
            let Some(old_name) = stored_name(tx, id)? else { return Ok(false) };
            let name = sender_name(parsed);
            if old_name.as_deref() == name && !content_differs(tx, id, parsed)? {
                return Ok(false);
            }
            write_content(tx, id, parsed, source)?;
            tx.execute("UPDATE message SET from_name = ?2 WHERE id = ?1", params![id, name])?;
            let replaced = old_name.as_deref().filter(|old| Some(*old) != name);
            correct_address_names(tx, id, parsed, replaced)?;
            Ok(true)
        })
    }

    /// Take messages off the list of messages to check, unchanged.
    ///
    /// Input: the messages; one that is not on the list is ignored.
    pub fn forget_garbled(&self, ids: &[DocId]) -> Result<()> {
        if ids.is_empty() {
            return Ok(());
        }
        self.write(|tx| {
            let mut delete = tx.prepare_cached("DELETE FROM garbled_text WHERE message_id = ?1")?;
            for id in ids {
                delete.execute([*id as i64])?;
            }
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use rimu_model::{Address, ParsedAttachment, ParsedMessage};

    use super::*;
    use crate::{Flags, Location, MailboxRole};

    /// A person with a name and an address.
    fn person(name: &str, email: &str) -> Address {
        Address { name: Some(name.into()), email: Some(email.into()) }
    }

    /// A parsed message. Inputs: its sender's name, subject and file name.
    fn parsed(name: &str, subject: &str, file: &str) -> ParsedMessage {
        ParsedMessage {
            message_id: "a@example.com".into(),
            date: Some(1_700_000_000),
            subject: subject.into(),
            from: vec![person(name, "Wang@example.com")],
            preview: "Hello".into(),
            attachments: vec![ParsedAttachment {
                filename: Some(file.into()),
                mime: "text/plain".into(),
                size: 4,
                ..Default::default()
            }],
            ..Default::default()
        }
    }

    /// A store with one message stored garbled and handed to both indexes.
    ///
    /// Returns the store, its temporary directory (which must live as long)
    /// and the message.
    fn store_with(garbled: &ParsedMessage) -> (Store, tempfile::TempDir, DocId) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let mailbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let location = Location { mailbox, uid: 1, flags: Flags::SEEN, modseq: None };
        let id = store.ingest(&location, b"Subject: x\r\n\r\nx", garbled).unwrap().doc_id;
        store.mark_indexed(&[id]).unwrap();
        store.mark_system_search_listed(&[id]).unwrap();
        put_on_the_list(&store, id);
        (store, dir, id)
    }

    /// List a message as one to check, as the migration does.
    fn put_on_the_list(store: &Store, id: DocId) {
        store
            .write(|tx| {
                tx.execute("INSERT INTO garbled_text (message_id) VALUES (?1)", [id as i64])?;
                Ok(())
            })
            .unwrap();
    }

    #[test]
    fn a_garbled_row_is_corrected_and_queued_once() {
        let (store, _dir, id) = store_with(&parsed("\u{FFFD}\u{36C}", "\u{FFFD}\u{FFFD}", "\u{FFFD}.txt"));
        let right = parsed("王小明", "报价单", "报价单.txt");
        let before = store.summaries(&[id]).unwrap().remove(0);
        assert_eq!(store.garbled_messages(10).unwrap(), vec![id]);
        assert!(store.text_differs(id, &right).unwrap());
        assert!(store.repair_garbled(id, &right, TextSource::Plain).unwrap());

        let after = store.summaries(&[id]).unwrap().remove(0);
        assert_eq!((after.subject.as_str(), after.from_name.as_deref()), ("报价单", Some("王小明")));
        assert_eq!((after.date, after.thread, after.flags), (before.date, before.thread, before.flags));
        assert_eq!(after.from_email, before.from_email);
        assert_eq!(store.unindexed(10).unwrap(), vec![id]);
        assert_eq!(store.system_search_removed(10).unwrap(), vec![id]);
        assert_eq!(store.suggest_addresses("wang", 10, 0).unwrap()[0].name.as_deref(), Some("王小明"));
        assert!(store.garbled_messages(10).unwrap().is_empty());
        assert!(!store.text_differs(id, &right).unwrap());

        store.mark_indexed(&[id]).unwrap();
        assert!(!store.repair_garbled(id, &right, TextSource::Plain).unwrap());
        assert!(store.unindexed(10).unwrap().is_empty());
    }

    #[test]
    fn a_row_that_is_right_only_leaves_the_list() {
        let legitimate = parsed("Łukasz", "What \u{FFFD} means", "a.txt");
        let (store, _dir, id) = store_with(&legitimate);
        assert!(!store.repair_garbled(id, &legitimate, TextSource::Plain).unwrap());
        assert!(store.garbled_messages(10).unwrap().is_empty());
        assert!(store.unindexed(10).unwrap().is_empty());
        assert!(store.system_search_removed(10).unwrap().is_empty());
    }

    #[test]
    fn only_garbled_names_in_the_address_book_are_replaced() {
        let garbled = ParsedMessage {
            from: vec![person("Me", "me@example.com")],
            to: vec![person("\u{1b}$B;3ED\u{1b}(B", "yamada@example.com"), person("Anna", "anna@example.com")],
            ..parsed("", "\u{FFFD}", "a.txt")
        };
        let (store, _dir, id) = store_with(&garbled);
        let right = ParsedMessage {
            to: vec![person("山田", "yamada@example.com"), person("Anna Petrova", "anna@example.com")],
            subject: "見積書".into(),
            ..garbled
        };
        assert!(store.repair_garbled(id, &right, TextSource::Plain).unwrap());
        let name = |typed: &str| store.suggest_addresses(typed, 10, 0).unwrap().remove(0).name;
        assert_eq!(name("yamada").as_deref(), Some("山田"));
        assert_eq!(name("anna").as_deref(), Some("Anna"), "a name that is not garbled stays");
    }

    #[test]
    fn a_deleted_message_leaves_the_list() {
        let (store, _dir, id) = store_with(&parsed("a", "\u{FFFD}", "a.txt"));
        store.write(|tx| Ok(tx.execute("DELETE FROM message WHERE id = ?1", [id as i64])?)).unwrap();
        assert!(store.garbled_messages(10).unwrap().is_empty());
        assert!(!store.repair_garbled(id, &parsed("a", "b", "c"), TextSource::Plain).unwrap());
        assert!(!store.text_differs(id, &parsed("a", "b", "c")).unwrap());
        store.forget_garbled(&[id]).unwrap();
    }
}
