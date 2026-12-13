//! Snoozed conversations: hidden from Inbox lists and counts, listed in the
//! Snoozed smart mailbox, put back on top when due, and ended by new mail,
//! moves and the user.
//!
//! After each step the Inbox counts are compared with a count made from
//! scratch over the copies, on a connection of its own.

use rimu_model::ParsedMessage;
use rimu_store::{AccountId, Arrival, Flags, Location, MailboxId, MailboxRole, Scope, Store, ThreadId};
use rusqlite::Connection;

/// Build a parsed message with a Message-ID, a date and the ids it answers.
fn parsed(message_id: &str, date: i64, answers: &[&str]) -> ParsedMessage {
    ParsedMessage {
        message_id: message_id.to_string(),
        date: Some(date),
        references: answers.iter().map(|id| id.to_string()).collect(),
        ..Default::default()
    }
}

/// Build a location with the given flags.
fn at(mailbox: MailboxId, uid: u32, flags: Flags) -> Location {
    Location { mailbox, uid, flags, modseq: None }
}

/// A store with one Gmail-like account.
struct Fixture {
    /// Keeps the store's directory alive.
    dir: tempfile::TempDir,
    /// The store.
    store: Store,
    /// The account.
    account: AccountId,
    /// Its inbox.
    inbox: MailboxId,
    /// Its All Mail.
    all: MailboxId,
    /// Its Trash.
    trash: MailboxId,
    /// A label without a role.
    label: MailboxId,
    /// The next UID to give a stored copy (one sequence for all mailboxes).
    next_uid: std::cell::Cell<u32>,
}

impl Fixture {
    /// Store a message with copies in the given mailboxes, as sync finds it.
    ///
    /// Inputs: the Message-ID, the date, the ids it answers, the mailboxes
    /// and its flags, and how it arrived. Returns the message id and thread.
    fn mail(
        &self,
        id: &str,
        date: i64,
        answers: &[&str],
        boxes: &[MailboxId],
        flags: Flags,
        arrival: Arrival,
    ) -> (u64, ThreadId) {
        let message = parsed(id, date, answers);
        let mut stored = None;
        for mailbox in boxes {
            let uid = self.next_uid.get();
            self.next_uid.set(uid + 1);
            let ingested = self.store.ingest_as(&at(*mailbox, uid, flags), id.as_bytes(), &message, arrival).unwrap();
            stored = Some((ingested.doc_id, ingested.thread));
        }
        stored.unwrap()
    }

    /// Thread ids of a conversation list, in order.
    fn threads(&self, scope: Scope<'_>) -> Vec<i64> {
        self.store.list_conversations(scope, 0, 100).unwrap().into_iter().map(|c| c.newest.thread.0).collect()
    }

    /// Thread ids of the "All inboxes" conversation list, in order.
    fn inbox(&self) -> Vec<i64> {
        self.threads(Scope::Roles(&[MailboxRole::Inbox]))
    }

    /// Assert that every Inbox and Snoozed number equals a count made from
    /// scratch, and that the sidebar's triggers are in step.
    fn assert_counts(&self, step: &str) {
        assert_eq!(self.store.recount_counts().unwrap(), 0, "counters drifted after: {step}");
        let conn = Connection::open(self.dir.path().join("rimu.db")).unwrap();
        let fresh = |sql: &str, param: i64| -> (u32, u32) {
            conn.query_row(sql, [param], |row| Ok((row.get(0)?, row.get(1)?))).unwrap()
        };
        let snoozed = "(SELECT thread_id FROM snooze WHERE returned_at IS NULL)";
        let mailbox = fresh(
            &format!(
                "SELECT count(*), coalesce(sum(mm.flags & 1 = 0), 0) FROM mailbox_message mm
                 JOIN message m ON m.id = mm.message_id
                 WHERE mm.mailbox_id = ?1 AND m.thread_id NOT IN {snoozed}"
            ),
            self.inbox.0,
        );
        assert_eq!(self.store.mailbox_counts(self.inbox).unwrap(), mailbox, "Inbox mailbox after: {step}");
        let all_inboxes = fresh(
            &format!(
                "SELECT count(*), coalesce(sum(unread), 0) FROM (
                     SELECT max(mm.flags & 1 = 0) AS unread FROM mailbox_message mm
                     JOIN mailbox b ON b.id = mm.mailbox_id JOIN message m ON m.id = mm.message_id
                     WHERE b.role = 'inbox' AND m.thread_id NOT IN {snoozed} AND ?1 GROUP BY m.id)"
            ),
            1,
        );
        assert_eq!(self.store.role_counts(&[MailboxRole::Inbox]).unwrap(), all_inboxes, "All inboxes after: {step}");
        let snoozed_threads = fresh(
            &format!(
                "SELECT count(*), coalesce(sum(unread), 0) FROM (
                     SELECT max(mm.flags & 1 = 0) AS unread FROM mailbox_message mm
                     JOIN mailbox b ON b.id = mm.mailbox_id JOIN message m ON m.id = mm.message_id
                     WHERE b.role = 'inbox' AND m.thread_id IN {snoozed} AND ?1 GROUP BY m.thread_id)"
            ),
            1,
        );
        assert_eq!(self.store.snoozed_counts().unwrap(), snoozed_threads, "Snoozed after: {step}");
        // The lists agree with the counts in conversations.
        assert_eq!(
            self.store.list_conversations(Scope::Snoozed, 0, 1000).unwrap().len() as u32,
            snoozed_threads.0,
            "Snoozed list after: {step}"
        );
    }
}

/// Open a store with one account and an inbox, All Mail, Trash and a label.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let all = store.upsert_mailbox(account, "[Gmail]/All Mail", Some(MailboxRole::All)).unwrap();
    let trash = store.upsert_mailbox(account, "[Gmail]/Trash", Some(MailboxRole::Trash)).unwrap();
    let label = store.upsert_mailbox(account, "Receipts", None).unwrap();
    Fixture { dir, store, account, inbox, all, trash, label, next_uid: std::cell::Cell::new(1) }
}

/// The flags of an unread, unstarred copy.
const NEW: Flags = Flags(0);

#[test]
fn a_snoozed_conversation_leaves_inbox_lists_and_counts_and_stays_elsewhere() {
    let f = fixture();
    let (a1, a) = f.mail("a1@x", 100, &[], &[f.inbox, f.all, f.label], NEW, Arrival::Existing);
    let (a2, _) = f.mail("a2@x", 300, &["a1@x"], &[f.inbox, f.all], Flags::SEEN, Arrival::Existing);
    let (_, b) = f.mail("b@x", 200, &[], &[f.inbox, f.all], NEW, Arrival::Existing);
    f.store.set_flags(f.all, 2, Flags::FLAGGED, None).unwrap();
    f.assert_counts("ingest");
    assert_eq!(f.inbox(), vec![a.0, b.0]);
    assert_eq!(f.store.role_counts(&[MailboxRole::Inbox]).unwrap(), (3, 2));

    assert!(f.store.snooze_thread(a, 1_000).unwrap());
    f.assert_counts("snooze");
    assert_eq!(f.inbox(), vec![b.0], "All inboxes");
    assert_eq!(f.threads(Scope::Mailbox(f.inbox)), vec![b.0], "the Inbox mailbox");
    assert_eq!(f.threads(Scope::Mailboxes(&[f.inbox])), vec![b.0], "several mailboxes");
    let listed: Vec<u64> =
        f.store.list_roles(&[MailboxRole::Inbox], 0, 10).unwrap().into_iter().map(|(m, _)| m.doc_id).collect();
    assert!(!listed.contains(&a1) && !listed.contains(&a2), "the message list of All inboxes");
    assert_eq!(f.store.mailbox_counts(f.inbox).unwrap(), (1, 1));
    assert_eq!(f.store.role_counts(&[MailboxRole::Inbox]).unwrap(), (1, 1));

    // Everywhere else it is listed as before.
    assert_eq!(f.threads(Scope::Roles(&[MailboxRole::Archive, MailboxRole::All])), vec![a.0, b.0]);
    assert_eq!(f.threads(Scope::Mailbox(f.label)), vec![a.0]);
    assert_eq!(f.threads(Scope::Mailboxes(&[f.inbox, f.label])), vec![b.0, a.0], "by its older label copy");
    assert_eq!(f.threads(Scope::Flagged(Flags::FLAGGED)), vec![a.0]);
    assert_eq!(f.store.mailbox_counts(f.all).unwrap(), (3, 2));

    // The rows say when it comes back, wherever it is listed.
    let archive = f.store.list_conversations(Scope::Roles(&[MailboxRole::Archive, MailboxRole::All]), 0, 10).unwrap();
    assert_eq!((archive[0].snoozed_until, archive[0].returned_at), (Some(1_000), None));
    assert_eq!((archive[1].snoozed_until, archive[1].returned_at), (None, None));
    let snoozed = f.store.list_conversations(Scope::Snoozed, 0, 10).unwrap();
    assert_eq!(snoozed.len(), 1);
    assert_eq!((snoozed[0].newest.doc_id, snoozed[0].mailbox, snoozed[0].snoozed_until), (a2, f.inbox, Some(1_000)));
    assert_eq!(snoozed[0].count, 2);
    assert_eq!(f.store.snoozed_counts().unwrap(), (1, 1), "unread: a1 is unread in the Inbox");
    assert_eq!(f.store.snooze_state(a).unwrap(), (Some(1_000), None));

    // Reading changes the counts as before.
    f.store.set_flags(f.inbox, 1, Flags::SEEN, None).unwrap();
    f.assert_counts("read in the Inbox");
    assert_eq!(f.store.snoozed_counts().unwrap(), (1, 0));
    f.store.set_flags(f.inbox, 6, Flags::SEEN, None).unwrap();
    f.assert_counts("read the other");

    assert_eq!(f.store.unsnooze_thread(a).unwrap(), Some(1_000));
    f.assert_counts("unsnooze");
    assert_eq!(f.inbox(), vec![a.0, b.0], "back in its usual place, no marker");
    assert_eq!(f.store.snooze_state(a).unwrap(), (None, None));
    assert_eq!(f.store.unsnooze_thread(a).unwrap(), None, "not snoozed any more");
}

#[test]
fn only_a_conversation_in_the_inbox_can_be_snoozed() {
    let f = fixture();
    let (_, archived) = f.mail("a@x", 100, &[], &[f.all], NEW, Arrival::Existing);
    assert!(!f.store.snooze_thread(archived, 1_000).unwrap());
    assert_eq!(f.store.next_snooze_due().unwrap(), None);
    f.assert_counts("refused");
    assert!(!f.store.snooze_thread(ThreadId(9_999), 1_000).unwrap(), "unknown thread");
}

#[test]
fn due_conversations_come_back_on_top_until_opened() {
    let f = fixture();
    let (_, old) = f.mail("old@x", 100, &[], &[f.inbox], NEW, Arrival::Existing);
    let (_, older) = f.mail("older@x", 50, &[], &[f.inbox], NEW, Arrival::Existing);
    let (_, newest) = f.mail("new@x", 900, &[], &[f.inbox], NEW, Arrival::Existing);
    assert!(f.store.snooze_thread(old, 500).unwrap());
    assert!(f.store.snooze_thread(older, 400).unwrap());
    assert_eq!(f.store.next_snooze_due().unwrap(), Some(400));
    assert_eq!(f.threads(Scope::Snoozed), vec![older.0, old.0], "soonest back first");
    assert_eq!(f.inbox(), vec![newest.0]);

    assert!(f.store.return_due_snoozes(399).unwrap().is_empty(), "nothing due yet");
    let back = f.store.return_due_snoozes(400).unwrap();
    assert_eq!(back.iter().map(|c| c.newest.thread.0).collect::<Vec<_>>(), vec![older.0]);
    assert_eq!((back[0].returned_at, back[0].snoozed_until, back[0].mailbox), (Some(400), None, f.inbox));
    f.assert_counts("one back");
    assert_eq!(f.store.next_snooze_due().unwrap(), Some(500));
    assert_eq!(f.inbox(), vec![older.0, newest.0], "on top though older");

    f.store.return_due_snoozes(600).unwrap();
    f.assert_counts("both back");
    assert_eq!(f.inbox(), vec![old.0, older.0, newest.0], "latest back first, then by date");
    let rows = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();
    assert_eq!(rows.iter().map(|c| c.returned_at).collect::<Vec<_>>(), vec![Some(600), Some(400), None]);
    assert_eq!(f.store.next_snooze_due().unwrap(), None);
    assert!(f.store.return_due_snoozes(700).unwrap().is_empty(), "returned once only");

    assert!(f.store.clear_returned(older).unwrap());
    assert!(!f.store.clear_returned(older).unwrap(), "already cleared");
    assert_eq!(f.inbox(), vec![old.0, newest.0, older.0]);
    assert_eq!(f.store.snooze_state(older).unwrap(), (None, None));

    // Snoozed again from the returned state.
    assert!(f.store.snooze_thread(old, 2_000).unwrap());
    assert_eq!(f.store.snooze_state(old).unwrap(), (Some(2_000), None));
    assert!(!f.store.clear_returned(old).unwrap(), "a snoozed conversation stays snoozed");
    f.assert_counts("snoozed again");
}

#[test]
fn everything_due_while_the_app_was_closed_comes_back_at_once() {
    let f = fixture();
    let (_, a) = f.mail("a@x", 100, &[], &[f.inbox], NEW, Arrival::Existing);
    let (_, b) = f.mail("b@x", 200, &[], &[f.inbox], NEW, Arrival::Existing);
    let (_, c) = f.mail("c@x", 300, &[], &[f.inbox], NEW, Arrival::Existing);
    f.store.snooze_thread(a, 1_000).unwrap();
    f.store.snooze_thread(b, 2_000).unwrap();
    f.store.snooze_thread(c, 99_000).unwrap();
    let mut back: Vec<i64> = f.store.return_due_snoozes(50_000).unwrap().iter().map(|r| r.newest.thread.0).collect();
    back.sort_unstable();
    assert_eq!(back, vec![a.0, b.0]);
    assert_eq!(f.store.next_snooze_due().unwrap(), Some(99_000));
    f.assert_counts("catch-up");
}

#[test]
fn a_conversation_that_left_the_inbox_meanwhile_does_not_come_back() {
    let f = fixture();
    let (_, a) = f.mail("a@x", 100, &[], &[f.inbox, f.all], NEW, Arrival::Existing);
    f.store.snooze_thread(a, 1_000).unwrap();
    // Archived by another mail program: sync sees the Inbox copy go.
    f.store.remove_copy(f.inbox, 1).unwrap();
    f.assert_counts("removed by sync");
    assert!(f.store.list_conversations(Scope::Snoozed, 0, 10).unwrap().is_empty());
    assert!(f.store.return_due_snoozes(2_000).unwrap().is_empty());
    assert_eq!(f.store.snooze_state(a).unwrap(), (None, None));
}

#[test]
fn new_mail_in_the_inbox_ends_a_snooze_and_a_returned_marker() {
    let f = fixture();
    let (_, a) = f.mail("a@x", 100, &[], &[f.inbox, f.all], NEW, Arrival::Existing);
    f.store.snooze_thread(a, 1_000).unwrap();

    // Found by a first sync of a mailbox, or the user's own mail in Sent:
    // not new mail.
    f.mail("old-reply@x", 150, &["a@x"], &[f.label], NEW, Arrival::Existing);
    assert_eq!(f.store.snooze_state(a).unwrap(), (Some(1_000), None));
    // New mail seen in All Mail before its Inbox copy (Gmail) ...
    f.mail("reply@x", 200, &["a@x"], &[f.all], NEW, Arrival::New);
    assert_eq!(f.store.snooze_state(a).unwrap(), (Some(1_000), None), "not in the Inbox yet");
    // ... ends the snooze when the Inbox copy turns up.
    f.mail("reply@x", 200, &["a@x"], &[f.inbox], NEW, Arrival::New);
    assert_eq!(f.store.snooze_state(a).unwrap(), (None, None));
    f.assert_counts("new mail");
    assert_eq!(f.inbox(), vec![a.0]);

    f.store.snooze_thread(a, 2_000).unwrap();
    f.store.return_due_snoozes(2_000).unwrap();
    assert_eq!(f.store.snooze_state(a).unwrap(), (None, Some(2_000)));
    f.mail("again@x", 300, &["a@x"], &[f.inbox], NEW, Arrival::New);
    assert_eq!(f.store.snooze_state(a).unwrap(), (None, None), "the marker goes with new mail");
    f.assert_counts("new mail after return");
}

#[test]
fn moving_a_snoozed_conversation_ends_the_snooze() {
    let f = fixture();
    let (a1, a) = f.mail("a@x", 100, &[], &[f.inbox], NEW, Arrival::Existing);
    let (b1, b) = f.mail("b@x", 100, &[], &[f.inbox, f.all], NEW, Arrival::Existing);
    f.store.snooze_thread(a, 1_000).unwrap();
    f.store.snooze_thread(b, 1_000).unwrap();
    f.assert_counts("snoozed");

    f.store.enqueue_move(f.inbox, a1, f.trash, 10, 5).unwrap();
    assert_eq!(f.store.snooze_state(a).unwrap(), (None, None), "moved to Trash");
    f.assert_counts("move");
    // A move from another mailbox (All Mail to a label) ends it too.
    f.store.enqueue_move(f.all, b1, f.label, 10, 5).unwrap();
    assert_eq!(f.store.snooze_state(b).unwrap(), (None, None), "moved from All Mail");
    f.assert_counts("second move");
}

#[test]
fn a_snooze_follows_a_thread_merge_and_goes_with_the_thread() {
    let f = fixture();
    let (_, x) = f.mail("x@x", 100, &[], &[f.inbox], NEW, Arrival::Existing);
    let (_, y) = f.mail("y@x", 200, &[], &[f.inbox], NEW, Arrival::Existing);
    assert!(x.0 < y.0);
    f.store.snooze_thread(y, 1_000).unwrap();
    // A message naming both joins them into the older thread, x.
    let (_, joined) = f.mail("z@x", 300, &["x@x", "y@x"], &[f.label], NEW, Arrival::Existing);
    assert_eq!(joined, x);
    assert_eq!(f.store.snooze_state(x).unwrap(), (Some(1_000), None), "the merged thread keeps the snooze");
    assert_eq!(f.store.snooze_state(y).unwrap(), (None, None));
    f.assert_counts("merge");
    assert!(f.inbox().is_empty());

    // The thread's messages all go: the snooze goes with the thread.
    for uid in [1, 2] {
        f.store.remove_copy(f.inbox, uid).unwrap();
    }
    f.store.remove_copy(f.label, 3).unwrap();
    f.store.purge_orphans(f.account).unwrap();
    assert_eq!(f.store.next_snooze_due().unwrap(), None);
    f.assert_counts("purge");
}
