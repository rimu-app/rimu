//! "Send Later" across the bridge: queue a message for a chosen time, send
//! a queued one now, and the time the next queued message falls due.

use rimu_store::{DraftId, OutboxId};

use crate::attached_files::attached_files;
use crate::types::DraftInfo;
use crate::{unix_now, Result, Rimu};

#[uniffi::export]
impl Rimu {
    /// Queue a message to be sent at a time the user chose ("Send Later").
    /// Returns the outbox id.
    ///
    /// Inputs: the draft, its draft id if it was saved, and the time to send
    /// it, Unix seconds (a time already past sends it at the next delivery).
    /// The message is queued, marked scheduled ([`crate::OutboxEntry::scheduled`])
    /// and dated with that time, and the saved draft deleted, in one step:
    /// on an error neither happened. It can be sent at once with
    /// [`Rimu::send_now`], or taken back with [`Rimu::outgoing_to_draft`] or
    /// [`Rimu::cancel_send`] until it is being sent. The sender is checked
    /// as for [`Rimu::send`].
    pub fn send_scheduled(&self, draft: DraftInfo, saved_draft_id: Option<i64>, send_at: i64) -> Result<i64> {
        let expected = draft.expected_sender.clone().map(Into::into);
        let attached = attached_files(&draft.attachments);
        let draft = self.core_draft(draft, saved_draft_id)?;
        let saved = saved_draft_id.map(DraftId);
        Ok(self.core.send_at_as_shown(&draft, saved, send_at, unix_now(), expected.as_ref(), &attached)?.0)
    }

    /// Make a queued message due at once (a scheduled one, or one inside its
    /// undo-send delay); it is no longer scheduled and goes at the next
    /// [`Rimu::deliver`].
    ///
    /// Input: the outbox id. Returns true when it was queued and is now due;
    /// false when it is being sent, sent, failed (use [`Rimu::retry_send`])
    /// or gone.
    pub fn send_now(&self, outbox_id: i64) -> Result<bool> {
        Ok(self.core.send_now(OutboxId(outbox_id))?)
    }

    /// The next time a queued message of any account falls due, Unix
    /// seconds: the earliest send time still in the future, scheduled or
    /// at the end of an undo-send delay. `None` when nothing waits for a
    /// time. The app sets its delivery timer by it.
    pub fn next_outgoing_due(&self) -> Result<Option<i64>> {
        Ok(self.core.next_outgoing_due(unix_now())?)
    }
}

#[cfg(test)]
mod tests {
    use rimu_store::MailboxRole;

    use crate::types::{DraftInfo, OutboxStatus};
    use crate::{unix_now, Rimu};

    /// A message queued for a time waits marked scheduled, sets the next
    /// due time, and can be sent now.
    #[test]
    fn scheduled_sending_crosses_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let draft = DraftInfo {
            account_id: account.0,
            from_address: None,
            to: vec!["bob@example.com".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Tomorrow".into(),
            markdown: "Good morning.".into(),
            in_reply_to: None,
            forward_of: None,
            attachments: Vec::new(),
            quoted: None,
            adds_signature: None,
            expected_sender: None,
            answers_encrypted: false,
            encrypt: false,
            may_hold_original: false,
        };
        let saved = rimu.save_draft(None, draft.clone()).unwrap();
        let at = unix_now() + 86_400;
        let id = rimu.send_scheduled(draft.clone(), Some(saved), at).unwrap();
        assert!(rimu.drafts().unwrap().is_empty(), "the saved draft is consumed");
        let entry = &rimu.outbox(account.0).unwrap()[0];
        assert_eq!((entry.id, entry.status, entry.scheduled, entry.not_before), (id, OutboxStatus::Queued, true, at));
        assert!(rimu.waiting_outbox().unwrap()[0].scheduled);
        assert_eq!(rimu.next_outgoing_due().unwrap(), Some(at));

        let undoable = rimu.send(draft, None, 30).unwrap();
        assert!(!rimu.outbox(account.0).unwrap().iter().find(|e| e.id == undoable).unwrap().scheduled);
        assert!(rimu.next_outgoing_due().unwrap().unwrap() < at, "the undo delay ends first");
        assert!(rimu.cancel_send(undoable).unwrap());

        assert!(rimu.send_now(id).unwrap());
        let entry = &rimu.outbox(account.0).unwrap()[0];
        assert_eq!((entry.scheduled, entry.not_before), (false, 0));
        assert_eq!(rimu.next_outgoing_due().unwrap(), None);
        assert!(rimu.cancel_send(id).unwrap());
        assert!(!rimu.send_now(id).unwrap(), "gone");
    }

    /// A draft still held by a compose window after its account was
    /// removed is refused, also once another account was added: the new
    /// account gets a new id (migration 0036), so nothing is saved, queued
    /// or sent from it in the removed account's name.
    #[test]
    fn a_draft_of_a_removed_account_reaches_no_account_added_after_it() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        store.add_account("first@example.com", "First").unwrap();
        let removed = store.add_account("removed@example.com", "Removed").unwrap();
        let draft = DraftInfo {
            account_id: removed.0,
            from_address: Some("removed@example.com".into()),
            to: vec!["bob@example.com".into()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Held".into(),
            markdown: "Still open.".into(),
            in_reply_to: None,
            forward_of: None,
            attachments: Vec::new(),
            quoted: None,
            adds_signature: None,
            expected_sender: None,
            answers_encrypted: false,
            encrypt: false,
            may_hold_original: false,
        };
        rimu.remove_account(removed.0, Vec::new(), Vec::new()).unwrap();
        let newer = store.add_account("newer@example.com", "Newer").unwrap();
        store.upsert_mailbox(newer, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        assert!(newer > removed, "{newer:?} after {removed:?}");

        assert!(rimu.save_draft(None, draft.clone()).is_err());
        assert!(rimu.send(draft.clone(), None, 30).is_err());
        assert!(rimu.send_scheduled(draft, None, unix_now() + 60).is_err());
        assert!(rimu.drafts().unwrap().is_empty());
        assert!(rimu.outbox(newer.0).unwrap().is_empty());
        assert!(rimu.waiting_outbox().unwrap().is_empty());
    }
}
