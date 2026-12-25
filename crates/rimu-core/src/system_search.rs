//! The feed for the operating system's search (Spotlight on macOS).
//!
//! The app asks for batches of messages to hand to the system's index and
//! for the ids the index must drop; the store keeps the books (see
//! `rimu_store`'s `system_search` module and "System search" in
//! `docs/architecture.md`).

use rimu_mime::{no_extract, parse_message};
use rimu_model::{Address, DocId};
use rimu_store::{MessageFile, ThreadId};

use crate::{Core, Result};

/// One message as the system's search should know it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SystemSearchDoc {
    /// The message id.
    pub doc_id: DocId,
    /// Its conversation.
    pub thread: ThreadId,
    /// The address of the account that holds it.
    pub account: String,
    /// `Date` header as Unix seconds.
    pub date: Option<i64>,
    /// Subject.
    pub subject: String,
    /// Senders.
    pub from: Vec<Address>,
    /// `To` and `Cc` recipients, in that order.
    pub recipients: Vec<Address>,
    /// Start of the body, for the result's second line.
    pub preview: String,
    /// The body as plain text (capped by the parser); empty when the stored
    /// bytes could not be read.
    pub text: String,
}

impl Core {
    /// The token of the system index this store feeds, if any.
    pub fn system_search_token(&self) -> Result<Option<String>> {
        Ok(self.store.system_search_token()?)
    }

    /// Start the feed over after the system's index was emptied.
    ///
    /// Input: the token of the index fed from now on, or `None` when the
    /// feed is switched off. Every message waits again.
    pub fn reset_system_search(&self, token: Option<&str>) -> Result<()> {
        Ok(self.store.reset_system_search(token)?)
    }

    /// The next messages to hand to the system's index, newest first.
    ///
    /// Input: the maximum number of messages. Mail only in Trash or Junk and
    /// drafts are left out, and so is mail whose text is withheld until it is
    /// known what may be shown of it. Each message is read from its raw file;
    /// one that cannot be read, holds another message or cannot be parsed is
    /// returned with what the store knows
    /// (subject, sender, preview), so the queue always drains. Returns the
    /// documents; empty when nothing waits. Call
    /// [`Core::mark_system_search_listed`] once the system accepted them.
    pub fn system_search_batch(&self, limit: usize) -> Result<Vec<SystemSearchDoc>> {
        let ids = self.store.system_search_waiting(limit)?;
        let mut docs = Vec::with_capacity(ids.len());
        for summary in self.store.summaries(&ids)? {
            let account = self.store.account(self.store.message_account(summary.doc_id)?)?.email;
            let parsed = match self.store.message_file(summary.doc_id) {
                Ok(MessageFile::Read(raw)) => parse_message(&raw, &no_extract),
                Ok(MessageFile::Purged | MessageFile::Unreadable) | Err(_) => None,
            };
            let doc = match parsed {
                Some(parsed) => SystemSearchDoc {
                    doc_id: summary.doc_id,
                    thread: summary.thread,
                    account,
                    date: summary.date,
                    subject: parsed.subject,
                    from: parsed.from,
                    recipients: parsed.to.into_iter().chain(parsed.cc).collect(),
                    preview: summary.preview,
                    text: parsed.body_text,
                },
                None => SystemSearchDoc {
                    doc_id: summary.doc_id,
                    thread: summary.thread,
                    account,
                    date: summary.date,
                    subject: summary.subject,
                    from: vec![Address { name: summary.from_name, email: summary.from_email }],
                    recipients: Vec::new(),
                    preview: summary.preview,
                    text: String::new(),
                },
            };
            docs.push(doc);
        }
        Ok(docs)
    }

    /// Record that the system's index took messages in.
    ///
    /// Input: the ids of a batch from [`Core::system_search_batch`].
    pub fn mark_system_search_listed(&self, ids: &[DocId]) -> Result<()> {
        Ok(self.store.mark_system_search_listed(ids)?)
    }

    /// The next messages the system's index must drop: deleted mail, mail of
    /// a removed account, mail now only in Trash, Junk or Drafts, and
    /// encrypted mail whose stored content was replaced
    /// ([`Core::relist_encrypted_mail`]), which waits again afterwards.
    ///
    /// Input: the maximum number of ids. Returns the ids; empty when the
    /// index is up to date. Call [`Core::forget_system_search_removed`] once
    /// the system dropped them.
    pub fn system_search_removed(&self, limit: usize) -> Result<Vec<DocId>> {
        self.store.withdraw_hidden_from_system_search()?;
        Ok(self.store.system_search_removed(limit)?)
    }

    /// Record that the system's index dropped messages.
    ///
    /// Input: the ids returned by [`Core::system_search_removed`].
    pub fn forget_system_search_removed(&self, ids: &[DocId]) -> Result<()> {
        Ok(self.store.forget_system_search_removed(ids)?)
    }
}
