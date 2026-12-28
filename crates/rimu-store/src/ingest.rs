//! Writing downloaded mail into the store and keeping copies in step with
//! the server.

use rimu_model::{DocId, ParsedMessage};
use rusqlite::{params, OptionalExtension, Transaction};

use crate::addresses::{count_people, remember_gone};
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::outgoing_threads::{
    adopt_local_sent, drop_local_sent_copies, drop_placeholder_in, only_filed_after_sending, original_message_id,
    rename_adopted,
};
use crate::rule_queue::{note_arrival, Arrival};
use crate::threading::assign_thread;
use crate::types::{AccountId, CopyIdentity, Flags, Ingested, Location, MailboxId, ThreadId};
use crate::withheld::TextSource;

impl Store {
    /// Store one downloaded message.
    ///
    /// Inputs: where the copy sits on the server, the raw bytes and their
    /// parsed form. The raw file is written first (idempotently), then one
    /// transaction records the message, its attachments, its thread and the
    /// copy, after making sure the file is still there. When that
    /// transaction fails (say the mailbox was removed with its account
    /// meanwhile) the file goes again unless something else uses it. If the same bytes are already stored for the account (the
    /// message sits in another mailbox too), only the copy is recorded; that
    /// also puts back a message file that was missing or damaged (see
    /// `unreadable_files`).
    /// Returns the message id, its thread and whether the message is new.
    /// A message filed locally after sending (see `outgoing_threads`) is
    /// taken over by its server copy: by the same bytes, or by the same
    /// Message-ID with other bytes, and its placeholder copy is dropped.
    /// Rules never run on a message stored this way; sync uses
    /// [`Store::ingest_as`].
    pub fn ingest(&self, location: &Location, raw: &[u8], parsed: &ParsedMessage) -> Result<Ingested> {
        self.ingest_as(location, raw, parsed, Arrival::Existing)
    }

    /// Store one downloaded message, saying how sync came across it.
    ///
    /// Inputs: as [`Store::ingest`], plus whether the copy is new mail or
    /// was already there when its mailbox was first synced. New mail is
    /// marked for the rules step in the same transaction (see
    /// `rule_queue`): pending when the copy is in the Inbox, and otherwise
    /// remembered in case its Inbox copy follows. Whether the message is
    /// encrypted stays unknown ([`Store::messages_to_look_at`]). Returns as
    /// [`Store::ingest`].
    pub fn ingest_as(
        &self,
        location: &Location,
        raw: &[u8],
        parsed: &ParsedMessage,
        arrival: Arrival,
    ) -> Result<Ingested> {
        let Location { mailbox, uid, flags, modseq } = *location;
        self.ingest_at(mailbox, i64::from(uid), flags, modseq, raw, parsed, None, arrival)
    }

    /// Store one downloaded message, saying whether it is encrypted.
    ///
    /// Inputs: as [`Store::ingest_as`], plus where the parsed form is from:
    /// whether the message is encrypted, and whether the form says something
    /// of its inside. That is stored in the transaction that stores the
    /// message, so none is ever there without it. Returns as
    /// [`Store::ingest`].
    pub fn ingest_known(
        &self,
        location: &Location,
        raw: &[u8],
        parsed: &ParsedMessage,
        source: TextSource,
        arrival: Arrival,
    ) -> Result<Ingested> {
        let Location { mailbox, uid, flags, modseq } = *location;
        self.ingest_at(mailbox, i64::from(uid), flags, modseq, raw, parsed, Some(source), arrival)
    }

    /// Store one message with a copy at any UID, a negative one being a
    /// local placeholder.
    ///
    /// Inputs: the mailbox, the UID, the copy's flags and MODSEQ, the raw
    /// bytes, their parsed form, where that is from (`None`
    /// when nobody looked: then it is taken to be the message as it was sent,
    /// with nothing decrypted; a message that is stored already keeps what is
    /// known of it, unless it gets these bytes in place of its own) and how the copy was come across (see
    /// [`Store::ingest_as`]). A positive UID (a server copy) adopts a
    /// locally filed sent message with the same Message-ID (or, where the
    /// server gave the copy an id of its own, the one it names as the
    /// original) and drops its placeholders. Returns the message id, its thread and whether it is new.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn ingest_at(
        &self,
        mailbox: MailboxId,
        uid: i64,
        flags: Flags,
        modseq: Option<u64>,
        raw: &[u8],
        parsed: &ParsedMessage,
        source: Option<TextSource>,
        arrival: Arrival,
    ) -> Result<Ingested> {
        let hash = self.store_message_file(raw)?;
        let mut replaced: Option<Vec<u8>> = None;
        let ingested = self.write(|tx| {
            // Deleted as unused since it was written? Then it is written again.
            self.blobs.put_hashed(&hash, raw)?;
            let account: i64 = tx
                .query_row("SELECT account_id FROM mailbox WHERE id = ?1", [mailbox.0], |row| row.get(0))
                .optional()?
                .ok_or(StoreError::NotFound("mailbox"))?;

            let mut existing: Option<(i64, ThreadId)> = tx
                .query_row(
                    "SELECT id, thread_id FROM message WHERE account_id = ?1 AND content_hash = ?2",
                    params![account, &hash.0[..]],
                    |row| Ok((row.get(0)?, ThreadId(row.get(1)?))),
                )
                .optional()?;
            let original = if uid > 0 { original_message_id(raw) } else { None };
            if existing.is_none() && uid > 0 {
                if let Some((id, thread, old_hash)) =
                    adopt_local_sent(tx, AccountId(account), &parsed.message_id, &hash.0[..], raw.len())?
                {
                    existing = Some((id, thread));
                    replaced = Some(old_hash);
                } else if let Some(original) = &original {
                    // The server filed it under an id of its own (Outlook).
                    if let Some((id, thread, old_hash)) =
                        adopt_local_sent(tx, AccountId(account), original, &hash.0[..], raw.len())?
                    {
                        let thread = rename_adopted(tx, AccountId(account), id, thread, &parsed.message_id)?;
                        existing = Some((id, thread));
                        replaced = Some(old_hash);
                    }
                }
            }

            let (message, thread, is_new) = match existing {
                Some((message, thread)) => {
                    if replaced.is_some() {
                        // What was known was about the bytes it had before. A
                        // row that has a stand-in still has it, and stays unknown.
                        tx.execute(
                            "UPDATE message SET encrypted = ?2, encryption_known = ?3 AND (encryption_known OR NOT encrypted)
                             WHERE id = ?1",
                            params![
                                message,
                                source.is_some_and(TextSource::is_encrypted),
                                source.is_some_and(TextSource::is_known)
                            ],
                        )?;
                    }
                    (message, thread, false)
                }
                None => {
                    let thread = assign_thread(tx, AccountId(account), parsed)?;
                    let sender = parsed.from.first();
                    tx.execute(
                        "INSERT INTO message (account_id, content_hash, message_id, thread_id, date, subject,
                                              from_name, from_email, preview, size, has_attachments, has_html, id,
                                              encrypted, encryption_known, outside_only, sent_as)
                         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17)",
                        params![
                            account,
                            &hash.0[..],
                            parsed.message_id,
                            thread.0,
                            parsed.date,
                            parsed.subject,
                            sender.and_then(|a| a.name.as_deref()),
                            sender.and_then(|a| a.email.as_deref()),
                            parsed.preview,
                            raw.len() as i64,
                            parsed.attachments.iter().any(|a| !a.inline),
                            parsed.has_html,
                            crate::waiting::first_message_id(tx)?,
                            source.is_some_and(TextSource::is_encrypted),
                            source.is_some_and(TextSource::is_known),
                            source.is_none_or(TextSource::is_outside_only),
                            original,
                        ],
                    )?;
                    let message = tx.last_insert_rowid();
                    crate::waiting::message_stored(tx, AccountId(account), &parsed.message_id, thread.0)?;
                    let mut insert = tx.prepare_cached(
                        "INSERT INTO attachment (message_id, ord, filename, mime, size, content_id, inline)
                         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)",
                    )?;
                    for (ord, att) in parsed.attachments.iter().enumerate() {
                        insert.execute(params![
                            message,
                            ord as i64,
                            att.filename,
                            att.mime,
                            att.size as i64,
                            att.content_id,
                            att.inline
                        ])?;
                    }
                    (message, thread, true)
                }
            };

            // A message known so far only as the copy filed after sending is
            // seen on the server for the first time now: for the rules it
            // arrives like a new one (mail sent to oneself reaches the Inbox).
            let first_server_copy = uid > 0 && !is_new && only_filed_after_sending(tx, message)?;
            tx.execute(
                "INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags, modseq, date)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                 ON CONFLICT (mailbox_id, uid) DO UPDATE SET
                     message_id = excluded.message_id, flags = excluded.flags,
                     modseq = excluded.modseq, date = excluded.date",
                params![mailbox.0, uid, message, flags.0, modseq.map(|v| v as i64), parsed.date],
            )?;
            // Also one known before: so far it may have been a draft only.
            count_people(tx, message, parsed)?;
            if uid > 0 {
                drop_local_sent_copies(tx, message)?;
                drop_placeholder_in(tx, mailbox, message)?;
                crate::lost_undos::note_found(tx, mailbox, uid, message)?;
            }
            note_arrival(tx, mailbox, message, is_new || first_server_copy, arrival)?;
            Ok(Ingested { doc_id: message as DocId, thread, is_new })
        });
        let ingested = match ingested {
            Ok(ingested) => ingested,
            Err(e) => {
                self.discard_blob_if_unused(&hash);
                return Err(e);
            }
        };
        if let Some(old) = replaced {
            self.discard_stored_hash(&old);
        }
        Ok(ingested)
    }

    /// Remember Gmail's id for a message.
    ///
    /// Inputs: the message and its `X-GM-MSGID`. Returns an error if the
    /// update fails; an unknown message is ignored.
    pub fn set_gmail_id(&self, doc_id: DocId, gmail_id: u64) -> Result<()> {
        self.write(|tx| {
            tx.execute("UPDATE message SET gm_msgid = ?2 WHERE id = ?1", params![doc_id as i64, gmail_id as i64])?;
            Ok(())
        })
    }

    /// What the store knows of each server copy in a mailbox, to check
    /// against the server that its UIDs still name those messages.
    ///
    /// Input: the mailbox. Covers the copies with a server UID and the
    /// copies queued actions refer to (a moved or relabelled copy has left
    /// the mailbox locally, but its action names its UID). Returns, per UID
    /// in ascending order, the message's size in bytes, its `Message-ID`,
    /// its Gmail id when known, and whether a queued action names it.
    pub fn copy_identities(&self, mailbox: MailboxId) -> Result<Vec<CopyIdentity>> {
        self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT uid, size, message_id, gm_msgid, max(acted_on) FROM (
                     SELECT mm.uid AS uid, m.size AS size, m.message_id AS message_id, m.gm_msgid AS gm_msgid,
                            0 AS acted_on
                     FROM mailbox_message mm JOIN message m ON m.id = mm.message_id
                     WHERE mm.mailbox_id = ?1 AND mm.uid > 0
                     UNION ALL
                     SELECT a.uid, m.size, m.message_id, m.gm_msgid, 1
                     FROM action a JOIN message m ON m.id = a.message_id
                     WHERE a.mailbox_id = ?1 AND a.state = 'pending' AND a.uid > 0)
                 GROUP BY uid ORDER BY uid",
            )?;
            let rows = stmt
                .query_map([mailbox.0], |row| {
                    Ok(CopyIdentity {
                        uid: row.get(0)?,
                        size: row.get::<_, i64>(1)? as u64,
                        message_id: row.get(2)?,
                        gmail_id: row.get::<_, Option<i64>>(3)?.map(|id| id as u64),
                        acted_on: row.get(4)?,
                    })
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Find a stored message by Gmail's id.
    ///
    /// Inputs: the account and the `X-GM-MSGID`. Returns the message id, or
    /// `None` if no stored message of that account has it.
    pub fn find_by_gmail_id(&self, account: AccountId, gmail_id: u64) -> Result<Option<DocId>> {
        self.read(|conn| {
            Ok(conn
                .query_row(
                    "SELECT id FROM message WHERE account_id = ?1 AND gm_msgid = ?2",
                    params![account.0, gmail_id as i64],
                    |row| row.get::<_, i64>(0),
                )
                .optional()?
                .map(|id| id as DocId))
        })
    }

    /// Record another copy of a message that is already stored, without its bytes.
    ///
    /// Inputs: where the copy sits on the server and the stored message it is
    /// a copy of. Used when the server can prove two copies are the same
    /// message (Gmail labels). Returns [`StoreError::NotFound`] if the
    /// message does not exist. Rules never run on a message because of a
    /// copy recorded this way; sync uses [`Store::link_copy_as`].
    pub fn link_copy(&self, location: &Location, doc_id: DocId) -> Result<()> {
        self.link_copy_as(location, doc_id, Arrival::Existing)
    }

    /// Record another copy of a stored message, saying how sync came across it.
    ///
    /// Inputs: as [`Store::link_copy`], plus whether the copy is new mail or
    /// was already there when its mailbox was first synced. A new copy in
    /// the Inbox makes a message that was downloaded from another mailbox
    /// moments ago pending for the rules step (see `rule_queue`). Returns
    /// [`StoreError::NotFound`] if the message does not exist.
    pub fn link_copy_as(&self, location: &Location, doc_id: DocId, arrival: Arrival) -> Result<()> {
        self.write(|tx| {
            let changed = tx.execute(
                "INSERT INTO mailbox_message (mailbox_id, uid, message_id, flags, modseq, date)
                 SELECT ?1, ?2, id, ?4, ?5, date FROM message WHERE id = ?3
                 ON CONFLICT (mailbox_id, uid) DO UPDATE SET
                     message_id = excluded.message_id, flags = excluded.flags,
                     modseq = excluded.modseq, date = excluded.date",
                params![
                    location.mailbox.0,
                    location.uid,
                    doc_id as i64,
                    location.flags.0,
                    location.modseq.map(|v| v as i64)
                ],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("message"));
            }
            drop_placeholder_in(tx, location.mailbox, doc_id as i64)?;
            crate::lost_undos::note_found(tx, location.mailbox, i64::from(location.uid), doc_id as i64)?;
            note_arrival(tx, location.mailbox, doc_id as i64, false, arrival)
        })
    }

    /// Update the flags of one copy.
    ///
    /// Inputs: the mailbox, the copy's UID, the new flags and the MODSEQ
    /// reported with them. Returns the message id, or `None` when the copy is
    /// not in the store (not downloaded yet).
    pub fn set_flags(&self, mailbox: MailboxId, uid: u32, flags: Flags, modseq: Option<u64>) -> Result<Option<DocId>> {
        self.write(|tx| {
            let message: Option<i64> = tx
                .query_row(
                    "UPDATE mailbox_message SET flags = ?3, modseq = coalesce(?4, modseq)
                     WHERE mailbox_id = ?1 AND uid = ?2 RETURNING message_id",
                    params![mailbox.0, uid, flags.0, modseq.map(|v| v as i64)],
                    |row| row.get(0),
                )
                .optional()?;
            Ok(message.map(|id| id as DocId))
        })
    }

    /// Forget one copy, after an expunge on the server.
    ///
    /// Inputs: the mailbox and the UID. The message itself stays, because a
    /// move shows up as an expunge here and a new copy elsewhere; call
    /// [`Store::purge_orphans`] once a sync pass has seen every mailbox.
    /// Returns the message id, or `None` when the copy was not stored.
    pub fn remove_copy(&self, mailbox: MailboxId, uid: u32) -> Result<Option<DocId>> {
        self.write(|tx| {
            let message: Option<i64> = tx
                .query_row(
                    "DELETE FROM mailbox_message WHERE mailbox_id = ?1 AND uid = ?2 RETURNING message_id",
                    params![mailbox.0, uid],
                    |row| row.get(0),
                )
                .optional()?;
            Ok(message.map(|id| id as DocId))
        })
    }

    /// Convert raw message files stored before compression to compressed ones.
    ///
    /// Input: the most files to convert in this call. Safe to run while the
    /// store is in use and to interrupt; see `crate::blobs::BlobStore::compress_plain`.
    /// Each converted file is deleted again, under the write lock, when no
    /// row uses it (its message was purged while it was being converted).
    /// Returns how many were converted and whether more may remain.
    pub fn compress_stored_messages(&self, limit: usize) -> Result<crate::CompressionPass> {
        self.blobs.compress_plain(limit, &|hash| self.remove_blob_if_unused(hash))
    }

    /// Delete every message of an account that no longer has a copy in any
    /// mailbox.
    ///
    /// Input: the account. Only its messages are looked at: another account
    /// may be in the middle of its own sync pass, with a moved message
    /// expunged from one mailbox and not yet seen in the other. Removes the
    /// rows, the account's empty threads and the raw files (a file another
    /// account, the outbox or a draft still uses is kept; one that cannot be
    /// deleted is logged and left behind). A deleted message that is in the
    /// system's search index gets a removal note (see
    /// [`Store::system_search_removed`]). Returns the ids of the deleted
    /// messages, which the caller must also remove from the search indexes.
    /// One with a queued action stays until that is settled, and one that was
    /// moved until the mailbox it went to was read since.
    pub fn purge_orphans(&self, account: AccountId) -> Result<Vec<DocId>> {
        self.purge_except(account, KEEP_QUEUED)
    }

    /// [`Store::purge_orphans`] after a sync that could not read every mailbox.
    ///
    /// Input: the account. A message may have a copy the sync did not see, so
    /// one that waits for something (a forwarded or answered mark, the rules)
    /// stays as well. Returns as [`Store::purge_orphans`].
    pub fn purge_orphans_so_far(&self, account: AccountId) -> Result<Vec<DocId>> {
        self.purge_except(account, KEEP_WAITING)
    }

    /// The body of [`Store::purge_orphans`].
    ///
    /// Inputs: the account and which messages stay, as for
    /// [`delete_orphans_except`].
    fn purge_except(&self, account: AccountId, keep: &str) -> Result<Vec<DocId>> {
        let keep = format!("({keep} OR {MOVED_UNSEEN})");
        let orphans = self.write(|tx| delete_orphans_except(tx, account, &keep))?;
        let mut ids = Vec::with_capacity(orphans.len());
        for (id, hash) in &orphans {
            self.discard_stored_hash(hash);
            ids.push(*id as DocId);
        }
        Ok(ids)
    }
}

/// SQL that holds for a message whose deletion for good is queued.
const KEEP_DELETIONS: &str =
    "EXISTS (SELECT 1 FROM action a WHERE a.message_id = message.id AND a.kind = 'delete' AND a.state = 'pending')";

/// SQL that holds for a message with anything queued: deleting it would drop
/// that too.
const KEEP_QUEUED: &str = "EXISTS (SELECT 1 FROM action a WHERE a.message_id = message.id AND a.state = 'pending')";

/// SQL that holds for a message with anything queued or waiting.
const KEEP_WAITING: &str = "(message.marks_waiting != 0 OR message.rules_state != 0
    OR EXISTS (SELECT 1 FROM copied_move c WHERE c.message_id = message.id)
    OR EXISTS (SELECT 1 FROM lost_undo l WHERE l.message_id = message.id)
    OR EXISTS (SELECT 1 FROM action a WHERE a.message_id = message.id AND a.state = 'pending'))";

/// SQL that holds for a message the server moved to a mailbox that was not
/// read to its end since: it has a copy there that is not known here.
const MOVED_UNSEEN: &str = "EXISTS (SELECT 1 FROM action a JOIN mailbox d ON d.id = a.dest_mailbox_id
    WHERE a.message_id = message.id AND a.state = 'done' AND a.answered_at >= d.read_at)";

/// Delete an account's messages that have no copy left, in a transaction.
///
/// A message whose last copy waits to be deleted for good stays until the
/// server has deleted it, since undo or a refusal brings it back.
/// Inputs: the transaction and the account. Leaves removal notes for
/// messages in the system's search index and deletes the account's threads
/// left without messages. A message row and its first copy are always
/// written in one transaction ([`Store::ingest_at`]), so a message being
/// stored is never taken for an orphan. Returns the id and stored content
/// hash of each deleted message; the caller deletes the files after the commit.
pub(crate) fn delete_orphans(tx: &Transaction<'_>, account: AccountId) -> Result<Vec<(i64, Vec<u8>)>> {
    delete_orphans_except(tx, account, KEEP_DELETIONS)
}

/// [`delete_orphans`] with the choice which messages stay.
///
/// Inputs: the transaction, the account and an SQL condition on `message` that
/// holds for those that stay without a copy. Returns as [`delete_orphans`].
fn delete_orphans_except(tx: &Transaction<'_>, account: AccountId, keep: &str) -> Result<Vec<(i64, Vec<u8>)>> {
    let orphaned = format!(
        "account_id = ?1
           AND NOT EXISTS (SELECT 1 FROM mailbox_message mm WHERE mm.message_id = message.id)
           AND NOT {keep}"
    );
    let counted: Vec<i64> = tx
        .prepare(&format!("SELECT id FROM message WHERE {orphaned} AND counted != 0"))?
        .query_map([account.0], |row| row.get(0))?
        .collect::<rusqlite::Result<_>>()?;
    remember_gone(tx, account.0, &counted)?;
    let mut stmt = tx.prepare(&format!(
        "DELETE FROM message WHERE {orphaned}
         RETURNING id, content_hash, system_search"
    ))?;
    let deleted: Vec<(i64, Vec<u8>, bool)> = stmt
        .query_map([account.0], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    drop(stmt);
    let mut note = tx.prepare("INSERT OR IGNORE INTO system_search_removed (message_id) VALUES (?1)")?;
    for (id, _, listed) in &deleted {
        if *listed {
            note.execute([id])?;
        }
    }
    drop(note);
    tx.execute(
        "DELETE FROM thread_ref WHERE thread_id IN
             (SELECT id FROM thread WHERE account_id = ?1
                  AND NOT EXISTS (SELECT 1 FROM message m WHERE m.thread_id = thread.id))",
        [account.0],
    )?;
    tx.execute(
        "DELETE FROM thread WHERE account_id = ?1 AND NOT EXISTS (SELECT 1 FROM message m WHERE m.thread_id = thread.id)",
        [account.0],
    )?;
    Ok(deleted.into_iter().map(|(id, hash, _)| (id, hash)).collect())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::MailboxRole;

    /// A message whose file was deleted as unused after the ingest wrote it
    /// and before its row was stored (another account's purge, say, of a
    /// message with the same bytes) gets its file back: a stored message
    /// never points at a missing file.
    #[test]
    fn a_file_deleted_before_its_row_is_stored_is_written_again() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let raw: &[u8] = b"Subject: shared\r\n\r\nthe same bytes in two accounts";
        // Another account's copy of the same bytes is already stored.
        let hash = store.blobs.put(raw).unwrap();
        let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
        let parsed = ParsedMessage { message_id: "shared@x".into(), ..Default::default() };
        let ingested = std::thread::scope(|scope| {
            let ingesting = store
                .write(|_| {
                    let ingesting = scope.spawn(|| store.ingest(&location, raw, &parsed));
                    // The ingest finds the file there and waits for the write lock ...
                    std::thread::sleep(std::time::Duration::from_millis(200));
                    // ... while the other account's purge deletes it as unused.
                    store.blobs.remove(&hash)?;
                    Ok(ingesting)
                })
                .unwrap();
            ingesting.join().unwrap().unwrap()
        });
        assert_eq!(store.raw_message(ingested.doc_id).unwrap(), raw);
    }
}
