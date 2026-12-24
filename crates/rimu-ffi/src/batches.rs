//! Actions on many messages at once across the bridge: mark all as read,
//! with undo as a whole and progress (deleting for good is in
//! `deletions.rs`). Each returns a [`BatchInfo`], whose
//! id stands for all of it.

use rimu_core::DEFAULT_UNDO_WINDOW;
use rimu_store::{BatchId, BatchKind, BatchStatus, BatchUndo, MailboxId, QueuedBatch, Scope};

use crate::types::SmartMailbox;
use crate::{smart_source, Result, Rimu, SmartSource};

/// What an action on many messages covers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct BatchInfo {
    /// Its id for [`Rimu::undo_batch`] and [`Rimu::batch_progress`]; `None`
    /// when there was nothing to do.
    pub id: Option<i64>,
    /// How many messages it changes.
    pub messages: u32,
    /// How many were left out because the server has not confirmed an
    /// earlier move or label of them yet; for a deletion, copies that
    /// changed since the user was asked.
    pub skipped: u32,
}

impl From<QueuedBatch> for BatchInfo {
    fn from(queued: QueuedBatch) -> Self {
        Self { id: queued.batch.map(|batch| batch.0), messages: queued.messages, skipped: queued.skipped }
    }
}

/// What undoing an action on many messages did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct BatchUndoResult {
    /// Message copies that are back as they were.
    pub undone: u32,
    /// Message copies for which it was too late.
    pub too_late: u32,
}

impl From<BatchUndo> for BatchUndoResult {
    fn from(undo: BatchUndo) -> Self {
        Self { undone: undo.undone, too_late: undo.too_late }
    }
}

/// What an action on many messages does.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum BatchAction {
    /// Marks them read.
    MarkRead,
    /// Marks them unread (the undo of one that was sent).
    MarkUnread,
    /// Deletes them for good.
    DeleteForGood,
}

impl From<BatchKind> for BatchAction {
    fn from(kind: BatchKind) -> Self {
        match kind {
            BatchKind::MarkRead => Self::MarkRead,
            BatchKind::MarkUnread => Self::MarkUnread,
            BatchKind::Delete => Self::DeleteForGood,
        }
    }
}

/// How far an action on many messages has come on the server. The copies
/// neither waiting nor refused are done.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BatchProgress {
    /// What it does.
    pub action: BatchAction,
    /// Message copies it covers, without those undone.
    pub total: u32,
    /// Copies not confirmed by the server yet.
    pub waiting: u32,
    /// Of those, the ones not sent yet. A deletion can be undone only for
    /// these.
    pub unsent: u32,
    /// Copies the server refused; they are back as they were.
    pub refused: u32,
    /// Why the last refused ones were, or what holds the waiting ones up.
    pub error: Option<String>,
}

impl From<BatchStatus> for BatchProgress {
    fn from(status: BatchStatus) -> Self {
        Self {
            action: status.kind.into(),
            total: status.total,
            waiting: status.waiting,
            unsent: status.unsent,
            refused: status.refused,
            error: status.last_error,
        }
    }
}

#[uniffi::export]
impl Rimu {
    /// Mark every unread message in some mailboxes read.
    ///
    /// Input: the mailbox ids, of any accounts. Covers the messages in them
    /// now, not mail that arrives later. The rows and counts change at once;
    /// the server is told after the undo window. Returns what it covers.
    pub fn mark_mailboxes_read(&self, mailbox_ids: Vec<i64>) -> Result<BatchInfo> {
        let mailboxes: Vec<MailboxId> = mailbox_ids.into_iter().map(MailboxId).collect();
        Ok(self.core.mark_all_read(Scope::Mailboxes(&mailboxes), DEFAULT_UNDO_WINDOW)?.into())
    }

    /// Mark every unread message in a smart mailbox read, in every account.
    ///
    /// Input: the smart mailbox. As [`Rimu::mark_mailboxes_read`].
    pub fn mark_smart_mailbox_read(&self, kind: SmartMailbox) -> Result<BatchInfo> {
        let scope = match smart_source(kind) {
            SmartSource::Roles(roles) => Scope::Roles(roles),
            SmartSource::Starred => Scope::Flagged(rimu_store::Flags::FLAGGED),
            SmartSource::Snoozed => Scope::Snoozed,
        };
        Ok(self.core.mark_all_read(scope, DEFAULT_UNDO_WINDOW)?.into())
    }

    /// Undo an action on many messages as a whole.
    ///
    /// Input: its id. What was not sent yet is taken back; read marks that
    /// were sent are changed back on the server too, for a day, but a
    /// deletion that was sent stays. Returns how many copies are back and for
    /// how many it was too late.
    pub fn undo_batch(&self, batch_id: i64) -> Result<BatchUndoResult> {
        Ok(self.core.undo_batch(BatchId(batch_id))?.into())
    }

    /// How far an action on many messages has come on the server.
    ///
    /// Input: its id. Returns its counts and last error, or `None` once it
    /// is forgotten, at the earliest a day after it was done.
    pub fn batch_progress(&self, batch_id: i64) -> Result<Option<BatchProgress>> {
        Ok(self.core.batch_status(BatchId(batch_id))?.map(BatchProgress::from))
    }
}

#[cfg(test)]
mod tests {
    use rimu_store::{Flags, Location, MailboxRole};

    use super::*;

    /// Mark all as read, progress and undo cross the bridge, for mailboxes
    /// and for every smart mailbox.
    #[test]
    fn marking_all_read_crosses_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
        for (mailbox, uid) in [(inbox, 1), (inbox, 2), (archive, 3)] {
            let raw = format!("Message-ID: <{uid}@x>\r\nFrom: anna@example.com\r\nSubject: {uid}\r\n\r\nHello.\r\n");
            let at = Location { mailbox, uid, flags: Flags::default(), modseq: None };
            rimu.core.ingest(&at, raw.as_bytes()).unwrap();
        }
        let info = rimu.mark_mailboxes_read(vec![inbox.0, archive.0]).unwrap();
        assert_eq!((info.messages, info.skipped), (3, 0));
        let id = info.id.unwrap();
        let progress =
            BatchProgress { action: BatchAction::MarkRead, total: 3, waiting: 3, unsent: 3, refused: 0, error: None };
        assert_eq!(rimu.batch_progress(id).unwrap(), Some(progress));
        assert!(rimu.mailboxes(account.0).unwrap().iter().all(|m| m.unread == 0));
        assert_eq!(rimu.undo_batch(id).unwrap(), BatchUndoResult { undone: 3, too_late: 0 });

        for (kind, messages) in [
            (SmartMailbox::AllInboxes, 2),
            (SmartMailbox::Archive, 1),
            (SmartMailbox::Starred, 0),
            (SmartMailbox::Snoozed, 0),
            (SmartMailbox::Drafts, 0),
            (SmartMailbox::Sent, 0),
            (SmartMailbox::Spam, 0),
            (SmartMailbox::Trash, 0),
        ] {
            let info = rimu.mark_smart_mailbox_read(kind).unwrap();
            assert_eq!((info.messages, info.id.is_some()), (messages, messages > 0), "{kind:?}");
        }
        assert_eq!(rimu.batch_progress(-1).unwrap(), None);
    }
}
