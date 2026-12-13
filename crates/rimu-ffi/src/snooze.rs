//! Snoozing conversations across the bridge: snooze, unsnooze, the
//! conversations that come back and the time the next one does. The
//! Snoozed smart mailbox and the rows' `snoozed_until` and `returned_at`
//! are in `lib.rs` and `types.rs` with the other lists.

use rimu_store::ThreadId;

use crate::types::MessageRow;
use crate::{unix_now, Result, Rimu};

#[uniffi::export]
impl Rimu {
    /// Snooze a conversation until a time: it leaves every Inbox list and
    /// count (also All inboxes) and is listed in Snoozed until then.
    ///
    /// Inputs: the thread id from a row and the time it comes back, Unix
    /// seconds. Nothing changes on the server. Fails with `Invalid` when
    /// none of its messages is in an Inbox.
    pub fn snooze_thread(&self, thread_id: i64, until: i64) -> Result<()> {
        Ok(self.core.snooze_thread(ThreadId(thread_id), until)?)
    }

    /// End a snooze now: the conversation is back in the Inbox in its usual
    /// place, without the returned marker.
    ///
    /// Input: the thread id. Returns the time it was snoozed until (to
    /// snooze it again for undo), or `None` when it was not snoozed.
    pub fn unsnooze_thread(&self, thread_id: i64) -> Result<Option<i64>> {
        Ok(self.core.unsnooze_thread(ThreadId(thread_id))?)
    }

    /// Bring back every snoozed conversation whose time has come (by the
    /// current time; at launch also those due while the app was closed):
    /// they go to the top of the Inbox with the returned marker.
    ///
    /// Returns one row per conversation that came back, its newest Inbox
    /// message with `returned_at` set, for a notification.
    pub fn return_due_snoozes(&self) -> Result<Vec<MessageRow>> {
        Ok(self.core.return_due_snoozes(unix_now())?.into_iter().map(MessageRow::from).collect())
    }

    /// The earliest time a snoozed conversation comes back, Unix seconds;
    /// `None` when nothing is snoozed. The app sets its timer by it.
    pub fn next_snooze_due(&self) -> Result<Option<i64>> {
        Ok(self.core.next_snooze_due()?)
    }

    /// Take the returned marker off a conversation the user opened. A
    /// conversation without one is left as it is.
    ///
    /// Input: the thread id.
    pub fn clear_returned(&self, thread_id: i64) -> Result<()> {
        self.core.clear_returned(ThreadId(thread_id))?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use rimu_store::{Flags, Location, MailboxRole};

    use crate::{Rimu, SmartMailbox};

    /// A snoozed conversation leaves All inboxes and its counts, is listed
    /// and counted in Snoozed with its time, and comes back on top with
    /// the marker until it is opened.
    #[test]
    fn snoozing_crosses_the_bridge() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let store = rimu.core.store();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
        for (mailbox, uid, id, day) in [(inbox, 1, "1@x", 1), (inbox, 2, "2@x", 2), (archive, 3, "3@x", 3)] {
            let raw = format!(
                "Message-ID: <{id}>\r\nFrom: Anna <anna@example.com>\r\nSubject: {id}\r\n\
                 Date: {day} Nov 2026 10:00:00 +0000\r\n\r\nHello.\r\n"
            );
            let at = Location { mailbox, uid, flags: Flags::default(), modseq: None };
            rimu.core.ingest(&at, raw.as_bytes()).unwrap();
        }
        let rows = rimu.smart_conversations(SmartMailbox::AllInboxes, 0, 10).unwrap();
        let (first, second) = (rows[1].thread_id, rows[0].thread_id);
        let archived = rimu.mailbox_conversations(archive.0, 0, 10).unwrap()[0].thread_id;
        assert!(rimu.snooze_thread(archived, 1_000).is_err(), "only Inbox mail");

        let later = crate::unix_now() + 3_600;
        rimu.snooze_thread(first, later).unwrap();
        let listed = rimu.smart_conversations(SmartMailbox::AllInboxes, 0, 10).unwrap();
        assert_eq!(listed.iter().map(|r| r.thread_id).collect::<Vec<_>>(), vec![second]);
        assert_eq!((listed[0].snoozed_until, listed[0].returned_at), (None, None));
        let counts = |kind: SmartMailbox| {
            let info = rimu.smart_mailboxes().unwrap().into_iter().find(|m| m.kind == kind).unwrap();
            (info.total, info.unread)
        };
        assert_eq!(counts(SmartMailbox::AllInboxes), (1, 1));
        assert_eq!(counts(SmartMailbox::Snoozed), (1, 1));
        let inbox_info = rimu.mailboxes(account.0).unwrap().into_iter().find(|m| m.id == inbox.0).unwrap();
        assert_eq!((inbox_info.total, inbox_info.unread), (1, 1));
        let snoozed = rimu.smart_conversations(SmartMailbox::Snoozed, 0, 10).unwrap();
        assert_eq!(
            (snoozed[0].thread_id, snoozed[0].snoozed_until, snoozed[0].mailbox_id),
            (first, Some(later), Some(inbox.0))
        );
        assert_eq!(rimu.smart_messages(SmartMailbox::Snoozed, 0, 10).unwrap(), snoozed);
        assert_eq!(rimu.next_snooze_due().unwrap(), Some(later));
        assert!(rimu.return_due_snoozes().unwrap().is_empty(), "not due yet");

        assert_eq!(rimu.unsnooze_thread(first).unwrap(), Some(later));
        assert_eq!(rimu.unsnooze_thread(first).unwrap(), None);
        assert_eq!(counts(SmartMailbox::Snoozed), (0, 0));

        // Due already: it comes back on top, with the marker, until opened.
        rimu.snooze_thread(first, 1_000).unwrap();
        let back = rimu.return_due_snoozes().unwrap();
        assert_eq!(back.len(), 1);
        assert_eq!((back[0].thread_id, back[0].mailbox_id, back[0].subject.as_str()), (first, Some(inbox.0), "1@x"));
        assert!(back[0].returned_at.is_some());
        let listed = rimu.mailbox_conversations(inbox.0, 0, 10).unwrap();
        assert_eq!(listed.iter().map(|r| r.thread_id).collect::<Vec<_>>(), vec![first, second]);
        assert_eq!(listed[0].returned_at, back[0].returned_at);
        rimu.clear_returned(first).unwrap();
        let listed = rimu.mailbox_conversations(inbox.0, 0, 10).unwrap();
        assert_eq!(listed.iter().map(|r| r.thread_id).collect::<Vec<_>>(), vec![second, first]);
        assert_eq!(listed[1].returned_at, None);
        assert_eq!(rimu.next_snooze_due().unwrap(), None);
    }
}
