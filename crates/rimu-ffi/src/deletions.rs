//! Deleting for good from Trash and Spam across the bridge.
//!
//! The app first gets a [`DeletionPlanInfo`] with the number and size for
//! its question, then hands the same plan to [`Rimu::delete_for_good`] when
//! the user says yes. Only the copies named in the plan are deleted, so mail
//! that comes in while the question is open stays. Undo and progress are
//! those of any action on many messages (`batches.rs`).

use std::time::Duration;

use rimu_model::DocId;
use rimu_store::{DeletionPart, DeletionPlan, DeletionScope, MailboxId, ThreadId};

use crate::batches::BatchInfo;
use crate::types::SmartMailbox;
use crate::{smart_source, Result, Rimu, RimuError, SmartSource};

/// A message as a row lists it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ListedMessage {
    /// The row's mailbox.
    pub mailbox_id: i64,
    /// The message.
    pub message_id: u64,
}

/// A conversation as a row lists it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct ListedConversation {
    /// The row's mailbox.
    pub mailbox_id: i64,
    /// The conversation.
    pub thread_id: i64,
}

/// The copies to delete in one mailbox. The app only passes it back.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DeletionPartInfo {
    /// The mailbox, a Trash or Spam.
    pub mailbox_id: i64,
    /// The numbering the UIDs belong to.
    pub uidvalidity: u32,
    /// The copies' UIDs.
    pub uids: Vec<u32>,
}

/// Exactly what a deletion would remove, for the question to the user.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DeletionPlanInfo {
    /// How many messages.
    pub messages: u32,
    /// Their size together, in bytes.
    pub bytes: u64,
    /// Messages left out because the server has not confirmed an earlier
    /// move or label of them yet.
    pub skipped: u32,
    /// The copies; empty when there is nothing to delete.
    pub parts: Vec<DeletionPartInfo>,
}

impl From<DeletionPlan> for DeletionPlanInfo {
    fn from(plan: DeletionPlan) -> Self {
        let parts = plan.parts.into_iter().map(|part| DeletionPartInfo {
            mailbox_id: part.mailbox.0,
            uidvalidity: part.uidvalidity,
            uids: part.uids,
        });
        Self { messages: plan.messages, bytes: plan.bytes, skipped: plan.skipped, parts: parts.collect() }
    }
}

#[uniffi::export]
impl Rimu {
    /// What emptying some mailboxes would delete.
    ///
    /// Input: the ids of Trash or Spam mailboxes, of any accounts. Returns
    /// the plan; fails with `Invalid` for any other mailbox.
    pub fn plan_empty_mailboxes(&self, mailbox_ids: Vec<i64>) -> Result<DeletionPlanInfo> {
        let mailboxes: Vec<MailboxId> = mailbox_ids.into_iter().map(MailboxId).collect();
        Ok(self.core.deletion_plan(DeletionScope::Mailboxes(&mailboxes))?.into())
    }

    /// What emptying the Trash or Spam of every account would delete.
    ///
    /// Input: the smart mailbox, Trash or Spam. Returns the plan; fails with
    /// `Invalid` for any other.
    pub fn plan_empty_smart_mailbox(&self, kind: SmartMailbox) -> Result<DeletionPlanInfo> {
        let mut mailboxes = Vec::new();
        match smart_source(kind) {
            SmartSource::Roles(roles) => {
                for role in roles {
                    if !rimu_store::may_delete_for_good(Some(*role)) {
                        return Err(not_deletable());
                    }
                    mailboxes.extend(self.core.store().mailboxes_with_role(*role)?);
                }
            }
            SmartSource::Starred | SmartSource::Snoozed => return Err(not_deletable()),
        }
        Ok(self.core.deletion_plan(DeletionScope::Mailboxes(&mailboxes))?.into())
    }

    /// What deleting listed messages for good would delete.
    ///
    /// Input: the messages with the Trash or Spam mailbox each is listed in;
    /// copies in other mailboxes stay. Returns the plan; fails with
    /// `Invalid` for any other mailbox.
    pub fn plan_delete_messages(&self, messages: Vec<ListedMessage>) -> Result<DeletionPlanInfo> {
        let messages: Vec<(MailboxId, DocId)> =
            messages.into_iter().map(|listed| (MailboxId(listed.mailbox_id), listed.message_id)).collect();
        Ok(self.core.deletion_plan(DeletionScope::Messages(&messages))?.into())
    }

    /// What deleting listed conversations for good would delete.
    ///
    /// Input: the conversations with the Trash or Spam mailbox each is
    /// listed in; their messages in other mailboxes stay. Returns the plan;
    /// fails with `Invalid` for any other mailbox.
    pub fn plan_delete_conversations(&self, conversations: Vec<ListedConversation>) -> Result<DeletionPlanInfo> {
        let threads: Vec<(MailboxId, ThreadId)> = conversations
            .into_iter()
            .map(|listed| (MailboxId(listed.mailbox_id), ThreadId(listed.thread_id)))
            .collect();
        Ok(self.core.deletion_plan(DeletionScope::Threads(&threads))?.into())
    }

    /// Delete mail for good, after the user confirmed the plan.
    ///
    /// Inputs: the plan the user was asked about and the seconds during
    /// which [`Rimu::undo_batch`] brings everything back. The messages are
    /// gone from the lists at once and deleted on the server by the first
    /// delivery or sync after that time, also after a restart. Undo works
    /// until then, for what was not sent yet. Returns what it covers.
    pub fn delete_for_good(&self, plan: DeletionPlanInfo, undo_seconds: u32) -> Result<BatchInfo> {
        let parts: Vec<DeletionPart> = plan
            .parts
            .into_iter()
            .map(|part| DeletionPart {
                mailbox: MailboxId(part.mailbox_id),
                uidvalidity: part.uidvalidity,
                uids: part.uids,
            })
            .collect();
        Ok(self.core.delete_for_good(&parts, Duration::from_secs(u64::from(undo_seconds)))?.into())
    }
}

/// The error for deleting for good from anywhere but Trash or Spam.
fn not_deletable() -> RimuError {
    rimu_store::StoreError::NotDeletable.into()
}

#[cfg(test)]
mod tests {
    use rimu_store::{Flags, Location, MailboxRole};

    use super::*;
    use crate::{BatchAction, BatchUndoResult};

    /// A bridge with an account that has a message in the inbox, two in
    /// Trash and one in Spam, all with the word "gardening".
    fn fixture() -> (tempfile::TempDir, std::sync::Arc<Rimu>, [MailboxId; 3]) {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let boxes = [("INBOX", MailboxRole::Inbox), ("Trash", MailboxRole::Trash), ("Spam", MailboxRole::Junk)]
            .map(|(name, role)| store.upsert_mailbox(account, name, Some(role)).unwrap());
        for mailbox in boxes {
            assert!(store.begin_mailbox_generation(mailbox, 1, false).unwrap());
        }
        for (mailbox, uid) in [(boxes[0], 1), (boxes[1], 2), (boxes[1], 3), (boxes[2], 4)] {
            let raw = format!(
                "Message-ID: <{uid}@x>\r\nFrom: anna@example.com\r\nSubject: Note {uid}\r\n\r\nAbout gardening.\r\n"
            );
            let at = Location { mailbox, uid, flags: Flags::default(), modseq: None };
            rimu.core.ingest(&at, raw.as_bytes()).unwrap();
        }
        while rimu.core.index_pending(100).unwrap() > 0 {}
        (dir, rimu, boxes)
    }

    /// The whole way: plan, delete, search without them, undo.
    #[test]
    fn emptying_trash_crosses_the_bridge() {
        let (_dir, rimu, [_, trash, _]) = fixture();
        let found = |query: &str| rimu.core.search(query, 10, 0).unwrap().rows.len();
        assert_eq!((found("gardening"), found("gardening in:all"), found("gardening in:trash")), (1, 4, 2));
        let plan = rimu.plan_empty_mailboxes(vec![trash.0]).unwrap();
        assert_eq!((plan.messages, plan.skipped), (2, 0));
        assert!(plan.bytes > 100);
        let info = rimu.delete_for_good(plan, 60).unwrap();
        assert_eq!(info.messages, 2);
        let progress = rimu.batch_progress(info.id.unwrap()).unwrap().unwrap();
        assert_eq!((progress.action, progress.waiting, progress.unsent), (BatchAction::DeleteForGood, 2, 2));
        assert!(rimu.mailbox_conversations(trash.0, 0, 10).unwrap().is_empty());
        assert_eq!((found("gardening"), found("gardening in:all"), found("gardening in:trash")), (1, 2, 0));
        assert_eq!(rimu.undo_batch(info.id.unwrap()).unwrap(), BatchUndoResult { undone: 2, too_late: 0 });
        assert_eq!((found("gardening in:all"), found("gardening in:trash")), (4, 2));
    }

    /// Only Trash and Spam: every other smart mailbox and mailbox is refused.
    #[test]
    fn only_trash_and_spam_are_planned() {
        let (_dir, rimu, [inbox, trash, spam]) = fixture();
        for (kind, messages) in [
            (SmartMailbox::AllInboxes, None),
            (SmartMailbox::Starred, None),
            (SmartMailbox::Snoozed, None),
            (SmartMailbox::Drafts, None),
            (SmartMailbox::Sent, None),
            (SmartMailbox::Archive, None),
            (SmartMailbox::Spam, Some(1)),
            (SmartMailbox::Trash, Some(2)),
        ] {
            let plan = rimu.plan_empty_smart_mailbox(kind);
            match messages {
                Some(messages) => assert_eq!(plan.unwrap().messages, messages),
                None => assert!(matches!(plan, Err(RimuError::Invalid { .. })), "{kind:?}"),
            }
        }
        assert!(matches!(rimu.plan_empty_mailboxes(vec![inbox.0]), Err(RimuError::Invalid { .. })));

        let row = rimu.mailbox_conversations(spam.0, 0, 10).unwrap().remove(0);
        let listed = ListedConversation { mailbox_id: spam.0, thread_id: row.thread_id };
        assert_eq!(rimu.plan_delete_conversations(vec![listed]).unwrap().parts[0].uids, vec![4]);
        let row = rimu.smart_messages(SmartMailbox::Trash, 0, 10).unwrap().remove(0);
        let listed = ListedMessage { mailbox_id: trash.0, message_id: row.id };
        assert_eq!(rimu.plan_delete_messages(vec![listed]).unwrap().messages, 1);
        let wrong = ListedMessage { mailbox_id: inbox.0, message_id: row.id };
        assert!(matches!(rimu.plan_delete_messages(vec![wrong]), Err(RimuError::Invalid { .. })));
    }
}
