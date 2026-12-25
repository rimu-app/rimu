//! The queue of attachments text is to be recognized in, and the text found.
//!
//! An attachment that may be a scan has a row in the table `scan`: added when
//! its message is indexed ([`Store::queue_scans`]) or, for older mail, by the
//! migration. [`Store::waiting_scan`] hands them out one at a time. The text
//! belongs to the file (`recognized_text`, by the hash of its bytes), so a
//! file attached to several messages is read once.
//!
//! A file is marked as started before the recognizer gets it
//! ([`Store::start_scan`]). If the app ends during the recognition the mark
//! stays: the file then waits behind all others, and after
//! [`MAX_ATTEMPTS`] such ends or failures it is given up.
//!
//! The rows are tied to the message's attachment rows. When the message is
//! deleted, or an encrypted message may no longer be kept in readable form
//! ([`Store::relist_message`]), they go in the same transaction, and a file's
//! text goes with the last of them. An answer that arrives later finds no
//! row and is dropped.

use std::collections::HashSet;

use rimu_model::DocId;
use rusqlite::{params, OptionalExtension, Transaction};

use crate::blobs::ContentHash;
use crate::db::Store;
use crate::error::Result;

/// How often a file is handed to the recognizer without an answer before it
/// is given up.
pub const MAX_ATTEMPTS: u32 = 2;

/// The mailboxes whose mail is worth reading: SQL that is true for a scan
/// `s` whose message has a copy outside Trash and Spam.
const OUTSIDE_TRASH: &str = "EXISTS (SELECT 1 FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
                                     WHERE mm.message_id = s.message_id
                                       AND (b.role IS NULL OR b.role NOT IN ('trash', 'junk')))";

/// An attachment to put into the queue.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct QueuedScan {
    /// Its position among the message's attachments.
    pub ord: usize,
    /// Whether it is a PDF of which nobody has seen yet whether it has text
    /// of its own.
    pub check_text: bool,
}

/// An attachment whose turn it is.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WaitingScan {
    /// The message.
    pub doc_id: DocId,
    /// Its position among the message's attachments.
    pub ord: usize,
    /// See [`QueuedScan::check_text`].
    pub check_text: bool,
    /// File name, if it has one.
    pub filename: Option<String>,
    /// Lower-cased MIME type.
    pub mime: String,
    /// Decoded size in bytes.
    pub size: u64,
    /// Whether the message may show it in its text: it is marked inline or
    /// has a `Content-ID`.
    pub inline: bool,
}

/// What [`Store::start_scan`] found out about a file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ScanStart {
    /// It is new, or its first attempt got no answer: hand it to the
    /// recognizer now. The attempt is counted.
    Started,
    /// It was read before; the message has its text now.
    Known,
    /// It had its attempts and is given up.
    GivenUp,
    /// The attachment is no longer there, or no longer waits.
    Gone,
}

/// Settle the attachments of a file and queue their messages for the index.
///
/// Inputs: the transaction and the file's row in `recognized_text`. The
/// messages are queued only when the file has text.
fn settle(tx: &Transaction<'_>, text_id: i64) -> Result<()> {
    tx.execute(
        "UPDATE message SET indexed = 0
         WHERE id IN (SELECT message_id FROM scan WHERE text_id = ?1 AND done = 0)
           AND (SELECT text <> '' FROM recognized_text WHERE id = ?1)",
        [text_id],
    )?;
    tx.execute("UPDATE scan SET done = 1 WHERE text_id = ?1 AND done = 0", [text_id])?;
    Ok(())
}

impl Store {
    /// Put attachments that may be scans into the queue.
    ///
    /// Input: per message, its attachments. One that was in the queue before
    /// stays as it is, settled or not; only the question whether a PDF has
    /// text is taken as answered when either side knows. An attachment the
    /// store does not list (its message was deleted meanwhile) is ignored.
    pub fn queue_scans(&self, messages: &[(DocId, Vec<QueuedScan>)]) -> Result<()> {
        if messages.iter().all(|(_, scans)| scans.is_empty()) {
            return Ok(());
        }
        self.write(|tx| {
            let mut insert = tx.prepare_cached(
                "INSERT INTO scan (message_id, ord, date, check_text)
                 SELECT a.message_id, a.ord, m.date, ?3
                 FROM attachment a JOIN message m ON m.id = a.message_id
                 WHERE a.message_id = ?1 AND a.ord = ?2
                 ON CONFLICT (message_id, ord) DO UPDATE SET
                     date = excluded.date, check_text = min(check_text, excluded.check_text)",
            )?;
            for (doc_id, scans) in messages {
                for scan in scans {
                    insert.execute(params![*doc_id as i64, scan.ord as i64, scan.check_text])?;
                }
            }
            Ok(())
        })
    }

    /// The attachment whose turn it is, without taking it off the queue.
    ///
    /// Behavior: the newest mail comes first; what was handed to the
    /// recognizer before without an answer comes after everything else. Mail
    /// only in Trash or Spam waits until it is moved out, and mail whose file
    /// is missing or damaged until it can be read (see `unreadable_files`).
    /// Inputs: messages to pass over, and whether to include PDFs that must
    /// be checked for text first. Returns `None` when nothing is left.
    pub fn waiting_scan(&self, skip: &HashSet<DocId>, include_unchecked: bool) -> Result<Option<WaitingScan>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(&waiting_sql())?;
            let mut rows = stmt.query([include_unchecked])?;
            while let Some(row) = rows.next()? {
                let doc_id = row.get::<_, i64>(0)? as DocId;
                let hash = row.get_ref(7)?.as_blob().map_err(rusqlite::Error::from)?;
                if skip.contains(&doc_id) || self.is_file_unreadable(hash) {
                    continue;
                }
                return Ok(Some(WaitingScan {
                    doc_id,
                    ord: row.get::<_, i64>(1)? as usize,
                    check_text: row.get(2)?,
                    filename: row.get(3)?,
                    mime: row.get(4)?,
                    size: row.get::<_, i64>(5)? as u64,
                    inline: row.get(6)?,
                }));
            }
            Ok(None)
        })
    }

    /// How many attachments wait for the recognizer, leaving out mail that
    /// is only in Trash or Spam.
    pub fn waiting_scan_count(&self) -> Result<u64> {
        self.read(|conn| {
            let sql = format!("SELECT count(*) FROM scan s WHERE s.done = 0 AND {OUTSIDE_TRASH}");
            Ok(conn.prepare_cached(&sql)?.query_row([], |row| row.get::<_, i64>(0))? as u64)
        })
    }

    /// In how many conversations a picture shown inside messages occurs.
    ///
    /// Inputs: the picture's MIME type and size in bytes, by which equal
    /// ones are told (the file itself is not compared), and the number to
    /// stop counting at. Returns the number of conversations, at most
    /// `limit`.
    pub fn conversations_with_picture(&self, mime: &str, size: u64, limit: usize) -> Result<usize> {
        self.read(|conn| {
            let count: i64 = conn
                .prepare_cached(CONVERSATIONS_WITH_PICTURE)?
                .query_row(params![size as i64, mime, limit as i64], |row| row.get(0))?;
            Ok(count as usize)
        })
    }

    /// Take an attachment off the queue for good: it is no scan.
    ///
    /// Inputs: the message and the attachment's position.
    pub fn dismiss_scan(&self, doc_id: DocId, ord: usize) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE scan SET done = 1 WHERE message_id = ?1 AND ord = ?2",
                params![doc_id as i64, ord as i64],
            )?;
            Ok(())
        })
    }

    /// Note that a file is about to be handed to the recognizer, unless what
    /// is known of it makes that unnecessary.
    ///
    /// Inputs: the message, the attachment's position and the hash of the
    /// decoded file. The attempt is counted and on disk when this returns
    /// [`ScanStart::Started`]. A file read before is settled for this
    /// attachment too, and the message is queued for the index when it has
    /// text. The caller keeps indexing off meanwhile, so that a message
    /// being indexed without the text is not marked as indexed after this
    /// queued it. Returns what to do.
    pub fn start_scan(&self, doc_id: DocId, ord: usize, file: &ContentHash) -> Result<ScanStart> {
        self.write(|tx| {
            let id = params![doc_id as i64, ord as i64];
            let waits: Option<bool> = tx
                .query_row("SELECT done = 0 FROM scan WHERE message_id = ?1 AND ord = ?2", id, |row| row.get(0))
                .optional()?;
            if waits != Some(true) {
                return Ok(ScanStart::Gone);
            }
            tx.execute("INSERT OR IGNORE INTO recognized_text (hash) VALUES (?1)", [&file.0[..]])?;
            let (text_id, attempts, done): (i64, u32, bool) = tx.query_row(
                "SELECT id, attempts, done FROM recognized_text WHERE hash = ?1",
                [&file.0[..]],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )?;
            tx.execute(
                "UPDATE scan SET text_id = ?3 WHERE message_id = ?1 AND ord = ?2",
                params![doc_id as i64, ord as i64, text_id],
            )?;
            if done {
                settle(tx, text_id)?;
                return Ok(ScanStart::Known);
            }
            if attempts >= MAX_ATTEMPTS {
                tx.execute("UPDATE recognized_text SET done = 1 WHERE id = ?1", [text_id])?;
                settle(tx, text_id)?;
                return Ok(ScanStart::GivenUp);
            }
            tx.execute("UPDATE recognized_text SET attempts = attempts + 1 WHERE id = ?1", [text_id])?;
            tx.execute("UPDATE scan SET started = 1 WHERE message_id = ?1 AND ord = ?2", id)?;
            Ok(ScanStart::Started)
        })
    }

    /// Store what the recognizer found in a file.
    ///
    /// Inputs: the file's hash and its text, empty when there is none. Every
    /// attachment known to be this file is settled, and with a text their
    /// messages are queued for the index; the caller keeps indexing off
    /// meanwhile (see [`Store::start_scan`]). Returns false, with nothing
    /// stored, when no attachment is this file any more.
    pub fn finish_scan(&self, file: &ContentHash, text: &str) -> Result<bool> {
        self.write(|tx| {
            let text_id: Option<i64> = tx
                .query_row(
                    "UPDATE recognized_text SET done = 1, text = ?2 WHERE hash = ?1 AND done = 0 RETURNING id",
                    params![&file.0[..], text],
                    |row| row.get(0),
                )
                .optional()?;
            let Some(text_id) = text_id else { return Ok(false) };
            settle(tx, text_id)?;
            Ok(true)
        })
    }

    /// Note that the recognizer failed on a file.
    ///
    /// Input: the file's hash. The attempt stays counted: the file waits for
    /// another one behind everything else, or is given up when it had
    /// [`MAX_ATTEMPTS`]. Returns whether it was given up.
    pub fn fail_scan(&self, file: &ContentHash) -> Result<bool> {
        self.write(|tx| {
            let text_id: Option<i64> = tx
                .query_row(
                    "UPDATE recognized_text SET done = 1 WHERE hash = ?1 AND done = 0 AND attempts >= ?2 RETURNING id",
                    params![&file.0[..], MAX_ATTEMPTS],
                    |row| row.get(0),
                )
                .optional()?;
            let Some(text_id) = text_id else { return Ok(false) };
            settle(tx, text_id)?;
            Ok(true)
        })
    }

    /// Put a file back as if it had not been handed to the recognizer: the
    /// recognizer could not work just now, which says nothing about the file.
    ///
    /// Input: the file's hash.
    pub fn postpone_scan(&self, file: &ContentHash) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE recognized_text SET attempts = max(attempts - 1, 0) WHERE hash = ?1 AND done = 0",
                [&file.0[..]],
            )?;
            // With an attempt left over from before, it stays behind the others.
            tx.execute(
                "UPDATE scan SET started = 0
                 WHERE done = 0 AND text_id = (SELECT id FROM recognized_text WHERE hash = ?1 AND attempts = 0)",
                [&file.0[..]],
            )?;
            Ok(())
        })
    }

    /// The text recognized in a message's attachments.
    ///
    /// Input: the message. Returns the position and the text of each
    /// attachment that has one, in order.
    pub fn recognized_texts(&self, doc_id: DocId) -> Result<Vec<(usize, String)>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT s.ord, r.text FROM scan s JOIN recognized_text r ON r.id = s.text_id
                 WHERE s.message_id = ?1 AND r.text <> '' ORDER BY s.ord",
            )?;
            let texts = stmt
                .query_map([doc_id as i64], |row| Ok((row.get::<_, i64>(0)? as usize, row.get(1)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(texts)
        })
    }
}

/// The statement of [`Store::waiting_scan`].
///
/// The parameter is whether to include PDFs still to be checked for text.
/// `CROSS JOIN` keeps SQLite to the order of the queue's index, so that the
/// first row is found without sorting the queue. Returns the SQL.
pub(crate) fn waiting_sql() -> String {
    format!(
        "SELECT s.message_id, s.ord, s.check_text, a.filename, a.mime, a.size,
                a.inline = 1 OR a.content_id IS NOT NULL, m.content_hash
         FROM scan s
         CROSS JOIN attachment a ON a.message_id = s.message_id AND a.ord = s.ord
         CROSS JOIN message m ON m.id = s.message_id
         WHERE s.done = 0 AND (?1 OR s.check_text = 0) AND {OUTSIDE_TRASH}
         ORDER BY s.started, s.date DESC, s.message_id DESC, s.ord"
    )
}

/// The statement of [`Store::conversations_with_picture`]. The parameters
/// are the size, the MIME type and the number to stop at.
pub(crate) const CONVERSATIONS_WITH_PICTURE: &str =
    "SELECT count(*) FROM (SELECT DISTINCT m.thread_id FROM attachment a JOIN message m ON m.id = a.message_id
                           WHERE a.size = ?1 AND a.mime = ?2 AND (a.inline = 1 OR a.content_id IS NOT NULL)
                           LIMIT ?3)";

#[cfg(test)]
mod tests {
    use rimu_model::{ParsedAttachment, ParsedMessage};

    use super::*;
    use crate::{AccountId, Flags, Location, MailboxId, MailboxRole, TextSource};

    /// A store with an account and an Inbox.
    struct Fixture {
        /// Keeps the store's directory alive.
        _dir: tempfile::TempDir,
        /// The store.
        store: Store,
        /// The account.
        account: AccountId,
        /// Its Inbox.
        inbox: MailboxId,
    }

    impl Fixture {
        /// An empty store.
        fn new() -> Self {
            let dir = tempfile::tempdir().unwrap();
            let store = Store::open(dir.path()).unwrap();
            let account = store.add_account("me@example.com", "Me").unwrap();
            let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
            Self { _dir: dir, store, account, inbox }
        }

        /// Store an indexed message with pictures, all in the queue.
        ///
        /// Inputs: its number, which is its UID and its date, the mailbox and
        /// how many pictures. Returns its id.
        fn message(&self, number: u32, mailbox: MailboxId, pictures: usize) -> DocId {
            let parsed = with_pictures(number, pictures);
            let location = Location { mailbox, uid: number, flags: Flags::default(), modseq: None };
            let raw = format!("Subject: {number}\r\n\r\nx");
            let id = self.store.ingest(&location, raw.as_bytes(), &parsed).unwrap().doc_id;
            self.store.mark_indexed(&[id]).unwrap();
            let scans = (0..pictures).map(|ord| QueuedScan { ord, check_text: false }).collect();
            self.store.queue_scans(&[(id, scans)]).unwrap();
            id
        }

        /// The message and position whose turn it is.
        fn next(&self) -> Option<(DocId, usize)> {
            self.store.waiting_scan(&HashSet::new(), true).unwrap().map(|scan| (scan.doc_id, scan.ord))
        }

        /// How many rows a table has.
        fn count(&self, table: &str) -> i64 {
            let sql = format!("SELECT count(*) FROM {table}");
            self.store.read(|conn| Ok(conn.query_row(&sql, [], |row| row.get(0))?)).unwrap()
        }
    }

    /// A parsed message. Inputs: its number and how many pictures it has.
    fn with_pictures(number: u32, pictures: usize) -> ParsedMessage {
        let picture = ParsedAttachment {
            filename: Some("scan.png".into()),
            mime: "image/png".into(),
            size: 50_000,
            ..Default::default()
        };
        ParsedMessage {
            message_id: format!("{number}@x"),
            date: Some(i64::from(number)),
            attachments: vec![picture; pictures],
            ..Default::default()
        }
    }

    /// The hash of a made-up file.
    fn file(name: &str) -> ContentHash {
        ContentHash::of(name.as_bytes())
    }

    #[test]
    fn the_newest_mail_outside_trash_comes_first() {
        let f = Fixture::new();
        let trash = f.store.upsert_mailbox(f.account, "Trash", Some(MailboxRole::Trash)).unwrap();
        let old = f.message(1, f.inbox, 1);
        let new = f.message(5, f.inbox, 2);
        let thrown_away = f.message(9, trash, 1);
        assert_eq!(f.store.waiting_scan_count().unwrap(), 3);
        for expected in [(new, 0), (new, 1), (old, 0)] {
            assert_eq!(f.next(), Some(expected));
            f.store.dismiss_scan(expected.0, expected.1).unwrap();
        }
        assert_eq!((f.next(), f.store.waiting_scan_count().unwrap()), (None, 0));
        // Restored from Trash, it waits.
        let copy = Location { mailbox: f.inbox, uid: 90, flags: Flags::default(), modseq: None };
        f.store.link_copy(&copy, thrown_away).unwrap();
        assert_eq!((f.next(), f.store.waiting_scan_count().unwrap()), (Some((thrown_away, 0)), 1));
    }

    #[test]
    fn a_message_or_a_kind_can_be_passed_over() {
        let f = Fixture::new();
        let old = f.message(1, f.inbox, 1);
        let new = f.message(2, f.inbox, 0);
        assert_eq!(f.store.waiting_scan(&HashSet::from([old]), true).unwrap(), None);
        let parsed = with_pictures(3, 1);
        let location = Location { mailbox: f.inbox, uid: 3, flags: Flags::default(), modseq: None };
        let unchecked = f.store.ingest(&location, b"Subject: 3\r\n\r\nx", &parsed).unwrap().doc_id;
        let queue = |check_text| {
            // An attachment that does not exist is ignored.
            let scans = vec![QueuedScan { ord: 0, check_text }, QueuedScan { ord: 7, check_text }];
            f.store.queue_scans(&[(unchecked, scans), (new + 100, vec![QueuedScan { ord: 0, check_text }])]).unwrap();
        };
        queue(true);
        assert_eq!(f.next(), Some((unchecked, 0)));
        assert_eq!(f.store.waiting_scan(&HashSet::new(), false).unwrap().unwrap().doc_id, old);
        queue(false);
        queue(true);
        assert_eq!(f.store.waiting_scan(&HashSet::new(), false).unwrap().unwrap().doc_id, unchecked);
    }

    #[test]
    fn a_file_is_read_once_for_all_its_messages() {
        let f = Fixture::new();
        let (first, second) = (f.message(1, f.inbox, 1), f.message(2, f.inbox, 1));
        assert_eq!(f.store.start_scan(second, 0, &file("a")).unwrap(), ScanStart::Started);
        assert!(f.store.unindexed(10).unwrap().is_empty());
        assert!(f.store.finish_scan(&file("a"), "zebra").unwrap());
        assert_eq!(f.store.unindexed(10).unwrap(), vec![second]);
        assert_eq!(f.store.start_scan(first, 0, &file("a")).unwrap(), ScanStart::Known);
        assert_eq!(f.store.unindexed(10).unwrap(), vec![second, first]);
        assert_eq!(f.store.recognized_texts(first).unwrap(), vec![(0, "zebra".to_string())]);
        assert_eq!(f.next(), None);
        // Indexing them again does not put them back into the queue.
        f.store.queue_scans(&[(first, vec![QueuedScan { ord: 0, check_text: false }])]).unwrap();
        assert_eq!(f.next(), None);
        assert_eq!(f.store.start_scan(first, 0, &file("a")).unwrap(), ScanStart::Gone);
        assert!(!f.store.finish_scan(&file("a"), "other").unwrap(), "settled once");
    }

    #[test]
    fn a_file_without_text_is_settled_without_indexing() {
        let f = Fixture::new();
        let id = f.message(1, f.inbox, 1);
        f.store.start_scan(id, 0, &file("a")).unwrap();
        assert!(f.store.finish_scan(&file("a"), "").unwrap());
        assert_eq!(f.next(), None);
        assert!(f.store.unindexed(10).unwrap().is_empty());
        assert!(f.store.recognized_texts(id).unwrap().is_empty());
    }

    #[test]
    fn a_started_file_goes_last_and_is_given_up_after_its_attempts() {
        let f = Fixture::new();
        let (old, new) = (f.message(1, f.inbox, 1), f.message(2, f.inbox, 1));
        assert_eq!(f.store.start_scan(new, 0, &file("bad")).unwrap(), ScanStart::Started);
        // The app ended here: no answer.
        assert_eq!(f.next(), Some((old, 0)));
        f.store.dismiss_scan(old, 0).unwrap();
        assert_eq!(f.next(), Some((new, 0)));
        assert_eq!(f.store.start_scan(new, 0, &file("bad")).unwrap(), ScanStart::Started);
        // And again.
        assert_eq!(f.store.start_scan(new, 0, &file("bad")).unwrap(), ScanStart::GivenUp);
        assert_eq!(f.next(), None);
        // Nor is it tried for another message.
        let other = f.message(3, f.inbox, 1);
        assert_eq!(f.store.start_scan(other, 0, &file("bad")).unwrap(), ScanStart::Known);
        assert!(f.store.unindexed(10).unwrap().is_empty());
    }

    #[test]
    fn failures_count_and_postponing_does_not() {
        let f = Fixture::new();
        let (old, new) = (f.message(1, f.inbox, 1), f.message(2, f.inbox, 1));
        for _ in 0..5 {
            assert_eq!(f.store.start_scan(new, 0, &file("a")).unwrap(), ScanStart::Started);
            f.store.postpone_scan(&file("a")).unwrap();
            assert_eq!(f.next(), Some((new, 0)), "as if it had not been tried");
        }
        f.store.start_scan(new, 0, &file("a")).unwrap();
        assert!(!f.store.fail_scan(&file("a")).unwrap());
        assert_eq!(f.next(), Some((old, 0)));
        f.store.start_scan(new, 0, &file("a")).unwrap();
        f.store.postpone_scan(&file("a")).unwrap();
        assert_eq!(f.next(), Some((old, 0)), "it failed once before");
        f.store.start_scan(new, 0, &file("a")).unwrap();
        assert!(f.store.fail_scan(&file("a")).unwrap());
        f.store.dismiss_scan(old, 0).unwrap();
        assert_eq!(f.next(), None);
    }

    #[test]
    fn a_text_goes_with_the_last_message_that_has_the_file() {
        let f = Fixture::new();
        let (first, second) = (f.message(1, f.inbox, 1), f.message(2, f.inbox, 1));
        f.store.start_scan(first, 0, &file("a")).unwrap();
        f.store.finish_scan(&file("a"), "zebra").unwrap();
        f.store.start_scan(second, 0, &file("a")).unwrap();
        f.store.remove_copy(f.inbox, 1).unwrap();
        f.store.purge_orphans(f.account).unwrap();
        assert_eq!((f.count("scan"), f.count("recognized_text")), (1, 1));
        assert_eq!(f.store.recognized_texts(second).unwrap().len(), 1);
        f.store.remove_account(f.account).unwrap();
        assert_eq!((f.count("scan"), f.count("recognized_text")), (0, 0));
    }

    #[test]
    fn an_answer_for_a_deleted_message_is_dropped() {
        let f = Fixture::new();
        let id = f.message(1, f.inbox, 1);
        f.store.start_scan(id, 0, &file("a")).unwrap();
        f.store.remove_copy(f.inbox, 1).unwrap();
        f.store.purge_orphans(f.account).unwrap();
        assert!(!f.store.finish_scan(&file("a"), "zebra").unwrap());
        assert!(!f.store.fail_scan(&file("a")).unwrap());
        f.store.postpone_scan(&file("a")).unwrap();
        assert_eq!(f.store.start_scan(id, 0, &file("a")).unwrap(), ScanStart::Gone);
        assert_eq!(f.count("recognized_text"), 0);
    }

    /// An encrypted message that may no longer be kept in readable form
    /// loses its attachment rows, and the text with them.
    #[test]
    fn a_relisted_message_loses_its_recognized_text() {
        let f = Fixture::new();
        let id = f.message(1, f.inbox, 1);
        f.store.start_scan(id, 0, &file("a")).unwrap();
        f.store.finish_scan(&file("a"), "zebra").unwrap();
        assert!(f.store.relist_message(id, &with_pictures(1, 0), TextSource::Plain).unwrap());
        assert_eq!((f.count("scan"), f.count("recognized_text")), (0, 0));
    }

    #[test]
    fn repeated_inline_pictures_are_counted_by_conversation() {
        let f = Fixture::new();
        for number in 1..=5u32 {
            let mut parsed = with_pictures(number, 1);
            parsed.attachments[0].inline = true;
            // The last two answer the third.
            parsed.references = if number > 3 { vec!["3@x".into()] } else { Vec::new() };
            let location = Location { mailbox: f.inbox, uid: number, flags: Flags::default(), modseq: None };
            f.store.ingest(&location, format!("Subject: {number}\r\n\r\nx").as_bytes(), &parsed).unwrap();
        }
        f.message(9, f.inbox, 1);
        assert_eq!(f.store.conversations_with_picture("image/png", 50_000, 10).unwrap(), 3);
        assert_eq!(f.store.conversations_with_picture("image/png", 50_000, 2).unwrap(), 2);
        assert_eq!(f.store.conversations_with_picture("image/png", 50_001, 10).unwrap(), 0);
        assert_eq!(f.store.conversations_with_picture("image/jpeg", 50_000, 10).unwrap(), 0);
    }
}
