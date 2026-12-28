//! Read paths: message lists, raw bodies, document sets and the index queue.

use std::collections::HashMap;

use rimu_model::{DocId, DocSet};
use rusqlite::{params, Connection, OptionalExtension, Row};

use crate::blobs::ContentHash;
use crate::db::Store;
use crate::deletions::being_deleted;
use crate::error::{Result, StoreError};
use crate::sent_marks::{with_marks, SentMark};
use crate::snooze::{snoozed_inbox_copy, NOT_SNOOZED_INBOX_COPY};
use crate::types::{AccountId, Flags, MailboxId, MailboxRole, MessageSummary, ThreadId};
use crate::withheld::{shown_has_attachments, shown_preview, shown_subject};

/// A server copy of a message in another mailbox, as [`copy_elsewhere_in`] finds it.
pub(crate) struct OtherCopy {
    /// Its mailbox.
    pub(crate) mailbox: MailboxId,
    /// The mailbox's name as the server lists it.
    pub(crate) name: String,
    /// The copy's UID.
    pub(crate) uid: u32,
    /// The UIDVALIDITY stored for the mailbox, which the UID belongs to.
    pub(crate) uidvalidity: Option<u32>,
}

/// [`Store::copy_elsewhere`] on a given connection, with the mailbox's name
/// and stored UIDVALIDITY read in the same statement.
///
/// Inputs: the connection (or transaction), the message and the mailbox to
/// leave out. Returns the copy, All Mail first, or `None`.
pub(crate) fn copy_elsewhere_in(conn: &Connection, doc_id: DocId, not_in: MailboxId) -> Result<Option<OtherCopy>> {
    Ok(conn
        .query_row(
            "SELECT mm.mailbox_id, b.name, mm.uid, b.uidvalidity FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
             WHERE mm.message_id = ?1 AND mm.uid > 0 AND mm.mailbox_id != ?2
             ORDER BY b.role IS 'all' DESC, mm.mailbox_id LIMIT 1",
            params![doc_id as i64, not_in.0],
            |row| Ok(OtherCopy { mailbox: MailboxId(row.get(0)?), name: row.get(1)?, uid: row.get(2)?, uidvalidity: row.get(3)? }),
        )
        .optional()?)
}

/// The messages with a mark (`?1`, as a flag), on a copy or kept with the
/// message itself.
pub(crate) const MARKED_DOCS: &str = "SELECT message_id FROM mailbox_message WHERE flags & ?1 = ?1
     UNION ALL SELECT id FROM message WHERE sent_marks != 0 AND sent_marks & ?1 = ?1";

/// The messages with a copy that are shown with attachments (`?1` is 1).
const DOCS_WITH_ATTACHMENTS: &str = concat!(
    "SELECT m.id FROM message m WHERE ",
    shown_has_attachments!("m"),
    " = ?1 AND EXISTS (SELECT 1 FROM mailbox_message mm WHERE mm.message_id = m.id)"
);

/// Message columns selected for a [`MessageSummary`]; the flags column is
/// appended by each query. What must not be shown is left out
/// ([`withheld!`]).
pub(crate) const SUMMARY_COLUMNS: &str = concat!(
    "m.id, m.thread_id, m.date, ",
    shown_subject!("m"),
    ", m.from_name, m.from_email, ",
    shown_preview!("m"),
    ", ",
    shown_has_attachments!("m")
);

/// SQL for the flags of any one copy of the message `m`.
const ANY_COPY_FLAGS: &str =
    "coalesce((SELECT mm.flags FROM mailbox_message mm WHERE mm.message_id = m.id LIMIT 1), 0)";

impl Store {
    /// Read the raw bytes of a message.
    ///
    /// Input: the message id. Returns the bytes, [`StoreError::NotFound`] for
    /// an unknown id, or an I/O error if the file is missing.
    pub fn raw_message(&self, doc_id: DocId) -> Result<Vec<u8>> {
        let hash: Vec<u8> = self.read(|conn| {
            conn.query_row("SELECT content_hash FROM message WHERE id = ?1", [doc_id as i64], |row| row.get(0))
                .optional()?
                .ok_or(StoreError::NotFound("message"))
        })?;
        self.blobs.get(&ContentHash::from_slice(&hash)?)
    }

    /// The account a message belongs to.
    ///
    /// Input: the message id. Returns the account id or
    /// [`StoreError::NotFound`].
    pub fn message_account(&self, doc_id: DocId) -> Result<AccountId> {
        self.read(|conn| {
            conn.query_row("SELECT account_id FROM message WHERE id = ?1", [doc_id as i64], |row| row.get(0))
                .optional()?
                .map(AccountId)
                .ok_or(StoreError::NotFound("message"))
        })
    }

    /// One window of a mailbox's message list, newest first.
    ///
    /// Inputs: the mailbox, the number of rows to skip and the number to
    /// return. Returns the summaries with the flags of the copy in that
    /// mailbox, and the marks of the message as a whole (`with_marks`).
    pub fn list_mailbox(&self, mailbox: MailboxId, offset: usize, limit: usize) -> Result<Vec<MessageSummary>> {
        self.read(|conn| {
            let sql = format!(
                "SELECT {SUMMARY_COLUMNS}, {flags}
                 FROM mailbox_message mm JOIN message m ON m.id = mm.message_id
                 WHERE mm.mailbox_id = ?1
                 ORDER BY mm.date DESC, mm.uid DESC
                 LIMIT ?2 OFFSET ?3",
                flags = with_marks("mm.flags"),
            );
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt
                .query_map(params![mailbox.0, limit as i64, offset as i64], summary_from_row)?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// The messages of a conversation, oldest first.
    ///
    /// Inputs: the thread id, the message the conversation was opened on, if
    /// any, and the mailbox it was opened from, if known. Messages that were
    /// thrown away or never sent are left
    /// out: those whose every copy is in Trash or Junk, and drafts (other
    /// mail programs save each version of a draft as a message of its own
    /// and move the old ones to Trash, which would otherwise show as a row
    /// of identical replies; see `hidden_from_threads`). A conversation
    /// opened from Trash, Junk or Drafts also includes the messages with a
    /// copy in that mailbox, so it shows what was clicked and its neighbours
    /// there. One opened from any other mailbox does not, also when its
    /// messages have a second copy in Trash or were moved there since; only
    /// when it was opened on a draft, which All Mail lists too on Gmail, are
    /// the drafts beside that one shown. Without a mailbox (a search hit
    /// whose move waits for the server) the ones the opened message is in
    /// count as that. Returns one summary per unique message, with the flags
    /// of any one of its copies and the marks of the message as a whole.
    pub fn thread_messages(
        &self,
        thread: ThreadId,
        opened: Option<DocId>,
        opened_from: Option<MailboxId>,
    ) -> Result<Vec<MessageSummary>> {
        self.read(|conn| {
            let sql = format!(
                "SELECT {SUMMARY_COLUMNS}, {flags}
                 FROM message m
                 WHERE m.thread_id = ?1
                   AND (NOT ({hidden})
                        OR EXISTS (SELECT 1 FROM mailbox_message a
                                   JOIN mailbox ab ON ab.id = a.mailbox_id
                                   WHERE a.message_id = m.id AND ab.role IN ('trash', 'junk', 'drafts')
                                     AND (a.mailbox_id = ?3
                                          OR ((?3 IS NULL OR ab.role = 'drafts')
                                              AND EXISTS (SELECT 1 FROM mailbox_message o
                                                          WHERE o.mailbox_id = a.mailbox_id AND o.message_id = ?2)))))
                 ORDER BY m.date, m.id",
                flags = with_marks(ANY_COPY_FLAGS),
                hidden = hidden_from_threads("m"),
            );
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt
                .query_map(params![thread.0, opened.map(|id| id as i64), opened_from.map(|m| m.0)], summary_from_row)?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Summaries for specific messages, in the order given.
    ///
    /// Input: message ids, typically search hits. Unknown ids are skipped.
    /// Returns the summaries with the flags of any one copy and the marks of
    /// the message as a whole.
    pub fn summaries(&self, ids: &[DocId]) -> Result<Vec<MessageSummary>> {
        self.read(|conn| {
            let sql = format!(
                "SELECT {SUMMARY_COLUMNS}, {flags}
                 FROM message m WHERE m.id = ?1",
                flags = with_marks(ANY_COPY_FLAGS),
            );
            let mut stmt = conn.prepare_cached(&sql)?;
            let mut out = Vec::with_capacity(ids.len());
            for id in ids {
                if let Some(summary) = stmt.query_row([*id as i64], summary_from_row).optional()? {
                    out.push(summary);
                }
            }
            Ok(out)
        })
    }

    /// Every server-confirmed copy stored for a mailbox, as `(uid, flags)` in
    /// ascending UID order.
    ///
    /// Input: the mailbox. Sync compares this with the server's UID list.
    /// Placeholder copies of moves still in the action queue are left out.
    pub fn mailbox_copies(&self, mailbox: MailboxId) -> Result<Vec<(u32, Flags)>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT uid, flags FROM mailbox_message WHERE mailbox_id = ?1 AND uid > 0 ORDER BY uid",
            )?;
            let rows = stmt
                .query_map([mailbox.0], |row| Ok((row.get(0)?, Flags(row.get(1)?))))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// One window of the messages in every mailbox with one of the given
    /// roles, across all accounts, newest first.
    ///
    /// Inputs: the roles (for example inbox, for "All inboxes"), the number
    /// of rows to skip and the number to return. A message with copies in
    /// several matching mailboxes is listed once. Returns each summary with
    /// the mailbox of the listed copy, which is the one to act on. The Inbox
    /// copies of snoozed conversations are left out.
    pub fn list_roles(
        &self,
        roles: &[MailboxRole],
        offset: usize,
        limit: usize,
    ) -> Result<Vec<(MessageSummary, MailboxId)>> {
        self.list_where(&format!("{} AND {NOT_SNOOZED_INBOX_COPY}", in_mailboxes_with(roles)), offset, limit)
    }

    /// One window of the messages carrying all of `flags` in any mailbox
    /// outside Trash and Junk, across all accounts, newest first.
    ///
    /// Inputs: the flags, the number of rows to skip and the number to
    /// return. Returns each summary once, with the mailbox of the listed copy.
    pub fn list_flagged(&self, flags: Flags, offset: usize, limit: usize) -> Result<Vec<(MessageSummary, MailboxId)>> {
        let condition =
            format!("mm.flags & {0} = {0} AND (b.role IS NULL OR b.role NOT IN ('trash', 'junk'))", flags.0);
        self.list_where(&condition, offset, limit)
    }

    /// Total and unread message counts for the mailboxes with given roles.
    ///
    /// Input: the roles. Returns `(total, unread)`, counting each message
    /// once. Read from a counter when the roles are those of a counted kind
    /// (every smart mailbox is); any other set of roles is counted from the
    /// copies in those mailboxes. The Inbox copies of snoozed
    /// conversations are not counted.
    pub fn role_counts(&self, roles: &[MailboxRole]) -> Result<(u32, u32)> {
        if let Some(counts) = self.read(|conn| crate::counts::role_counter(conn, roles))? {
            return Ok(counts);
        }
        self.count_where(&format!("{} AND {NOT_SNOOZED_INBOX_COPY}", in_mailboxes_with(roles)))
    }

    /// Total and unread counts of the messages listed by [`Store::list_flagged`].
    ///
    /// Input: the flags. Returns `(total, unread)`, read from a counter for
    /// the flagged (starred) messages; other flags are counted from the
    /// copies, which scans them all.
    pub fn flagged_counts(&self, flags: Flags) -> Result<(u32, u32)> {
        if let Some(counts) = self.read(|conn| crate::counts::flag_counter(conn, flags))? {
            return Ok(counts);
        }
        self.count_where(&format!(
            "mm.flags & {0} = {0} AND (b.role IS NULL OR b.role NOT IN ('trash', 'junk'))",
            flags.0
        ))
    }

    /// List messages whose copies match a condition, one row per message.
    ///
    /// Inputs: an SQL condition over `mm` (copy) and `b` (mailbox) built only
    /// from constants, the offset and the limit. Returns summaries with the
    /// mailbox of the newest matching copy.
    fn list_where(&self, condition: &str, offset: usize, limit: usize) -> Result<Vec<(MessageSummary, MailboxId)>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(&list_where_sql(condition))?;
            let rows = stmt
                .query_map(params![limit as i64, offset as i64], |row| {
                    Ok((summary_from_row(row)?, MailboxId(row.get(9)?)))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Count messages whose copies match a condition.
    ///
    /// Input: an SQL condition as for [`Store::list_where`]. Returns
    /// `(total, unread)` with each message counted once; a message is unread
    /// when any matching copy lacks the seen flag.
    fn count_where(&self, condition: &str) -> Result<(u32, u32)> {
        self.read(|conn| Ok(conn.query_row(&count_where_sql(condition), [], |row| Ok((row.get(0)?, row.get(1)?)))?))
    }

    /// A server-confirmed copy of a message outside one mailbox, All Mail first.
    ///
    /// Inputs: the message id and the mailbox to leave out. Gmail takes a
    /// label off a message only through a copy in another mailbox. Returns
    /// the mailbox and the UID there, or `None` when the message is nowhere else.
    pub fn copy_elsewhere(&self, doc_id: DocId, not_in: MailboxId) -> Result<Option<(MailboxId, u32)>> {
        self.read(|conn| Ok(copy_elsewhere_in(conn, doc_id, not_in)?.map(|other| (other.mailbox, other.uid))))
    }

    /// The mailboxes that hold a server-confirmed copy of a message.
    ///
    /// Input: the message id. Returns each mailbox id with its role, in no
    /// particular order; placeholder copies of pending moves are left out.
    pub fn mailboxes_of(&self, doc_id: DocId) -> Result<Vec<(MailboxId, Option<MailboxRole>)>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT DISTINCT b.id, b.role FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
                 WHERE mm.message_id = ?1 AND mm.uid > 0",
            )?;
            let rows = stmt
                .query_map([doc_id as i64], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, Option<String>>(1)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            rows.into_iter()
                .map(|(id, role)| Ok((MailboxId(id), role.as_deref().map(MailboxRole::parse).transpose()?)))
                .collect()
        })
    }

    /// The mailboxes that hold a copy of each of several messages, read at once.
    ///
    /// Input: the message ids. A copy still waiting for the server (a move
    /// or a label a moment ago) counts, so the answer follows the user's
    /// actions at once. Returns the mailbox ids by message, lowest first; a
    /// message without a copy is left out.
    pub fn mailboxes_holding(&self, doc_ids: &[DocId]) -> Result<HashMap<DocId, Vec<MailboxId>>> {
        let ids = serde_json::to_string(doc_ids).expect("a list of numbers is always valid JSON");
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT DISTINCT message_id, mailbox_id FROM mailbox_message
                 WHERE message_id IN (SELECT value FROM json_each(?1)) ORDER BY message_id, mailbox_id",
            )?;
            let mut holding: HashMap<DocId, Vec<MailboxId>> = HashMap::new();
            for row in stmt.query_map([ids], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?)))? {
                let (message, mailbox) = row?;
                holding.entry(message as DocId).or_default().push(MailboxId(mailbox));
            }
            Ok(holding)
        })
    }

    /// The highest message id stored so far (zero when there is none).
    ///
    /// Ids are handed out in the order messages are stored, so anything
    /// stored later has a higher id whatever its date. That makes this the
    /// right "seen up to here" mark for new-mail notifications.
    pub fn latest_message_id(&self) -> Result<DocId> {
        self.read(|conn| {
            Ok(conn.query_row("SELECT coalesce(max(id), 0) FROM message", [], |row| row.get::<_, i64>(0))? as DocId)
        })
    }

    /// Inbox messages of an account stored after a given message id, newest id first.
    ///
    /// Inputs: the account, the id mark from [`Store::latest_message_id`] and
    /// the maximum number of rows. Returns the summaries with the mailbox of
    /// the inbox copy; this is what arrived since the mark was taken and
    /// should be notified about: messages a rule marked "don't notify"
    /// ([`Store::set_quiet`]) are left out, and so is mail a rule moved
    /// out of the Inbox.
    pub fn inbox_messages_after(
        &self,
        account: AccountId,
        after: DocId,
        limit: usize,
    ) -> Result<Vec<(MessageSummary, MailboxId)>> {
        self.read(|conn| {
            let sql = format!(
                "SELECT {SUMMARY_COLUMNS}, {flags}, mm.mailbox_id
                 FROM mailbox_message mm
                 JOIN mailbox b ON b.id = mm.mailbox_id
                 JOIN message m ON m.id = mm.message_id
                 WHERE b.account_id = ?1 AND b.role = 'inbox' AND m.id > ?2 AND m.quiet = 0
                 GROUP BY m.id
                 ORDER BY m.id DESC
                 LIMIT ?3",
                flags = with_marks("mm.flags"),
            );
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt
                .query_map(params![account.0, after as i64, limit as i64], |row| {
                    Ok((summary_from_row(row)?, MailboxId(row.get(9)?)))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// How many messages of an account are stored, each counted once however
    /// many mailboxes hold a copy.
    pub fn account_message_count(&self, account: AccountId) -> Result<u64> {
        self.read(|conn| {
            Ok(conn.query_row("SELECT COUNT(*) FROM message WHERE account_id = ?1", params![account.0], |row| {
                row.get::<_, i64>(0)
            })? as u64)
        })
    }

    /// Message counts of a mailbox, for the sidebar.
    ///
    /// Input: the mailbox. Returns `(total, unread)`, read from its counter;
    /// in an Inbox, the copies of snoozed conversations are not counted.
    pub fn mailbox_counts(&self, mailbox: MailboxId) -> Result<(u32, u32)> {
        self.read(|conn| crate::counts::mailbox_counter(conn, mailbox))
    }

    /// The set of messages that have a copy in `mailbox`.
    ///
    /// Used as a search allow-list for `in:` filters.
    pub fn mailbox_docs(&self, mailbox: MailboxId) -> Result<DocSet> {
        self.doc_set("SELECT message_id FROM mailbox_message WHERE mailbox_id = ?1", mailbox.0)
    }

    /// The set of messages with at least one copy carrying all of `flags`.
    ///
    /// Used as a search allow-list for `is:starred` and, negated by the
    /// caller, for `is:unread`.
    pub fn flagged_docs(&self, flags: Flags) -> Result<DocSet> {
        self.doc_set("SELECT message_id FROM mailbox_message WHERE flags & ?1 = ?1", flags.0 as i64)
    }

    /// The set of messages that were answered, or forwarded.
    ///
    /// Input: the mark. A message has it when one of its copies says so or
    /// when it was sent from here (`crate::sent_marks`), as in the lists.
    /// Used as a search allow-list for `is:answered` and `is:forwarded`.
    pub fn marked_docs(&self, mark: SentMark) -> Result<DocSet> {
        self.doc_set(MARKED_DOCS, mark.flag().0 as i64)
    }

    /// The set of messages with a copy whose rows show that they have
    /// attachments: files the text does not show, and none that are withheld.
    ///
    /// Used as a search allow-list for `has:attachment`.
    pub fn docs_with_attachments(&self) -> Result<DocSet> {
        self.doc_set(DOCS_WITH_ATTACHMENTS, 1)
    }

    /// The set of messages the Snoozed list shows: those of snoozed
    /// conversations that are in an Inbox.
    ///
    /// Used as a search allow-list for `is:snoozed`.
    pub fn snoozed_docs(&self) -> Result<DocSet> {
        let sql = format!("SELECT mm.message_id FROM mailbox_message mm WHERE ?1 AND {}", snoozed_inbox_copy());
        self.doc_set(&sql, 1)
    }

    /// The set of all messages that have at least one copy.
    pub fn all_docs(&self) -> Result<DocSet> {
        self.doc_set("SELECT message_id FROM mailbox_message WHERE ?1", 1)
    }

    /// Run a one-parameter query returning message ids and collect a set.
    ///
    /// Inputs: the SQL and its parameter. Returns the set of ids.
    fn doc_set(&self, sql: &str, param: i64) -> Result<DocSet> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(sql)?;
            let mut rows = stmt.query([param])?;
            let mut set = DocSet::new();
            while let Some(row) = rows.next()? {
                set.insert(row.get::<_, i64>(0)? as DocId);
            }
            Ok(set)
        })
    }

    /// How many messages are stored, and how many still wait for the keyword index.
    ///
    /// Returns `(stored, waiting)`.
    pub fn message_counts(&self) -> Result<(u64, u64)> {
        self.read(|conn| {
            Ok(conn.query_row("SELECT COUNT(*), COALESCE(SUM(indexed = 0), 0) FROM message", [], |row| {
                Ok((row.get::<_, i64>(0)? as u64, row.get::<_, i64>(1)? as u64))
            })?)
        })
    }

    /// Messages waiting for keyword indexing, the last stored first, so that
    /// new mail does not wait while the whole mailbox is indexed again.
    ///
    /// Input: the maximum number of ids. A message whose file was found
    /// missing or damaged is left out while it is (see `unreadable_files`).
    /// Returns the ids.
    pub fn unindexed(&self, limit: usize) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let mut stmt =
                conn.prepare_cached("SELECT id, content_hash FROM message WHERE indexed = 0 ORDER BY id DESC")?;
            let mut rows = stmt.query([])?;
            let mut ids = Vec::new();
            while ids.len() < limit {
                let Some(row) = rows.next()? else { break };
                if !self.is_file_unreadable(row.get_ref(1)?.as_blob().map_err(rusqlite::Error::from)?) {
                    ids.push(row.get::<_, i64>(0)? as DocId);
                }
            }
            Ok(ids)
        })
    }

    /// Messages waiting for embedding, newest date first.
    ///
    /// Input: the maximum number of ids. Returns the ids.
    pub fn unembedded(&self, limit: usize) -> Result<Vec<DocId>> {
        self.queue("SELECT id FROM message WHERE embedded = 0 ORDER BY date DESC LIMIT ?1", limit)
    }

    /// Record that messages are in the keyword index.
    ///
    /// Input: their ids. Call only after the index has committed them.
    pub fn mark_indexed(&self, ids: &[DocId]) -> Result<()> {
        self.mark("UPDATE message SET indexed = 1 WHERE id = ?1", ids)
    }

    /// Record that messages are in the vector store.
    ///
    /// Input: their ids. Call only after the vector store has persisted them.
    pub fn mark_embedded(&self, ids: &[DocId]) -> Result<()> {
        self.mark("UPDATE message SET embedded = 1 WHERE id = ?1", ids)
    }

    /// Queue every message for keyword indexing again.
    ///
    /// Used when the index was lost or rebuilt. Returns the number of
    /// messages queued.
    pub fn reset_indexed(&self) -> Result<usize> {
        self.write(|tx| Ok(tx.execute("UPDATE message SET indexed = 0 WHERE indexed <> 0", [])?))
    }

    /// Run a queue query with a limit and collect the ids.
    ///
    /// Inputs: the SQL and the limit. Returns the ids in query order.
    fn queue(&self, sql: &str, limit: usize) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(sql)?;
            let rows = stmt
                .query_map([limit as i64], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Run a one-parameter update for each id in one transaction.
    ///
    /// Inputs: the SQL and the ids. Returns an error if any update fails.
    fn mark(&self, sql: &str, ids: &[DocId]) -> Result<()> {
        self.write(|tx| {
            let mut stmt = tx.prepare_cached(sql)?;
            for id in ids {
                stmt.execute([*id as i64])?;
            }
            Ok(())
        })
    }
}

/// SQL condition over a copy `mm` that is true in a mailbox with one of the
/// given roles, in any account.
///
/// It names the copy's mailbox by id, looked up from the role, because
/// copies are found by mailbox id: a condition on the joined mailbox's role
/// makes SQLite read every copy in the store to find the few in an Inbox.
/// Input: the roles; none, or roles no mailbox has, match nothing. Returns
/// the condition text, built from role names only.
pub(crate) fn in_mailboxes_with(roles: &[MailboxRole]) -> String {
    let names = roles.iter().map(|role| format!("'{}'", role.as_str())).collect::<Vec<_>>().join(",");
    format!("mm.mailbox_id IN (SELECT id FROM mailbox WHERE role IN ({names}))")
}

/// The statement of [`Store::list_where`].
///
/// Input: the condition over `mm` (copy) and `b` (mailbox). The parameters
/// are the limit and the offset. Returns the SQL.
pub(crate) fn list_where_sql(condition: &str) -> String {
    format!(
        "SELECT {SUMMARY_COLUMNS}, {flags}, mm.mailbox_id, max(mm.uid)
         FROM mailbox_message mm
         JOIN mailbox b ON b.id = mm.mailbox_id
         JOIN message m ON m.id = mm.message_id
         WHERE {condition}
         GROUP BY m.id
         ORDER BY m.date DESC, m.id DESC
         LIMIT ?1 OFFSET ?2",
        flags = with_marks("mm.flags"),
    )
}

/// The statement of [`Store::count_where`].
///
/// Input: the condition over `mm` (copy) and `b` (mailbox). Returns the SQL.
pub(crate) fn count_where_sql(condition: &str) -> String {
    format!(
        "SELECT count(*), coalesce(sum(unread), 0) FROM (
             SELECT max(mm.flags & {seen} = 0) AS unread
             FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
             WHERE {condition} GROUP BY mm.message_id)",
        seen = Flags::SEEN.0
    )
}

/// SQL condition that is true for a message left out of its conversation:
/// it is a draft, or it has copies and all of them are in Trash or Junk. A
/// draft is a message with a copy in a Drafts mailbox or a copy flagged
/// `\Draft`, or a draft uploaded from here that is left over after it was
/// sent or discarded ([`leftover_own_draft`]). Of the messages with no
/// copies at all only those deleted for good are hidden ([`being_deleted`]).
///
/// Input: the alias of the `message` table in the surrounding query.
/// Returns the condition text.
pub(crate) fn hidden_from_threads(alias: &str) -> String {
    format!(
        "(EXISTS (SELECT 1 FROM mailbox_message hm JOIN mailbox hb ON hb.id = hm.mailbox_id
                  WHERE hm.message_id = {alias}.id AND (hb.role = 'drafts' OR hm.flags & {draft} != 0))
          OR {leftover}
          OR {gone}
          OR (EXISTS (SELECT 1 FROM mailbox_message hm WHERE hm.message_id = {alias}.id)
              AND NOT EXISTS (SELECT 1 FROM mailbox_message hm JOIN mailbox hb ON hb.id = hm.mailbox_id
                              WHERE hm.message_id = {alias}.id
                                AND (hb.role IS NULL OR hb.role NOT IN ('trash', 'junk')))))",
        draft = Flags::DRAFT.0,
        leftover = leftover_own_draft(alias),
        gone = being_deleted(alias),
    )
}

/// SQL condition that is true for what is left here of a draft uploaded
/// from this app after its copy in Drafts went (it was sent or discarded):
/// a message with a draft's `Message-ID` that has no copies or only copies
/// in All Mail. On Gmail a draft is also in All Mail, that copy is not
/// flagged `\Draft`, and All Mail is synced after Drafts, so it outlives the
/// copy in Drafts until the sync gets there. A copy in any other mailbox
/// means the message was filed or sent under that id, and it is then not a
/// leftover.
///
/// Input: the alias of the `message` table in the surrounding query.
/// Returns the condition text.
pub(crate) fn leftover_own_draft(alias: &str) -> String {
    let prefix = crate::drafts::MESSAGE_ID_PREFIX;
    format!(
        "({alias}.message_id LIKE '{prefix}%'
          AND NOT EXISTS (SELECT 1 FROM mailbox_message lm JOIN mailbox lb ON lb.id = lm.mailbox_id
                          WHERE lm.message_id = {alias}.id AND lb.role IS NOT 'all'))"
    )
}

/// Build a [`MessageSummary`] from [`SUMMARY_COLUMNS`] plus a flags column.
///
/// Input: the row. Returns the summary.
pub(crate) fn summary_from_row(row: &Row<'_>) -> rusqlite::Result<MessageSummary> {
    Ok(MessageSummary {
        doc_id: row.get::<_, i64>(0)? as DocId,
        thread: ThreadId(row.get(1)?),
        date: row.get(2)?,
        subject: row.get(3)?,
        from_name: row.get(4)?,
        from_email: row.get(5)?,
        preview: row.get(6)?,
        has_attachments: row.get(7)?,
        flags: Flags(row.get(8)?),
    })
}
