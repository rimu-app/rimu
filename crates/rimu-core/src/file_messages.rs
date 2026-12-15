//! Messages opened from a file: an `.eml` the app shows in a message window
//! without adding it to the store or to any account.
//!
//! The bytes live in memory under ids of their own, from
//! [`FILE_MESSAGE_BASE`] up, so they never meet a store id (an SQLite rowid)
//! and still fit an `i64`. Every reading path loads its bytes through
//! [`Core::raw_message`], which looks in this table first, and the parts
//! that need a mailbox or an account (the remote content rule, invitations,
//! unsubscribing, the account to answer from) treat a file message as mail
//! nobody vouches for. A saved draft answering a file message cannot name
//! it in the store (its `in_reply_to` and `forward_of` columns refer to
//! stored messages), so that link is kept here, in memory, for as long as
//! the app runs.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use rimu_mime::{header_list, no_extract, parse_message, HeaderField};
use rimu_model::{Address, DocId};
use rimu_store::{AccountId, DraftContent, DraftId, DraftSummary, StoreError};

use crate::error::{CoreError, Result};
use crate::Core;

/// The first id given to a message opened from a file. Store ids are SQLite
/// rowids, far below this; file ids count up from here and stay below
/// `i64::MAX`.
pub const FILE_MESSAGE_BASE: DocId = 1 << 62;

/// Header fields of which a file must have at least one to count as a
/// message, compared ignoring case.
const MESSAGE_FIELDS: [&str; 6] = ["from", "to", "subject", "date", "message-id", "received"];

/// What a list row needs of a message opened from a file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileMessage {
    /// The id the message is read by while it is open (from
    /// [`FILE_MESSAGE_BASE`] up).
    pub doc_id: DocId,
    /// The `Date` header as Unix seconds, if it parses.
    pub date: Option<i64>,
    /// The decoded subject, trimmed.
    pub subject: String,
    /// The display name of the first `From` address.
    pub from_name: Option<String>,
    /// The first `From` address, lower-cased.
    pub from_email: Option<String>,
    /// The start of the body, made as for stored mail.
    pub preview: String,
    /// Whether the message has regular (not inline) attachments.
    pub has_attachments: bool,
}

/// The stored messages a saved draft would name if they were in the store.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
struct FileDraftLink {
    /// The file message the draft answers.
    reply_to: Option<DocId>,
    /// The file message the draft forwards.
    forward_of: Option<DocId>,
}

/// The core's table of messages opened from files.
#[derive(Debug)]
pub(crate) struct FileMessages {
    /// The bytes of each open file message.
    bytes: Mutex<HashMap<DocId, Arc<Vec<u8>>>>,
    /// The id the next opened file gets.
    next_id: AtomicU64,
    /// Saved drafts that answer or forward a file message.
    draft_links: Mutex<HashMap<DraftId, FileDraftLink>>,
}

impl Default for FileMessages {
    /// An empty table whose first id is [`FILE_MESSAGE_BASE`].
    fn default() -> Self {
        Self {
            bytes: Mutex::new(HashMap::new()),
            next_id: AtomicU64::new(FILE_MESSAGE_BASE),
            draft_links: Mutex::new(HashMap::new()),
        }
    }
}

/// Lock a mutex, taking the data over from a thread that panicked with it.
///
/// Input: the mutex. Returns the guard.
fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Whether an id is in the range given to messages opened from files.
///
/// Input: a message id. Returns true from [`FILE_MESSAGE_BASE`] up, whether
/// or not that file is still open.
pub(crate) fn is_file_id(doc_id: DocId) -> bool {
    doc_id >= FILE_MESSAGE_BASE
}

/// The conversation id a list row of a file message carries: the id made
/// negative, so it is unique per opened file and matches no stored
/// conversation.
///
/// Input: the file message's id. Returns the thread id.
pub fn file_thread_id(doc_id: DocId) -> i64 {
    -(doc_id as i64)
}

/// The error reading a message that does not exist gives, the same for a
/// closed file as for a stored message that is gone.
fn message_not_found() -> CoreError {
    CoreError::Store(StoreError::NotFound("message"))
}

impl Core {
    /// Open a message from a file, to show it without storing it.
    ///
    /// Input: the file's bytes. They count as a message when they parse and
    /// their header block has at least one `From`, `To`, `Subject`, `Date`,
    /// `Message-ID` or `Received` field (any letter case). Nothing is added
    /// to the store or the search index; the bytes are kept in memory until
    /// [`Core::close_message_file`]. Returns what a list row shows, with
    /// the id to read the message by, or [`CoreError::NotAMessage`].
    pub fn open_message_file(&self, raw: Vec<u8>) -> Result<FileMessage> {
        let parsed = parse_message(&raw, &no_extract).ok_or(CoreError::NotAMessage)?;
        let has_message_field = header_list(&raw)
            .iter()
            .any(|field| MESSAGE_FIELDS.iter().any(|name| field.name.eq_ignore_ascii_case(name)));
        if !has_message_field {
            return Err(CoreError::NotAMessage);
        }
        let doc_id = self.files.next_id.fetch_add(1, Ordering::SeqCst);
        lock(&self.files.bytes).insert(doc_id, Arc::new(raw));
        let sender = parsed.from.first();
        Ok(FileMessage {
            doc_id,
            date: parsed.date,
            subject: parsed.subject.clone(),
            from_name: sender.and_then(|address| address.name.clone()),
            from_email: sender.and_then(|address| address.email.clone()),
            preview: parsed.preview.clone(),
            has_attachments: parsed.attachments.iter().any(|attachment| !attachment.inline),
        })
    }

    /// Whether a message id belongs to a message opened from a file.
    ///
    /// Input: the id. Returns true for every id in the file range, also
    /// after the file was closed; false for stored messages.
    pub fn is_file_message(&self, doc_id: DocId) -> bool {
        is_file_id(doc_id)
    }

    /// Forget a message opened from a file.
    ///
    /// Input: its id. Its bytes are dropped; reading it afterwards fails as
    /// for a message that is gone. An unknown id, or a store id, is left
    /// alone.
    pub fn close_message_file(&self, doc_id: DocId) {
        lock(&self.files.bytes).remove(&doc_id);
    }

    /// The raw bytes of a message, opened from a file or stored.
    ///
    /// Input: the id. A file message is read from memory, any other from
    /// the store. Returns the bytes, or the store's not-found error for a
    /// message that is not there (a closed file included).
    pub fn raw_message(&self, doc_id: DocId) -> Result<Vec<u8>> {
        if is_file_id(doc_id) {
            return self.file_bytes(doc_id).map(|bytes| bytes.as_ref().clone()).ok_or_else(message_not_found);
        }
        Ok(self.store().raw_message(doc_id)?)
    }

    /// Every field of a message's header block, as it arrived.
    ///
    /// Input: the id of a stored or file message. Returns the fields in file
    /// order (see [`rimu_mime::header_list`]), or the not-found error.
    pub fn message_headers(&self, doc_id: DocId) -> Result<Vec<HeaderField>> {
        Ok(header_list(&self.raw_message(doc_id)?))
    }

    /// The bytes of an open file message.
    ///
    /// Input: the id. Returns them, or `None` when no such file is open.
    fn file_bytes(&self, doc_id: DocId) -> Option<Arc<Vec<u8>>> {
        lock(&self.files.bytes).get(&doc_id).cloned()
    }

    /// Whether a file message is open.
    ///
    /// Input: the id. Returns true while its bytes are kept.
    pub(crate) fn file_is_open(&self, doc_id: DocId) -> bool {
        lock(&self.files.bytes).contains_key(&doc_id)
    }

    /// The account that answers or forwards a message.
    ///
    /// Inputs: the message and its `To` and `Cc` addresses. A stored message
    /// is answered from its own account. A file message is answered from
    /// the first account (in the store's order) one of whose own addresses
    /// it was sent to, else from the first account. Returns the account,
    /// or a not-found error when there is none.
    pub(crate) fn answering_account<'a>(
        &self,
        doc_id: DocId,
        recipients: impl Iterator<Item = &'a Address> + Clone,
    ) -> Result<AccountId> {
        if !is_file_id(doc_id) {
            return Ok(self.store().message_account(doc_id)?);
        }
        let accounts = self.store().accounts()?;
        for account in &accounts {
            let mine = self.own_addresses(account.id)?;
            let addressed = recipients.clone().filter_map(|address| address.email.as_deref()).any(|email| {
                let email = email.trim().to_lowercase();
                mine.contains(&email)
            });
            if addressed {
                return Ok(account.id);
            }
        }
        accounts.first().map(|account| account.id).ok_or(CoreError::Store(StoreError::NotFound("account")))
    }

    /// Save a draft, keeping a link to a file message it answers.
    ///
    /// Inputs: as [`rimu_store::Store::save_draft`]. When the draft answers
    /// a file message, the store gets it without `in_reply_to` (that column
    /// names stored messages only) and the link is kept in memory, so
    /// [`Core::draft`] gives it back while the app runs; a draft answering
    /// a stored message, or nothing, drops a link kept before. Returns the
    /// draft id or the store's error.
    pub fn save_draft(&self, id: Option<DraftId>, content: &DraftContent, now: i64) -> Result<DraftId> {
        let file_reply = content.in_reply_to.filter(|doc_id| is_file_id(*doc_id));
        let saved = match file_reply {
            Some(_) => {
                let stored = DraftContent { in_reply_to: None, ..content.clone() };
                self.store().save_draft(id, &stored, now)?
            }
            None => self.store().save_draft(id, content, now)?,
        };
        self.update_draft_link(saved, |link| link.reply_to = file_reply);
        Ok(saved)
    }

    /// Load a saved draft, with the file message it answers.
    ///
    /// Input: the draft id. Returns the store's draft, whose `in_reply_to`
    /// is the file message it answers when that link was kept and the file
    /// is still open; or [`StoreError::NotFound`].
    pub fn draft(&self, id: DraftId) -> Result<DraftContent> {
        let mut content = self.store().draft(id)?;
        if content.in_reply_to.is_none() {
            content.in_reply_to = self.draft_reply_file(id);
        }
        Ok(content)
    }

    /// Record which message a forward draft was started from, a file
    /// message included.
    ///
    /// Inputs: the draft and the message, or `None` to clear the link. A
    /// file message is kept in memory and the store's link is cleared; a
    /// stored one goes to the store as in
    /// [`rimu_store::Store::set_draft_forward_of`]. Returns
    /// [`StoreError::NotFound`] when the draft does not exist.
    pub fn set_draft_forward_of(&self, draft: DraftId, message: Option<DocId>) -> Result<()> {
        let file = message.filter(|doc_id| is_file_id(*doc_id));
        self.store().set_draft_forward_of(draft, message.filter(|doc_id| !is_file_id(*doc_id)))?;
        self.update_draft_link(draft, |link| link.forward_of = file);
        Ok(())
    }

    /// The file message a saved draft forwards.
    ///
    /// Input: the draft id. Returns the file message while it is open,
    /// `None` otherwise (the store's link is read with [`Core::drafts`]).
    pub fn draft_forward_of_file(&self, draft: DraftId) -> Option<DocId> {
        self.linked_file(draft, |link| link.forward_of)
    }

    /// The file message a saved draft answers.
    ///
    /// Input: the draft id. Returns the file message while it is open,
    /// `None` otherwise.
    pub(crate) fn draft_reply_file(&self, draft: DraftId) -> Option<DocId> {
        self.linked_file(draft, |link| link.reply_to)
    }

    /// Saved drafts, most recently edited first, with their links to open
    /// file messages.
    ///
    /// Returns the store's list; a draft that answers or forwards a file
    /// message still open names it, with [`file_thread_id`] as its
    /// conversation.
    pub fn drafts(&self) -> Result<Vec<DraftSummary>> {
        let mut drafts = self.store().drafts()?;
        for draft in &mut drafts {
            if draft.in_reply_to.is_none() {
                if let Some(file) = self.draft_reply_file(draft.id) {
                    draft.in_reply_to = Some(file);
                    draft.reply_thread = Some(file_thread_id(file));
                }
            }
            if draft.forward_of.is_none() {
                if let Some(file) = self.draft_forward_of_file(draft.id) {
                    draft.forward_of = Some(file);
                    draft.forward_thread = Some(file_thread_id(file));
                }
            }
        }
        Ok(drafts)
    }

    /// Change the file links kept for a draft.
    ///
    /// Inputs: the draft and the change. A draft left with no link is
    /// forgotten.
    fn update_draft_link(&self, draft: DraftId, change: impl FnOnce(&mut FileDraftLink)) {
        let mut links = lock(&self.files.draft_links);
        let link = links.entry(draft).or_default();
        change(link);
        if *link == FileDraftLink::default() {
            links.remove(&draft);
        }
    }

    /// One of a draft's file links, if that file is still open.
    ///
    /// Inputs: the draft and which link to read. Returns the file message.
    fn linked_file(&self, draft: DraftId, which: impl FnOnce(&FileDraftLink) -> Option<DocId>) -> Option<DocId> {
        let file = lock(&self.files.draft_links).get(&draft).and_then(which)?;
        self.file_is_open(file).then_some(file)
    }
}
