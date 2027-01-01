//! The outbox: mail waiting to be sent.
//!
//! A message is queued with its undo-send delay, claimed by the sync engine
//! when due (so it is handed to the SMTP server once), and then (on servers
//! that do not do it themselves) copied into the Sent mailbox. Until it is
//! claimed it can be cancelled.

use rusqlite::{params, OptionalExtension, Row, Transaction};

use crate::attached_files::{drop_attached, keep_attached, keep_sent_copies, AttachedFile, SentCopy};
use crate::blobs::ContentHash;
use crate::db::Store;
use crate::drafts::{delete_draft_rows, set_forward_target, set_reply_target, write_draft, DraftContent, DraftId};
use crate::error::{Result, StoreError};
use crate::outgoing_encryption::OutgoingEncryption;
use crate::outgoing_signing::OutgoingSigning;
use crate::sent_marks::{OriginalMark, SentMark};
use crate::types::AccountId;
use rimu_model::DocId;

/// The start of the error text of a message whose sending was cut off after
/// the server may already have taken it: a connection lost after the message
/// data went out, or a send interrupted by a crash. Such a message is parked
/// as failed rather than sent again by itself; the user decides.
pub const MAY_HAVE_BEEN_DELIVERED: &str = "May have been delivered; check Sent before retrying.";

/// The error to store with a message, in SQL: the parameter `?2`, and
/// [`MAY_HAVE_BEEN_DELIVERED`] (`?3`) before it when an earlier attempt left
/// that open, so the reason of a later one never hides it.
const ERROR_WITH_DOUBT: &str =
    "CASE WHEN delivery_doubt = 1 AND substr(?2, 1, length(?3)) <> ?3 THEN ?3 || ' ' || ?2 ELSE ?2 END";

/// The error text of a message whose sending was interrupted.
///
/// Returns [`MAY_HAVE_BEEN_DELIVERED`] with what happened.
fn interrupted_error() -> String {
    format!("{MAY_HAVE_BEEN_DELIVERED} Sending was interrupted.")
}

/// Whether a stored file is still used, by its content hash (the parameter).
///
/// Messages are looked up account by account: their index starts with the
/// account, and without one the whole table would be read for every file.
/// The outbox and the attachments of drafts are a few rows.
pub(crate) const BLOB_IN_USE: &str = "SELECT EXISTS (SELECT 1 FROM account a CROSS JOIN message m
                                                          ON m.account_id = a.id AND m.content_hash = ?1)
         OR EXISTS (SELECT 1 FROM outbox WHERE content_hash = ?1)
         OR EXISTS (SELECT 1 FROM draft_attachment WHERE content_hash = ?1)
         OR EXISTS (SELECT 1 FROM left_draft_attachment WHERE content_hash = ?1)
         OR EXISTS (SELECT 1 FROM outbox_file WHERE content_hash = ?1)
         OR EXISTS (SELECT 1 FROM draft_sent_copy WHERE content_hash = ?1)";

/// Row id of an outbox entry.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct OutboxId(pub i64);

/// Where an outgoing message is on its way out.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum OutboxState {
    /// Waiting to be handed to the SMTP server.
    Queued,
    /// Claimed by a send pass and being handed to the SMTP server, which may
    /// have it only once its end went out ([`OutboxItem::handed_over`]); it can no
    /// longer be cancelled or edited.
    Sending,
    /// Accepted by the SMTP server; still to be copied to the Sent mailbox.
    Sent,
    /// Refused for good; kept so the user can see why and edit or discard it.
    Failed,
}

impl OutboxState {
    /// Every state, for iteration in tests.
    pub const ALL: [OutboxState; 4] =
        [OutboxState::Queued, OutboxState::Sending, OutboxState::Sent, OutboxState::Failed];

    /// The state's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            OutboxState::Queued => "queued",
            OutboxState::Sending => "sending",
            OutboxState::Sent => "sent",
            OutboxState::Failed => "failed",
        }
    }

    /// Parse a stored state name.
    ///
    /// Input: the database text. Returns the state, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        OutboxState::ALL
            .into_iter()
            .find(|state| state.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("outbox state {text:?}")))
    }
}

/// One outgoing message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutboxItem {
    /// Row id.
    pub id: OutboxId,
    /// Sending account.
    pub account: AccountId,
    /// Envelope sender address.
    pub mail_from: String,
    /// Envelope recipient addresses (To, Cc and Bcc).
    pub rcpt_to: Vec<String>,
    /// Subject, for display.
    pub subject: String,
    /// Where the message is on its way out.
    pub state: OutboxState,
    /// How many times sending was attempted.
    pub attempts: u32,
    /// Why the last attempt failed, if it did.
    pub last_error: Option<String>,
    /// When it was queued, Unix seconds (0 for entries older than this field).
    pub queued_at: i64,
    /// Unix seconds before which it is not sent (the undo-send delay).
    pub not_before: i64,
    /// When sending was last attempted and failed, Unix seconds.
    pub last_attempt: Option<i64>,
    /// The start of its text, shown in its thread and conversation row while it waits.
    pub preview: String,
    /// Whether it waits for a time the user chose ("Send Later") rather than
    /// out its undo-send delay. Cleared when it is claimed for sending, made
    /// due with [`Store::send_outgoing_now`] or retried, so a message that
    /// failed or is due reads as any other.
    pub scheduled: bool,
    /// The Message-ID of the message it replies to or forwards, as in
    /// [`NewOutgoing::thread_anchor`].
    pub thread_anchor: Option<String>,
    /// The message to mark once this one was sent, and how
    /// ([`Store::mark_original`]); `None` for mail that marks nothing.
    pub marks: Option<OriginalMark>,
    /// Whether an attempt ended without the server's word after it may have
    /// got the message ([`Store::doubt_outgoing`]). Later attempts leave it,
    /// however they end, except for one the server accepts.
    pub in_doubt: bool,
    /// Whether the end of the message was about to go out in the attempt that
    /// is under way ([`Store::note_handed_over`]). Before that the server
    /// cannot have the message from this attempt.
    pub handed_over: bool,
    /// How it is encrypted when it is handed to the server; `None` for a
    /// message that goes readable.
    pub encrypt: Option<OutgoingEncryption>,
}

impl OutboxItem {
    /// Whether the server may have the message without having said so.
    ///
    /// Returns the error text that says it, which starts with
    /// [`MAY_HAVE_BEEN_DELIVERED`]; `None` for a message that surely did not
    /// go out and for one the server accepted.
    pub fn delivery_doubt(&self) -> Option<String> {
        let is_in_doubt = match self.state {
            OutboxState::Sent => false,
            OutboxState::Sending => self.handed_over || self.in_doubt,
            OutboxState::Queued | OutboxState::Failed => self.in_doubt,
        };
        let said = || self.last_error.clone().filter(|error| error.starts_with(MAY_HAVE_BEEN_DELIVERED));
        is_in_doubt.then(|| said().unwrap_or_else(interrupted_error))
    }
}

/// What the outbox held for an account that was removed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemovedOutgoing {
    /// The entry as it was.
    pub item: OutboxItem,
    /// Its raw message; `None` when its file could not be read (logged).
    pub raw: Option<Vec<u8>>,
    /// The signature it was built with ([`Store::outgoing_footer`]).
    pub footer: Option<String>,
    /// Its files as they were attached ([`Store::outgoing_files`]).
    pub files: Vec<AttachedFile>,
}

/// The draft a message of the outbox becomes, for [`Store::take_outgoing_as_draft`].
#[derive(Debug, Clone, Copy)]
pub struct TakenDraft<'a> {
    /// Its content.
    pub content: &'a DraftContent,
    /// The `Message-ID` of the message it answers, if any; linked when that
    /// message is stored.
    pub answers: Option<&'a str>,
    /// How the stored message is signed as its bytes show (`None` when it is
    /// not); kept on the draft with what it was queued to be signed with,
    /// see [`Store::draft_cancelled_sign`].
    pub signed: Option<OutgoingSigning>,
    /// The signature the core had put after the message's quoted original:
    /// the block as written, empty for none, `None` when the message does
    /// not say; see [`Store::draft_cancelled_footer`].
    pub footer: Option<&'a str>,
    /// The smaller copies the message had of the draft's pictures.
    pub sent_copies: &'a [SentCopy],
}

/// What a saved draft was read at: its revision and its forward link.
type ReadAt = (i64, Option<DocId>);

/// A message to put in the outbox.
#[derive(Debug, Clone, Copy)]
pub struct NewOutgoing<'a> {
    /// Sending account.
    pub account: AccountId,
    /// The complete raw message.
    pub raw: &'a [u8],
    /// Envelope sender address.
    pub mail_from: &'a str,
    /// Envelope recipient addresses (To, Cc and Bcc).
    pub rcpt_to: &'a [String],
    /// Subject, for display.
    pub subject: &'a str,
    /// The Message-ID of the message it replies to or forwards, which puts
    /// it in that conversation; `None` for mail that starts one.
    pub thread_anchor: Option<&'a str>,
    /// The start of its text.
    pub preview: &'a str,
    /// How it is to be signed before it is handed to the server; `None`
    /// for a message that goes as it is.
    pub sign: Option<OutgoingSigning>,
    /// How it is to be encrypted before it is handed to the server; `None`
    /// for a message that goes readable. An encrypted message is signed
    /// with it, so its `sign` is `None`.
    pub encrypt: Option<OutgoingEncryption>,
    /// The signature the builder put after the message's quoted original:
    /// the block as written (`-- ` line first), an empty text for none.
    /// `None` when that is not known (a message built by an earlier
    /// version); see [`Store::outgoing_footer`].
    pub footer: Option<&'a str>,
    /// The message to mark as answered or forwarded once this one was
    /// sent; `None` for mail that marks nothing.
    pub marks: Option<OriginalMark>,
    /// Its files as they were attached, where the message does not say it:
    /// kept until it was sent, for the draft it becomes when it is taken back.
    pub files: &'a [AttachedFile],
}

/// Columns selected for an [`OutboxItem`], in the order [`item_from_row`] reads them.
const ITEM_COLUMNS: &str = "id, account_id, mail_from, rcpt_to, subject, state, attempts, last_error, queued_at, \
     not_before, last_attempt, preview, scheduled, thread_anchor, original_id, original_mark, delivery_doubt, \
     handed_over, encrypt";

impl Store {
    /// Queue a message for sending.
    ///
    /// Inputs: the message with its envelope, the current time in Unix
    /// seconds and the undo-send delay in seconds. Returns the outbox id, or
    /// [`StoreError::NotFound`] when there are no recipients.
    pub fn enqueue_outgoing(&self, message: &NewOutgoing<'_>, now: i64, delay: i64) -> Result<OutboxId> {
        self.enqueue_outgoing_replacing(message, None, now, delay)
    }

    /// Queue a message for sending and delete the saved draft it was written
    /// in, in one transaction: either both happen or neither does.
    ///
    /// Inputs: the message with its envelope, the saved draft (or `None`;
    /// a draft that no longer exists is not an error), the current time in
    /// Unix seconds and the undo-send delay in seconds. The draft's
    /// attachment files go after the commit unless something else uses them;
    /// a failure to delete them is logged, not returned, since the message is
    /// queued by then and a caller that saw an error would queue it again.
    /// Returns the outbox id, or [`StoreError::NotFound`] when there are no
    /// recipients.
    pub fn enqueue_outgoing_replacing(
        &self,
        message: &NewOutgoing<'_>,
        draft: Option<DraftId>,
        now: i64,
        delay: i64,
    ) -> Result<OutboxId> {
        self.enqueue(message, draft.map(|draft| (draft, None)), now, now + delay, false)?
            .ok_or(StoreError::NotFound("draft"))
    }

    /// Queue the message built from one version of a saved draft and
    /// delete that draft, unless the draft was saved again meanwhile.
    ///
    /// Inputs: as [`Store::enqueue_outgoing_replacing`], with the saved
    /// draft and the revision and forward link the message was built
    /// from (what [`Store::draft_version`] gave; the link decides the
    /// message's conversation, and a link set to another value moves
    /// the revision on). Both are compared in the transaction that queues the message
    /// and deletes the draft. Returns the outbox id; `None`, with
    /// nothing queued and the draft as it is, when the draft is at
    /// another revision or has another link by now, or is gone; or
    /// [`StoreError::NotFound`] when there are no recipients.
    pub fn enqueue_outgoing_replacing_version(
        &self,
        message: &NewOutgoing<'_>,
        draft: DraftId,
        (revision, forward_of): (i64, Option<DocId>),
        now: i64,
        delay: i64,
    ) -> Result<Option<OutboxId>> {
        self.enqueue(message, Some((draft, Some((revision, forward_of)))), now, now + delay, false)
    }

    /// Queue a message to be sent at a time the user chose ("Send Later")
    /// and delete the saved draft it was written in, in one transaction.
    ///
    /// Inputs: the message with its envelope, the saved draft (or `None`),
    /// the current time and the time to send it, Unix seconds. A time in the
    /// past makes it due at once. The entry is marked scheduled. Otherwise
    /// as [`Store::enqueue_outgoing_replacing`]. Returns the outbox id, or
    /// [`StoreError::NotFound`] when there are no recipients.
    pub fn enqueue_outgoing_scheduled(
        &self,
        message: &NewOutgoing<'_>,
        draft: Option<DraftId>,
        now: i64,
        send_at: i64,
    ) -> Result<OutboxId> {
        self.enqueue(message, draft.map(|draft| (draft, None)), now, send_at, true)?
            .ok_or(StoreError::NotFound("draft"))
    }

    /// The body of [`Store::enqueue_outgoing_replacing`] and
    /// [`Store::enqueue_outgoing_scheduled`].
    ///
    /// Inputs: the message, the saved draft to delete (or `None`) with
    /// the revision and forward link it must still have (or `None` for
    /// whatever it has),
    /// the current time, the time before which it is not sent, Unix
    /// seconds, and whether that time is the user's choice. Returns the
    /// outbox id; `None`, with nothing queued or deleted, when the draft
    /// is not at the revision asked for; or [`StoreError::NotFound`] when
    /// there are no recipients.
    fn enqueue(
        &self,
        message: &NewOutgoing<'_>,
        draft: Option<(DraftId, Option<ReadAt>)>,
        now: i64,
        not_before: i64,
        scheduled: bool,
    ) -> Result<Option<OutboxId>> {
        Ok(self.enqueue_with(message, draft, now, not_before, scheduled, |_| Ok(()))?.map(|(id, ())| id))
    }

    /// As [`Store::enqueue`], with another change in the same transaction.
    ///
    /// Inputs: as [`Store::enqueue`], and the change, made once the message
    /// is queued: when it fails, nothing is queued or deleted. Returns the
    /// outbox id with what the change returned, otherwise as
    /// [`Store::enqueue`].
    pub(crate) fn enqueue_with<T>(
        &self,
        message: &NewOutgoing<'_>,
        draft: Option<(DraftId, Option<ReadAt>)>,
        now: i64,
        not_before: i64,
        scheduled: bool,
        also: impl FnOnce(&Transaction<'_>) -> Result<T>,
    ) -> Result<Option<(OutboxId, T)>> {
        let NewOutgoing {
            account,
            raw,
            mail_from,
            rcpt_to,
            subject,
            thread_anchor,
            preview,
            sign,
            encrypt,
            footer,
            marks,
            files,
        } = *message;
        if rcpt_to.is_empty() {
            return Err(StoreError::NotFound("recipient"));
        }
        let mut hashes = vec![self.blobs.put(raw)?];
        let attached: Vec<&Vec<u8>> = files.iter().filter_map(|file| file.data.as_ref()).collect();
        for data in &attached {
            hashes.push(self.blobs.put(data)?);
        }
        let hash = hashes[0];
        let queued = self.write(|tx| {
            if let Some((draft, Some(version))) = draft {
                // The message was built from that version: a draft saved
                // or linked again since holds something else, and stays.
                let now_at: Option<(i64, Option<i64>)> = tx
                    .query_row("SELECT revision, forward_of FROM draft WHERE id = ?1", [draft.0], |row| {
                        Ok((row.get(0)?, row.get(1)?))
                    })
                    .optional()?;
                if now_at.map(|(revision, link)| (revision, link.map(|id| id as DocId))) != Some(version) {
                    return Ok(None);
                }
            }
            self.blobs.put_hashed(&hash, raw)?;
            for (data, hash) in attached.iter().zip(&hashes[1..]) {
                self.blobs.put_hashed(hash, data)?;
            }
            tx.execute(
                "INSERT INTO outbox (account_id, content_hash, mail_from, rcpt_to, subject, not_before, queued_at,
                                     thread_anchor, preview, scheduled, date_on_send, sign, footer,
                                     original_id, original_mark, encrypt)
                 -- An original that is not stored (a message file opened from disk) has no row to name.
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?10, ?11, ?12,
                         (SELECT id FROM message WHERE id = ?13), ?14, ?15)",
                params![
                    account.0,
                    &hash.0[..],
                    mail_from,
                    rcpt_to.join("\n"),
                    subject,
                    not_before,
                    now,
                    thread_anchor,
                    preview,
                    scheduled,
                    sign.map(OutgoingSigning::as_str),
                    footer,
                    marks.and_then(|marks| marks.original).map(|id| id as i64),
                    marks.map(|marks| marks.mark.as_str()),
                    encrypt.map(OutgoingEncryption::as_str)
                ],
            )?;
            let id = OutboxId(tx.last_insert_rowid());
            keep_attached(tx, id, files)?;
            let replaced = match draft {
                Some((draft, _)) => delete_draft_rows(tx, draft)?.1,
                None => Vec::new(),
            };
            Ok(Some((id, replaced, also(tx)?)))
        });
        let (id, replaced, also) = match queued {
            Ok(Some(queued)) => queued,
            // Nothing was queued: its files go unless something else uses them.
            Ok(None) => {
                hashes.iter().for_each(|hash| self.discard_blob_if_unused(hash));
                return Ok(None);
            }
            Err(e) => {
                hashes.iter().for_each(|hash| self.discard_blob_if_unused(hash));
                return Err(e);
            }
        };
        for hash in replaced {
            self.discard_blob_if_unused(&hash);
        }
        Ok(Some((id, also)))
    }

    /// The signature the core put after a queued message's quoted
    /// original when it built the message.
    ///
    /// Input: the outbox id. Returns the block as written (`-- ` line
    /// first), an empty text for a message that got none, and `None` for
    /// a message queued before this was kept or one that is gone.
    pub fn outgoing_footer(&self, id: OutboxId) -> Result<Option<String>> {
        self.read(|conn| {
            Ok(conn
                .query_row("SELECT footer FROM outbox WHERE id = ?1", [id.0], |row| row.get(0))
                .optional()?
                .flatten())
        })
    }

    /// Cancel a queued message (undo send).
    ///
    /// Input: the outbox id. Returns true when the message was still queued
    /// (or failed) and is now gone, false when it is being sent or has
    /// already been sent. Its files go too unless something else uses them; a
    /// failure there is logged, since the message is gone by then.
    pub fn cancel_outgoing(&self, id: OutboxId) -> Result<bool> {
        let files = self.write(|tx| take_waiting(tx, id))?;
        files.iter().flatten().for_each(|hash| self.discard_stored_hash(hash));
        Ok(files.is_some())
    }

    /// One outbox entry.
    ///
    /// Input: its id. Returns the entry, or `None` when it is gone (sent and
    /// filed, or cancelled).
    pub fn outgoing(&self, id: OutboxId) -> Result<Option<OutboxItem>> {
        Ok(self.outbox_query("id = ?1", params![id.0])?.into_iter().next())
    }

    /// Take a waiting message out of the outbox and save it as a draft, in
    /// one transaction (Edit, and Cancel which moves it to Drafts).
    ///
    /// Inputs: the outbox id, the draft and the current time in Unix seconds.
    /// Returns the new draft's id, or
    /// `None` when the message is no longer queued or failed (being sent,
    /// sent or gone), in which case nothing is changed and no draft is left.
    /// Files left unused afterwards are deleted; a failure there is logged,
    /// not returned, as the outcome is committed by then.
    pub fn take_outgoing_as_draft(&self, id: OutboxId, taken: &TakenDraft<'_>, now: i64) -> Result<Option<DraftId>> {
        let TakenDraft { content, answers, signed, footer, sent_copies } = *taken;
        let files = content.attachments.iter().map(|file| &file.data);
        let files: Vec<&Vec<u8>> = files.chain(sent_copies.iter().map(|copy| &copy.data)).collect();
        let mut hashes = Vec::with_capacity(files.len());
        for data in &files {
            hashes.push(self.blobs.put(data)?);
        }
        let taken = self.write(|tx| {
            for (data, hash) in files.iter().zip(&hashes) {
                self.blobs.put_hashed(hash, data)?;
            }
            let (attached, copied) = hashes.split_at(content.attachments.len());
            let waiting: bool = tx.query_row(
                "SELECT EXISTS (SELECT 1 FROM outbox WHERE id = ?1 AND state IN ('queued', 'failed'))",
                [id.0],
                |row| row.get(0),
            )?;
            if !waiting {
                return Ok(None);
            }
            let (draft, _) = write_draft(tx, None, content, attached, now)?;
            keep_sent_copies(tx, draft, sent_copies, copied)?;
            // Before the row goes: the conversation it was queued in.
            let anchor: Option<String> =
                tx.query_row("SELECT thread_anchor FROM outbox WHERE id = ?1", [id.0], |row| row.get(0))?;
            // Before the row goes: Undo of Cancel queues the message as
            // it was to be signed, whatever the account says by then.
            crate::outgoing_signing::remember_cancelled_sign(tx, id, draft, signed)?;
            crate::outgoing_signing::remember_cancelled_footer(tx, draft, footer)?;
            let Some(sent) = take_waiting(tx, id)? else {
                return Ok(None);
            };
            match (answers, &anchor) {
                (Some(answered), _) => set_reply_target(tx, draft, content.account, answered)?,
                // Not a reply and yet in a conversation: a forward of that message.
                (None, Some(forwarded)) => set_forward_target(tx, draft, content.account, forwarded)?,
                (None, None) => {}
            }
            // The message answered or forwarded may not be stored any
            // more, and then neither link is set: the conversation
            // itself is kept for Undo.
            tx.execute("UPDATE draft SET cancelled_anchor = ?2 WHERE id = ?1", params![draft.0, anchor])?;
            Ok(Some((draft, sent)))
        });
        match taken {
            Ok(Some((draft, sent))) => {
                sent.iter().for_each(|hash| self.discard_stored_hash(hash));
                Ok(Some(draft))
            }
            Ok(None) => {
                for hash in &hashes {
                    self.discard_blob_if_unused(hash);
                }
                Ok(None)
            }
            Err(e) => {
                for hash in &hashes {
                    self.discard_blob_if_unused(hash);
                }
                Err(e)
            }
        }
    }

    /// Everything still waiting to go out, across accounts, newest first:
    /// queued messages, messages being sent and failed ones (sent ones that
    /// only await their copy in the Sent mailbox are left out).
    pub fn waiting_outgoing(&self) -> Result<Vec<OutboxItem>> {
        let mut items = self.outbox_query("state IN ('queued', 'sending', 'failed') AND ?1", params![true])?;
        items.reverse();
        Ok(items)
    }

    /// Put a queued or failed message at the front of the line: it becomes
    /// due at once and a permanent failure is cleared for another attempt.
    ///
    /// Input: the outbox id. A scheduled message is no longer scheduled. One
    /// the server may have already ([`OutboxItem::in_doubt`]) stays marked so.
    /// Returns false when the message is no longer waiting (being sent,
    /// already sent or cancelled).
    pub fn retry_outgoing(&self, id: OutboxId) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute(
                "UPDATE outbox SET state = 'queued', not_before = 0, scheduled = 0
                 WHERE id = ?1 AND state IN ('queued', 'failed')",
                [id.0],
            )? > 0)
        })
    }

    /// Send a queued message at the next delivery instead of at its time
    /// ("Send now" on a scheduled message, or on one inside its undo-send
    /// delay): it becomes due at once and is no longer scheduled.
    ///
    /// Input: the outbox id. A failed message is left alone (that is
    /// [`Store::retry_outgoing`]). Returns true when the message was queued
    /// and is now due, false when it is not queued (being sent, sent,
    /// failed or gone).
    pub fn send_outgoing_now(&self, id: OutboxId) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute(
                "UPDATE outbox SET not_before = 0, scheduled = 0 WHERE id = ?1 AND state = 'queued'",
                [id.0],
            )? > 0)
        })
    }

    /// The next time a queued message falls due, across accounts.
    ///
    /// Input: the current time, Unix seconds. Returns the earliest
    /// `not_before` after `now` among queued messages (scheduled ones and
    /// those inside their undo-send delay), or `None` when nothing waits for
    /// a time. The app sets its delivery timer by it.
    pub fn next_outgoing_due(&self, now: i64) -> Result<Option<i64>> {
        self.read(|conn| {
            Ok(conn.query_row(
                "SELECT min(not_before) FROM outbox WHERE state = 'queued' AND not_before > ?1",
                [now],
                |row| row.get(0),
            )?)
        })
    }

    /// Every outbox entry of an account, oldest first.
    pub fn outbox(&self, account: AccountId) -> Result<Vec<OutboxItem>> {
        self.outbox_query("account_id = ?1", params![account.0])
    }

    /// Queued messages of an account that are due, oldest first.
    ///
    /// Inputs: the account and the current time in Unix seconds. Messages
    /// still inside their undo-send delay are left out.
    pub fn due_outgoing(&self, account: AccountId, now: i64) -> Result<Vec<OutboxItem>> {
        self.outbox_query("account_id = ?1 AND state = 'queued' AND not_before <= ?2", params![account.0, now])
    }

    /// Claim a queued message for sending, so that only one send pass hands
    /// it to the SMTP server and Cancel and Edit no longer take it.
    ///
    /// Input: the outbox id. Returns true when this call moved it from
    /// queued to sending; false when it is not queued (cancelled, taken back
    /// as a draft, or claimed by another pass), and then it must not be sent.
    /// A scheduled message's time has come by then: the claim clears the
    /// mark, so a message that fails or is queued again reads as any other.
    pub fn claim_outgoing(&self, id: OutboxId) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute(
                "UPDATE outbox SET state = 'sending', scheduled = 0, handed_over = 0 WHERE id = ?1 AND state = 'queued'",
                [id.0],
            )? > 0)
        })
    }

    /// Note that the end of a message claimed with [`Store::claim_outgoing`]
    /// is about to go out: from now on the server may have it.
    ///
    /// Inputs: the outbox id and the attempts it had when it was claimed.
    /// Returns once that is on the disk. False, changing nothing, when the
    /// message is no longer being sent by that claim (its account was
    /// removed, or it was queued again as interrupted): the end must not go
    /// out then, since the message counts as not sent. Nor after an error.
    pub fn note_handed_over(&self, id: OutboxId, attempts: u32) -> Result<bool> {
        self.write_to_disk(|tx| {
            Ok(tx.execute(
                "UPDATE outbox SET handed_over = 1 WHERE id = ?1 AND state = 'sending' AND attempts = ?2",
                params![id.0, attempts],
            )? > 0)
        })
    }

    /// Settle the messages of an account that were left being sent by a send
    /// that never finished (the app crashed or was killed). One whose end was
    /// about to go out ([`Store::note_handed_over`]) becomes failed and stays
    /// in doubt ([`OutboxItem::in_doubt`]), with an error text starting with
    /// [`MAY_HAVE_BEEN_DELIVERED`]: it is not sent again by itself. Any other
    /// surely did not go out in that attempt, and is queued again.
    ///
    /// Input: the account. Call it only while holding the account's send
    /// lock, so no send of this process still owns such a message. Returns
    /// how many messages were parked as failed.
    pub fn recover_interrupted_outgoing(&self, account: AccountId) -> Result<usize> {
        let error = interrupted_error();
        self.write(|tx| {
            tx.execute(
                "UPDATE outbox SET state = 'queued', attempts = attempts + 1
                 WHERE account_id = ?1 AND state = 'sending' AND handed_over = 0",
                [account.0],
            )?;
            Ok(tx.execute(
                "UPDATE outbox SET state = 'failed', attempts = attempts + 1, last_error = ?2, delivery_doubt = 1,
                                   handed_over = 0, last_attempt = CAST(strftime('%s', 'now') AS INTEGER)
                 WHERE account_id = ?1 AND state = 'sending'",
                params![account.0, error],
            )?)
        })
    }

    /// Sent messages of an account still to be copied to the Sent mailbox.
    pub fn outgoing_awaiting_copy(&self, account: AccountId) -> Result<Vec<OutboxItem>> {
        self.outbox_query("account_id = ?1 AND state = 'sent'", params![account.0])
    }

    /// Read the raw bytes of an outbox entry.
    ///
    /// A message being sent can get another file meanwhile
    /// ([`Store::replace_outgoing_raw`]), and the old one is deleted: the
    /// new one is read then.
    ///
    /// Input: the outbox id. Returns the message, [`StoreError::NotFound`]
    /// for an entry that is not there (any more), or why its file cannot
    /// be read.
    pub fn outgoing_raw(&self, id: OutboxId) -> Result<Vec<u8>> {
        let mut hash = self.outgoing_hash(id)?;
        loop {
            match self.blobs.get(&hash) {
                Ok(raw) => return Ok(raw),
                Err(error) => {
                    let current = self.outgoing_hash(id)?;
                    if current == hash {
                        return Err(error);
                    }
                    hash = current;
                }
            }
        }
    }

    /// The content hash of an outbox entry's file.
    ///
    /// Input: the outbox id. Returns the hash, or [`StoreError::NotFound`].
    fn outgoing_hash(&self, id: OutboxId) -> Result<ContentHash> {
        let stored: Vec<u8> = self.read(|conn| {
            conn.query_row("SELECT content_hash FROM outbox WHERE id = ?1", [id.0], |row| row.get(0))
                .optional()?
                .ok_or(StoreError::NotFound("outbox entry"))
        })?;
        ContentHash::from_slice(&stored)
    }

    /// Whether a queued message's `Date` header is set again when it is
    /// handed to the server (one queued with "Send Later").
    ///
    /// Input: the outbox id. Returns false for an ordinary message and for
    /// an unknown id.
    pub fn outgoing_dated_on_send(&self, id: OutboxId) -> Result<bool> {
        self.read(|conn| {
            Ok(conn
                .query_row("SELECT date_on_send FROM outbox WHERE id = ?1", [id.0], |row| row.get(0))
                .optional()?
                .unwrap_or(false))
        })
    }

    /// Replace the raw bytes of a message claimed with
    /// [`Store::claim_outgoing`] (its `Date` set for the moment it goes
    /// out), so that the copy filed in Sent is the message that was sent.
    ///
    /// Inputs: the outbox id and the new bytes. The old file goes unless
    /// something else uses it. Returns false, changing nothing, when the
    /// message is not being sent.
    pub fn replace_outgoing_raw(&self, id: OutboxId, raw: &[u8]) -> Result<bool> {
        let hash = self.blobs.put(raw)?;
        let old: Option<Vec<u8>> = self.write(|tx| {
            self.blobs.put_hashed(&hash, raw)?;
            let old: Option<Vec<u8>> = tx
                .query_row("SELECT content_hash FROM outbox WHERE id = ?1 AND state = 'sending'", [id.0], |row| {
                    row.get(0)
                })
                .optional()?;
            if old.is_some() {
                tx.execute("UPDATE outbox SET content_hash = ?2 WHERE id = ?1", params![id.0, &hash.0[..]])?;
            }
            Ok(old)
        })?;
        match old {
            Some(old) => {
                if old[..] != hash.0[..] {
                    self.discard_stored_hash(&old);
                }
                Ok(true)
            }
            None => {
                self.discard_blob_if_unused(&hash);
                Ok(false)
            }
        }
    }

    /// Record that the SMTP server accepted a message claimed with
    /// [`Store::claim_outgoing`].
    ///
    /// Inputs: the outbox id and whether a copy must still be put in the Sent
    /// mailbox (false for servers such as Gmail that keep one themselves).
    /// Without a copy to make the entry is removed, and its file unless
    /// something else uses it (a failure to delete the file is logged, not
    /// returned: the message is recorded as sent by then). Returns false, changing
    /// nothing, when the message is not being sent (it was never claimed, or
    /// was parked by [`Store::recover_interrupted_outgoing`] meanwhile).
    pub fn mark_outgoing_sent(&self, id: OutboxId, needs_copy: bool) -> Result<bool> {
        let files = self.write(|tx| {
            if needs_copy {
                let sent = tx.execute(
                    "UPDATE outbox SET state = 'sent', last_error = NULL, delivery_doubt = 0, handed_over = 0
                     WHERE id = ?1 AND state = 'sending'",
                    [id.0],
                )? > 0;
                // It does not become a draft any more.
                return if sent { drop_attached(tx, id).map(Some) } else { Ok(None) };
            }
            delete_in_states(tx, id, &[OutboxState::Sending])
        })?;
        files.iter().flatten().for_each(|hash| self.discard_stored_hash(hash));
        Ok(files.is_some())
    }

    /// Remove an outbox entry whose work is done.
    ///
    /// Input: the outbox id. The raw file goes too unless a synced message
    /// uses the same bytes; a failure to delete it is logged, not returned,
    /// as the entry is gone by then. An unknown id is not an error.
    pub fn finish_outgoing(&self, id: OutboxId) -> Result<()> {
        let files = self.write(|tx| delete_in_states(tx, id, &OutboxState::ALL))?;
        files.iter().flatten().for_each(|hash| self.discard_stored_hash(hash));
        Ok(())
    }

    /// Record a failed attempt to send a message claimed with
    /// [`Store::claim_outgoing`], after which the server surely does not have
    /// it from this attempt.
    ///
    /// Inputs: the outbox id, the error text and whether the failure is
    /// permanent (the server refused the message: it becomes failed) or worth
    /// retrying (it is queued again). A message an earlier attempt left in
    /// doubt stays so, and its error keeps saying it. Returns false, changing
    /// nothing, when the message is not being sent.
    pub fn fail_outgoing(&self, id: OutboxId, error: &str, permanent: bool) -> Result<bool> {
        let state = if permanent { OutboxState::Failed } else { OutboxState::Queued };
        self.write(|tx| {
            let sql = format!(
                "UPDATE outbox SET attempts = attempts + 1, last_error = {ERROR_WITH_DOUBT}, state = ?4,
                                   handed_over = 0,
                                   last_attempt = CAST(strftime('%s', 'now') AS INTEGER)
                 WHERE id = ?1 AND state = 'sending'"
            );
            Ok(tx.execute(&sql, params![id.0, error, MAY_HAVE_BEEN_DELIVERED, state.as_str()])? > 0)
        })
    }

    /// Record an attempt to send a message claimed with
    /// [`Store::claim_outgoing`] that ended without the server's word after
    /// the server may have got it: it becomes failed and stays in doubt
    /// ([`OutboxItem::in_doubt`]), so it is not sent again by itself.
    ///
    /// Inputs: the outbox id and what happened, which is stored after
    /// [`MAY_HAVE_BEEN_DELIVERED`]. Returns false, changing nothing, when the
    /// message is not being sent.
    pub fn doubt_outgoing(&self, id: OutboxId, reason: &str) -> Result<bool> {
        self.write(|tx| {
            Ok(tx.execute(
                "UPDATE outbox SET attempts = attempts + 1, last_error = ?2, state = 'failed', delivery_doubt = 1,
                                   handed_over = 0, last_attempt = CAST(strftime('%s', 'now') AS INTEGER)
                 WHERE id = ?1 AND state = 'sending'",
                params![id.0, format!("{MAY_HAVE_BEEN_DELIVERED} {reason}")],
            )? > 0)
        })
    }

    /// Record a failure to reach the SMTP server on a queued message that
    /// was not claimed (no connection, login refused): it stays queued with
    /// the error, its attempt count and time, and is tried again later.
    ///
    /// Inputs: the outbox id and the error text, which keeps saying that the
    /// message is in doubt when it is. Returns false, changing nothing, when
    /// the message is not queued.
    pub fn defer_outgoing(&self, id: OutboxId, error: &str) -> Result<bool> {
        self.write(|tx| {
            let sql = format!(
                "UPDATE outbox SET attempts = attempts + 1, last_error = {ERROR_WITH_DOUBT},
                                   last_attempt = CAST(strftime('%s', 'now') AS INTEGER)
                 WHERE id = ?1 AND state = 'queued'"
            );
            Ok(tx.execute(&sql, params![id.0, error, MAY_HAVE_BEEN_DELIVERED])? > 0)
        })
    }

    /// Delete a stored file unless a message, an outbox entry or a draft
    /// attachment still uses it.
    ///
    /// Input: the content hash. The check and the delete happen under the
    /// write lock, and every writer makes sure its file is there under that
    /// lock before it commits a row that refers to it
    /// ([`crate::blobs::BlobStore::put_hashed`]): so a file is never deleted
    /// for a row that is being written, even one whose bytes were stored
    /// before this check. Never call it from inside [`Store::write`].
    /// Returns an error if the check or the delete fails.
    pub(crate) fn remove_blob_if_unused(&self, hash: &ContentHash) -> Result<()> {
        self.write(|tx| {
            let used: bool = tx.query_row(BLOB_IN_USE, [&hash.0[..]], |row| row.get(0))?;
            if !used {
                self.blobs.remove(hash)?;
            }
            Ok(())
        })
    }

    /// Delete a stored file that a committed change left unused, as
    /// [`Store::remove_blob_if_unused`], logging a failure instead of
    /// returning it.
    ///
    /// Input: the content hash. For cleanup after a commit: the change is
    /// done by then, and an error would make the caller think it was not
    /// (and, say, queue a message again). A file that cannot be deleted just
    /// stays behind; nothing collects such files later, but the same bytes
    /// stored again reuse it.
    pub(crate) fn discard_blob_if_unused(&self, hash: &ContentHash) {
        if let Err(e) = self.remove_blob_if_unused(hash) {
            tracing::warn!(file = hash.to_hex(), error = %e, "could not delete an unused file; it stays behind");
        }
    }

    /// [`Store::discard_blob_if_unused`] for a content hash as read from the
    /// database.
    ///
    /// Input: the stored hash bytes. One of the wrong length is logged and
    /// left alone.
    pub(crate) fn discard_stored_hash(&self, stored: &[u8]) {
        match ContentHash::from_slice(stored) {
            Ok(hash) => self.discard_blob_if_unused(&hash),
            Err(e) => tracing::warn!(error = %e, "a removed row had an unreadable file hash"),
        }
    }

    /// Read an account's outbox whole, in the transaction that deletes it.
    ///
    /// Inputs: the transaction and the account. Returns every entry, oldest
    /// first. A file that cannot be read is logged, as is a damaged row, which
    /// is left out: neither may keep the account from being removed.
    pub(crate) fn outgoing_to_remove(
        &self,
        tx: &rusqlite::Transaction<'_>,
        account: AccountId,
    ) -> Result<Vec<RemovedOutgoing>> {
        let sql = format!("SELECT {ITEM_COLUMNS} FROM outbox WHERE account_id = ?1 ORDER BY id");
        let items = tx.prepare(&sql)?.query_map([account.0], item_from_row)?.collect::<rusqlite::Result<Vec<_>>>()?;
        let mut stmt = tx.prepare("SELECT content_hash, footer FROM outbox WHERE id = ?1")?;
        items
            .into_iter()
            .filter_map(|item| {
                item.inspect_err(|e| tracing::warn!(error = %e, "a removed account had a damaged outbox entry")).ok()
            })
            .map(|item| {
                let (hash, footer): (Vec<u8>, Option<String>) =
                    stmt.query_row([item.id.0], |row| Ok((row.get(0)?, row.get(1)?)))?;
                let raw = match ContentHash::from_slice(&hash).and_then(|hash| self.blobs.get(&hash)) {
                    Ok(raw) => Some(raw),
                    Err(e) => {
                        tracing::warn!(outbox = item.id.0, error = %e, "could not read a message of a removed account");
                        None
                    }
                };
                let files = self.outgoing_files_in(tx, item.id)?;
                Ok(RemovedOutgoing { item, raw, footer, files })
            })
            .collect()
    }

    /// Select outbox entries matching a condition, oldest first.
    ///
    /// Inputs: an SQL condition over the `outbox` table and its parameters.
    /// Returns the entries.
    pub(crate) fn outbox_query(&self, condition: &str, params: impl rusqlite::Params) -> Result<Vec<OutboxItem>> {
        self.read(|conn| {
            let sql = format!("SELECT {ITEM_COLUMNS} FROM outbox WHERE {condition} ORDER BY id");
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt.query_map(params, item_from_row)?.collect::<rusqlite::Result<Vec<_>>>()?;
            rows.into_iter().collect()
        })
    }
}

/// Delete an outbox entry that is still waiting (queued or failed), in a
/// transaction.
///
/// Inputs: the transaction and the outbox id. Returns the content hashes of
/// its files (to remove after the commit when unused), or `None` when
/// it is not waiting (being sent, sent or gone) and nothing was deleted.
pub(crate) fn take_waiting(tx: &Transaction<'_>, id: OutboxId) -> Result<Option<Vec<Vec<u8>>>> {
    delete_in_states(tx, id, &[OutboxState::Queued, OutboxState::Failed])
}

/// Delete an outbox entry that is in one of some states, in a transaction.
///
/// Inputs: the transaction, the outbox id and the states. Returns the content
/// hashes of its raw message and of its files as attached, or `None`
/// when it is in another state or gone, and nothing was deleted.
fn delete_in_states(tx: &Transaction<'_>, id: OutboxId, states: &[OutboxState]) -> Result<Option<Vec<Vec<u8>>>> {
    let entry: Option<(Vec<u8>, String)> = tx
        .query_row("SELECT content_hash, state FROM outbox WHERE id = ?1", [id.0], |row| Ok((row.get(0)?, row.get(1)?)))
        .optional()?;
    let Some((message, _)) = entry.filter(|(_, state)| states.iter().any(|one| one.as_str() == state)) else {
        return Ok(None);
    };
    let mut files = vec![message];
    files.extend(drop_attached(tx, id)?);
    tx.execute("DELETE FROM outbox WHERE id = ?1", [id.0])?;
    Ok(Some(files))
}

/// Build an [`OutboxItem`] from a row selected with [`ITEM_COLUMNS`].
///
/// Input: the row. Returns the entry; the inner error reports an unknown
/// state or mark.
fn item_from_row(row: &Row<'_>) -> rusqlite::Result<Result<OutboxItem>> {
    let state = match OutboxState::parse(&row.get::<_, String>(5)?) {
        Ok(state) => state,
        Err(e) => return Ok(Err(e)),
    };
    let marks = match row.get::<_, Option<String>>(15)?.map(|name| SentMark::parse(&name)).transpose() {
        Ok(None) => None,
        Ok(Some(mark)) => Some(OriginalMark { original: row.get::<_, Option<i64>>(14)?.map(|id| id as DocId), mark }),
        Err(e) => return Ok(Err(e)),
    };
    let encrypt = match row.get::<_, Option<String>>(18)?.map(|name| OutgoingEncryption::parse(&name)).transpose() {
        Ok(encrypt) => encrypt,
        Err(e) => return Ok(Err(e)),
    };
    Ok(Ok(OutboxItem {
        id: OutboxId(row.get(0)?),
        account: AccountId(row.get(1)?),
        mail_from: row.get(2)?,
        rcpt_to: row.get::<_, String>(3)?.lines().map(String::from).collect(),
        subject: row.get(4)?,
        state,
        attempts: row.get(6)?,
        last_error: row.get(7)?,
        queued_at: row.get(8)?,
        not_before: row.get(9)?,
        last_attempt: row.get(10)?,
        preview: row.get(11)?,
        scheduled: row.get(12)?,
        thread_anchor: row.get(13)?,
        marks,
        in_doubt: row.get(16)?,
        handed_over: row.get(17)?,
        encrypt,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A queue whose draft cannot be deleted leaves both the draft and the
    /// outbox as they were.
    #[test]
    fn queuing_fails_as_a_whole_when_the_draft_cannot_be_deleted() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let content = DraftContent {
            account,
            from: None,
            to: vec!["a@x.io".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Hi".into(),
            markdown: "Hello".into(),
            in_reply_to: None,
            quoted: None,
            attachments: Vec::new(),
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        };
        let draft = store.save_draft(None, &content, 1).unwrap();
        store
            .write(|tx| {
                tx.execute_batch(
                    "CREATE TEMP TRIGGER refuse_draft_delete BEFORE DELETE ON draft
                     BEGIN SELECT RAISE(ABORT, 'simulated failure'); END;",
                )?;
                Ok(())
            })
            .unwrap();
        let rcpt = vec!["a@x.io".to_string()];
        let message = NewOutgoing {
            account,
            raw: b"queued once",
            mail_from: "me@example.com",
            rcpt_to: &rcpt,
            subject: "Hi",
            thread_anchor: None,
            preview: "",
            encrypt: None,
            sign: None,
            footer: None,
            marks: None,
            files: &[],
        };
        assert!(store.enqueue_outgoing_replacing(&message, Some(draft), 0, 0).is_err());
        assert!(store.outbox(account).unwrap().is_empty(), "nothing is queued");
        assert_eq!(store.draft(draft).unwrap().subject, "Hi", "the draft is kept");
    }

    /// A file is not deleted as unused while a row that refers to it is
    /// being written: the check waits for that write to commit.
    #[test]
    fn a_file_is_kept_for_a_row_that_is_being_written() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let hash = store.blobs.put(b"stored before its row").unwrap();
        let (checked, was_checked) = std::sync::mpsc::channel();
        std::thread::scope(|scope| {
            store
                .write(|tx| {
                    tx.execute(
                        "INSERT INTO outbox (account_id, content_hash, mail_from, rcpt_to, not_before)
                         VALUES (?1, ?2, 'me@example.com', 'a@x.io', 0)",
                        params![account.0, &hash.0[..]],
                    )?;
                    let store = &store;
                    scope.spawn(move || {
                        store.remove_blob_if_unused(&hash).unwrap();
                        checked.send(()).unwrap();
                    });
                    let early = was_checked.recv_timeout(std::time::Duration::from_millis(300)).is_ok();
                    assert!(!early, "the check did not wait for the row being written");
                    Ok(())
                })
                .unwrap();
        });
        assert_eq!(store.blobs.get(&hash).unwrap(), b"stored before its row");
    }
}
