//! Snoozing through the core: only Inbox mail, ended by archiving, Spam and
//! moves, by new mail stored by sync, and by the user.

use std::time::Duration;

use rimu_core::{Core, CoreError};
use rimu_store::{Arrival, Flags, Location, MailboxId, MailboxRole, Scope, ThreadId};

/// A core with an Inbox, an Archive, a Spam folder and a plain folder.
struct Fixture {
    /// Keeps the data directory alive.
    _dir: tempfile::TempDir,
    /// The core.
    core: Core,
    /// The Inbox.
    inbox: MailboxId,
    /// The Archive.
    archive: MailboxId,
    /// A folder without a role.
    folder: MailboxId,
}

/// Open the fixture.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let archive = core.store().upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    core.store().upsert_mailbox(account, "Spam", Some(MailboxRole::Junk)).unwrap();
    let folder = core.store().upsert_mailbox(account, "Projects", None).unwrap();
    Fixture { _dir: dir, core, inbox, archive, folder }
}

impl Fixture {
    /// Store a message as sync would.
    ///
    /// Inputs: the mailbox, the UID, the Message-ID, the id it answers (if
    /// any), the day of November 2026 it is dated and how it arrived.
    /// Returns the conversation.
    fn mail(
        &self,
        mailbox: MailboxId,
        uid: u32,
        id: &str,
        answers: Option<&str>,
        day: u32,
        arrival: Arrival,
    ) -> ThreadId {
        let reply = answers.map(|a| format!("In-Reply-To: <{a}>\r\nReferences: <{a}>\r\n")).unwrap_or_default();
        let raw = format!(
            "Message-ID: <{id}>\r\n{reply}From: Anna <anna@x.org>\r\nTo: me@example.com\r\nSubject: {id}\r\n\
             Date: {day} Nov 2026 10:00:00 +0000\r\n\r\nBody.\r\n"
        );
        let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
        self.core.ingest_as(&location, raw.as_bytes(), arrival).unwrap().thread
    }

    /// Thread ids of the Inbox, in order.
    fn inbox_threads(&self) -> Vec<i64> {
        let rows = self.core.store().list_conversations(Scope::Mailbox(self.inbox), 0, 50).unwrap();
        rows.into_iter().map(|c| c.newest.thread.0).collect()
    }
}

#[test]
fn only_inbox_mail_is_snoozed() {
    let f = fixture();
    let archived = f.mail(f.archive, 1, "a@x", None, 1, Arrival::Existing);
    assert!(matches!(f.core.snooze_thread(archived, 1_000), Err(CoreError::NotInInbox)));
    let inbox = f.mail(f.inbox, 1, "b@x", None, 2, Arrival::Existing);
    f.core.snooze_thread(inbox, 1_000).unwrap();
    assert!(f.inbox_threads().is_empty());
    assert_eq!(f.core.next_snooze_due().unwrap(), Some(1_000));
}

#[test]
fn archiving_spam_and_moving_end_a_snooze() {
    let f = fixture();
    let a = f.mail(f.inbox, 1, "a@x", None, 1, Arrival::Existing);
    let b = f.mail(f.inbox, 2, "b@x", None, 2, Arrival::Existing);
    let c = f.mail(f.inbox, 3, "c@x", None, 3, Arrival::Existing);
    for thread in [a, b, c] {
        f.core.snooze_thread(thread, 1_000).unwrap();
    }
    let window = Duration::from_secs(5);
    f.core.move_thread_to_role(f.inbox, a, MailboxRole::Archive, window).unwrap();
    f.core.move_thread_to_role(f.inbox, b, MailboxRole::Junk, window).unwrap();
    f.core.move_thread_to(f.inbox, c, f.folder, window).unwrap();
    for thread in [a, b, c] {
        assert_eq!(f.core.store().snooze_state(thread).unwrap(), (None, None));
    }
    assert_eq!(f.core.next_snooze_due().unwrap(), None);
    // The archived conversation is an ordinary one there.
    let moved_back = f.core.store().list_conversations(Scope::Mailbox(f.archive), 0, 10).unwrap();
    assert_eq!(moved_back.len(), 1);
    assert_eq!((moved_back[0].snoozed_until, moved_back[0].returned_at), (None, None));
}

#[test]
fn new_mail_stored_by_sync_ends_a_snooze() {
    let f = fixture();
    let a = f.mail(f.inbox, 1, "a@x", None, 1, Arrival::Existing);
    f.mail(f.inbox, 2, "b@x", None, 5, Arrival::Existing);
    f.core.snooze_thread(a, 1_000).unwrap();
    let reply = f.mail(f.inbox, 3, "reply@x", Some("a@x"), 2, Arrival::New);
    assert_eq!(reply, a);
    assert_eq!(f.core.store().snooze_state(a).unwrap(), (None, None));
    assert_eq!(f.inbox_threads().len(), 2, "back in the Inbox as ordinary new mail");
    let notified = f.core.store().inbox_messages_after(f.core.store().message_account(1).unwrap(), 2, 10).unwrap();
    assert_eq!(notified.len(), 1, "and notified about as new mail");
}

#[test]
fn returned_conversations_come_first_until_opened_and_unsnooze_gives_the_time_back() {
    let f = fixture();
    let a = f.mail(f.inbox, 1, "a@x", None, 1, Arrival::Existing);
    let b = f.mail(f.inbox, 2, "b@x", None, 9, Arrival::Existing);
    f.core.snooze_thread(a, 1_000).unwrap();
    assert_eq!(f.core.unsnooze_thread(a).unwrap(), Some(1_000));
    assert_eq!(f.core.unsnooze_thread(a).unwrap(), None);
    assert_eq!(f.inbox_threads(), vec![b.0, a.0]);

    f.core.snooze_thread(a, 1_000).unwrap();
    let back = f.core.return_due_snoozes(5_000).unwrap();
    assert_eq!(back.len(), 1);
    assert_eq!((back[0].newest.thread, back[0].mailbox, back[0].returned_at), (a, f.inbox, Some(5_000)));
    assert_eq!(f.inbox_threads(), vec![a.0, b.0], "on top");
    assert!(f.core.clear_returned(a).unwrap());
    assert_eq!(f.inbox_threads(), vec![b.0, a.0], "back in date order once opened");
}
