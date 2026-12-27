//! Putting right the rows of messages whose sender was stored from the
//! wrong header.
//!
//! For a short time (schema 40) mail wrapped in its S/MIME signature was
//! listed with the header fields found inside the signature, so a row
//! could name a sender, and carry a subject, that the message's own header
//! does not. The core finds such messages after an upgrade (it has to
//! parse them) and hands each one here with the fields as they are read
//! now.

use rimu_model::{DocId, ParsedMessage};
use rusqlite::{params, OptionalExtension};

use crate::addresses::record_addresses;
use crate::blobs::ContentHash;
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::types::AccountId;

impl Store {
    /// Read the start of a stored message's raw bytes.
    ///
    /// Inputs: the message and the most bytes wanted. Cheaper than
    /// [`Store::raw_message`] for a pass that looks at every message's
    /// header: the rest of the file is not decompressed. Returns the first
    /// `limit` bytes (the whole message when it is shorter), or
    /// [`StoreError::NotFound`] for an unknown message.
    pub fn raw_message_head(&self, doc_id: DocId, limit: usize) -> Result<Vec<u8>> {
        let hash: Vec<u8> = self.read(|conn| {
            conn.query_row("SELECT content_hash FROM message WHERE id = ?1", [doc_id as i64], |row| row.get(0))
                .optional()?
                .ok_or(StoreError::NotFound("message"))
        })?;
        self.blobs.get_head(&ContentHash::from_slice(&hash)?, limit)
    }

    /// Replace who a message's row says it is from, and its subject, and
    /// queue the message for the keyword index and the system's search
    /// again.
    ///
    /// Inputs: the message and its parsed form as it is read now. The
    /// sender's name and address (the first `From` address) and the subject
    /// are replaced; the preview, the attachments, the date and the thread
    /// stay. When the address changes, the address book forgets one mail
    /// received from the old address (an address left with nothing sent or
    /// received is dropped) and counts the message as ingest would have.
    /// An unknown message is ignored. Returns whether the row said
    /// something else before; when it did not, nothing is written or
    /// queued, so calling this again is harmless.
    pub fn relist_sender(&self, doc_id: DocId, parsed: &ParsedMessage) -> Result<bool> {
        let id = doc_id as i64;
        let sender = parsed.from.first();
        let name = sender.and_then(|address| address.name.clone());
        let email = sender.and_then(|address| address.email.clone());
        self.write(|tx| {
            let Some((account, subject, old_name, old_email)) = tx
                .query_row(
                    "SELECT account_id, subject, from_name, from_email FROM message WHERE id = ?1",
                    [id],
                    |row| {
                        Ok((
                            row.get::<_, i64>(0)?,
                            row.get::<_, String>(1)?,
                            row.get::<_, Option<String>>(2)?,
                            row.get::<_, Option<String>>(3)?,
                        ))
                    },
                )
                .optional()?
            else {
                return Ok(false);
            };
            if subject == parsed.subject && old_name == name && old_email == email {
                return Ok(false);
            }
            tx.execute(
                "UPDATE message SET subject = ?2, from_name = ?3, from_email = ?4, indexed = 0, system_search = 0
                 WHERE id = ?1",
                params![id, parsed.subject, name, email],
            )?;
            crate::stale_index::note_stale(tx, id)?;
            let lowered = |address: &Option<String>| address.as_deref().map(str::to_lowercase);
            if lowered(&old_email) != lowered(&email) {
                if let Some(old) = lowered(&old_email) {
                    tx.execute(
                        "UPDATE address SET received = received - 1
                         WHERE account_id = ?1 AND email = ?2 AND received > 0",
                        params![account, old],
                    )?;
                    tx.execute(
                        "DELETE FROM address WHERE account_id = ?1 AND email = ?2 AND received = 0 AND sent = 0",
                        params![account, old],
                    )?;
                }
                record_addresses(tx, AccountId(account), parsed)?;
            }
            Ok(true)
        })
    }
}

#[cfg(test)]
mod tests {
    use rimu_model::{Address, ParsedMessage};

    use crate::{Flags, Location, MailboxRole, Store};

    /// A parsed message from one sender.
    ///
    /// Inputs: the sender's name and address, and the subject. Returns the
    /// message, with nothing else filled in but its id and date.
    fn from(name: &str, email: &str, subject: &str) -> ParsedMessage {
        ParsedMessage {
            message_id: "a@example.com".into(),
            date: Some(1_700_000_000),
            subject: subject.into(),
            from: vec![Address { name: Some(name.into()), email: Some(email.into()) }],
            preview: "Pay the attached invoice today.".into(),
            ..Default::default()
        }
    }

    /// The addresses the address book suggests for a typed text.
    ///
    /// Inputs: the store and the text. Returns the suggested addresses.
    fn suggested(store: &Store, typed: &str) -> Vec<String> {
        store.suggest_addresses(typed, 10, 1_700_000_000).unwrap().into_iter().map(|s| s.email).collect()
    }

    #[test]
    fn a_relisted_sender_replaces_the_old_one_everywhere_the_store_keeps_it() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let mailbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let raw = b"From: Anna <anna@petrova.example>\r\nSubject: Outer\r\n\r\nx";
        let inner = from("Boss", "boss@bank.example", "Inner subject");
        let location = Location { mailbox, uid: 1, flags: Flags::default(), modseq: None };
        let id = store.ingest(&location, raw, &inner).unwrap().doc_id;
        // Another message really is from the bank's other address.
        let other = ParsedMessage { message_id: "b@example.com".into(), ..from("Desk", "desk@bank.example", "Hello") };
        let location = Location { mailbox, uid: 2, flags: Flags::default(), modseq: None };
        let kept = store.ingest(&location, b"From: Desk <desk@bank.example>\r\n\r\ny", &other).unwrap().doc_id;
        store.mark_indexed(&[id, kept]).unwrap();
        assert_eq!(suggested(&store, "boss"), vec!["boss@bank.example"]);

        let outer = from("Anna", "anna@petrova.example", "Outer");
        assert!(store.relist_sender(id, &outer).unwrap());
        let summary = store.summaries(&[id]).unwrap().remove(0);
        assert_eq!(summary.from_name.as_deref(), Some("Anna"));
        assert_eq!(summary.from_email.as_deref(), Some("anna@petrova.example"));
        assert_eq!(summary.subject, "Outer");
        assert_eq!(summary.preview, "Pay the attached invoice today.");
        assert_eq!(store.unindexed(10).unwrap(), vec![id]);
        assert!(suggested(&store, "boss").is_empty());
        assert_eq!(suggested(&store, "anna"), vec!["anna@petrova.example"]);
        assert_eq!(suggested(&store, "desk"), vec!["desk@bank.example"]);

        // The same again changes nothing and queues nothing.
        store.mark_indexed(&[id]).unwrap();
        assert!(!store.relist_sender(id, &outer).unwrap());
        assert!(!store.relist_sender(kept, &other).unwrap());
        assert!(store.unindexed(10).unwrap().is_empty());
        assert_eq!(suggested(&store, "anna"), vec!["anna@petrova.example"]);
        assert!(!store.relist_sender(id + 100, &outer).unwrap(), "an unknown message is ignored");
    }

    #[test]
    fn the_start_of_a_stored_message_can_be_read() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let mailbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let raw = b"From: Anna <anna@petrova.example>\r\nSubject: Outer\r\n\r\nx";
        let location = Location { mailbox, uid: 1, flags: Flags::default(), modseq: None };
        let id = store.ingest(&location, raw, &from("Anna", "anna@petrova.example", "Outer")).unwrap().doc_id;
        assert_eq!(store.raw_message_head(id, 10).unwrap(), b"From: Anna");
        assert_eq!(store.raw_message_head(id, 1 << 16).unwrap(), raw);
        assert!(store.raw_message_head(id + 100, 10).is_err());
    }
}
