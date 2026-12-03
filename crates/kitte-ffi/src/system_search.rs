//! The feed for the operating system's search (Spotlight on macOS) across
//! the bridge.
//!
//! The app pulls batches of messages to hand to the system's index and the
//! ids the index must drop, and reports back what the system took. See
//! "System search" in `docs/architecture.md`.

use kitte_core::SystemSearchDoc;

use crate::types::{MessageRow, Person};
use crate::{Result, Kitte};

/// One message as the system's search should know it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SystemSearchMessage {
    /// Message id.
    pub id: u64,
    /// Conversation id.
    pub thread_id: i64,
    /// The address of the account that holds it.
    pub account: String,
    /// `Date` header as Unix seconds.
    pub date: Option<i64>,
    /// Subject.
    pub subject: String,
    /// Senders.
    pub from: Vec<Person>,
    /// `To` and `Cc` recipients.
    pub recipients: Vec<Person>,
    /// Start of the body.
    pub preview: String,
    /// The body as plain text.
    pub text: String,
}

impl From<SystemSearchDoc> for SystemSearchMessage {
    /// Convert a core document.
    fn from(doc: SystemSearchDoc) -> Self {
        Self {
            id: doc.doc_id,
            thread_id: doc.thread.0,
            account: doc.account,
            date: doc.date,
            subject: doc.subject,
            from: doc.from.into_iter().map(Person::from).collect(),
            recipients: doc.recipients.into_iter().map(Person::from).collect(),
            preview: doc.preview,
            text: doc.text,
        }
    }
}

#[uniffi::export]
impl Kitte {
    /// The token of the system index this store feeds, if any.
    ///
    /// The app keeps the same token inside the system's index; when the two
    /// differ, the index is emptied and the feed reset.
    pub fn system_search_token(&self) -> Result<Option<String>> {
        Ok(self.core.system_search_token()?)
    }

    /// Start the feed over after the system's index was emptied.
    ///
    /// Input: the token of the index fed from now on, or `None` when the
    /// feed is switched off. Every message waits again.
    pub fn reset_system_search(&self, token: Option<String>) -> Result<()> {
        Ok(self.core.reset_system_search(token.as_deref())?)
    }

    /// The next messages to hand to the system's index, newest first.
    ///
    /// Input: the maximum number of messages. Mail only in Trash or Junk and
    /// drafts are left out. Returns the messages; empty when nothing waits.
    /// Call [`Kitte::mark_system_search_listed`] once the system took them.
    pub fn system_search_batch(&self, limit: u32) -> Result<Vec<SystemSearchMessage>> {
        Ok(self.core.system_search_batch(limit as usize)?.into_iter().map(SystemSearchMessage::from).collect())
    }

    /// Record that the system's index took messages in.
    ///
    /// Input: the ids of a batch from [`Kitte::system_search_batch`].
    pub fn mark_system_search_listed(&self, message_ids: Vec<u64>) -> Result<()> {
        Ok(self.core.mark_system_search_listed(&message_ids)?)
    }

    /// The next messages the system's index must drop: deleted mail, mail of
    /// a removed account, and mail now only in Trash, Junk or Drafts.
    ///
    /// Input: the maximum number of ids. Returns the ids; empty when the
    /// index is up to date. Call [`Kitte::forget_system_search_removed`]
    /// once the system dropped them.
    pub fn system_search_removed(&self, limit: u32) -> Result<Vec<u64>> {
        Ok(self.core.system_search_removed(limit as usize)?)
    }

    /// Record that the system's index dropped messages.
    ///
    /// Input: the ids returned by [`Kitte::system_search_removed`].
    pub fn forget_system_search_removed(&self, message_ids: Vec<u64>) -> Result<()> {
        Ok(self.core.forget_system_search_removed(&message_ids)?)
    }

    /// One message as a list row, to open it from outside a list (a result
    /// picked in the system's search).
    ///
    /// Input: the message id. Returns the row with the mailbox to act on,
    /// or `None` when the message is no longer stored.
    pub fn message_row(&self, message_id: u64) -> Result<Option<MessageRow>> {
        let Some(summary) = self.core.store().summaries(&[message_id])?.into_iter().next() else {
            return Ok(None);
        };
        let mailbox_id = self.core.default_mailbox(message_id)?.map(|m| m.0);
        Ok(Some(MessageRow { mailbox_id, ..MessageRow::from(summary) }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use kitte_store::{Flags, Location, MailboxRole};

    #[test]
    fn the_feed_and_single_rows_cross_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let kitte = Kitte::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = kitte.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let raw = b"Message-ID: <1@x>\r\nFrom: Anna <anna@example.com>\r\nTo: me@example.com\r\nCc: Bo <bo@example.com>\r\nSubject: Invoice\r\n\r\nPlease pay.\r\n";
        kitte.core.ingest(&Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None }, raw).unwrap();

        assert_eq!(kitte.system_search_token().unwrap(), None);
        kitte.reset_system_search(Some("t".into())).unwrap();
        assert_eq!(kitte.system_search_token().unwrap().as_deref(), Some("t"));

        let batch = kitte.system_search_batch(10).unwrap();
        assert_eq!(batch.len(), 1);
        let message = &batch[0];
        assert_eq!((message.subject.as_str(), message.account.as_str()), ("Invoice", "me@example.com"));
        assert_eq!(message.from, vec![Person { name: Some("Anna".into()), email: "anna@example.com".into() }]);
        assert_eq!(message.recipients.len(), 2);
        assert!(message.text.contains("Please pay."));

        kitte.mark_system_search_listed(vec![message.id]).unwrap();
        assert!(kitte.system_search_batch(10).unwrap().is_empty());

        let row = kitte.message_row(message.id).unwrap().unwrap();
        assert_eq!(
            (row.thread_id, row.mailbox_id, row.subject.as_str()),
            (message.thread_id, Some(inbox.0), "Invoice")
        );
        assert_eq!(kitte.message_row(999).unwrap(), None);

        kitte.remove_account(account.0).unwrap();
        assert_eq!(kitte.system_search_removed(10).unwrap(), vec![message.id]);
        kitte.forget_system_search_removed(vec![message.id]).unwrap();
        assert!(kitte.system_search_removed(10).unwrap().is_empty());

        kitte.reset_system_search(None).unwrap();
        assert_eq!(kitte.system_search_token().unwrap(), None);
    }
}
