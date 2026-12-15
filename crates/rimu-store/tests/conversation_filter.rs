//! Quick filters of a conversation list: unread, starred and with
//! attachments, alone and together.

use rimu_model::{ParsedAttachment, ParsedMessage};
use rimu_store::{ConversationFilter, Flags, Location, MailboxId, MailboxRole, Scope, Store, ThreadId};

/// The flags of an unread, unstarred copy.
const NEW: Flags = Flags(0);

/// A store with one account, an inbox and an archive.
struct Fixture {
    /// Keeps the store's directory alive.
    _dir: tempfile::TempDir,
    /// The store.
    store: Store,
    /// The inbox.
    inbox: MailboxId,
    /// The archive.
    archive: MailboxId,
    /// The next UID to give a stored copy.
    next_uid: std::cell::Cell<u32>,
}

impl Fixture {
    /// Open a store with one account, an inbox and an archive.
    ///
    /// Returns the fixture.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
        Self { _dir: dir, store, inbox, archive, next_uid: std::cell::Cell::new(1) }
    }

    /// Store a message in a mailbox.
    ///
    /// Inputs: the Message-ID, the date, the ids it answers, the mailbox,
    /// the flags of its copy and whether it carries a file. Returns its thread.
    fn mail(&self, id: &str, date: i64, answers: &[&str], mailbox: MailboxId, flags: Flags, file: bool) -> ThreadId {
        let attachments = if file {
            vec![ParsedAttachment {
                filename: Some("a.pdf".to_string()),
                mime: "application/pdf".to_string(),
                size: 1,
                content_id: None,
                inline: false,
                text: None,
            }]
        } else {
            Vec::new()
        };
        let message = ParsedMessage {
            message_id: id.to_string(),
            date: Some(date),
            references: answers.iter().map(|a| a.to_string()).collect(),
            attachments,
            ..Default::default()
        };
        let uid = self.next_uid.get();
        self.next_uid.set(uid + 1);
        let location = Location { mailbox, uid, flags, modseq: None };
        self.store.ingest(&location, id.as_bytes(), &message).unwrap().thread
    }

    /// The threads of the inbox under a filter, in list order.
    ///
    /// Input: the filter. Returns the thread ids.
    fn inbox(&self, filter: ConversationFilter) -> Vec<i64> {
        self.store
            .list_conversations_filtered(Scope::Mailbox(self.inbox), filter, &[], 0, 100)
            .unwrap()
            .into_iter()
            .map(|c| c.newest.thread.0)
            .collect()
    }
}

/// A filter with only the given parts on.
fn filter(unread: bool, starred: bool, attachments: bool) -> ConversationFilter {
    ConversationFilter { unread, starred, attachments }
}

/// Each filter keeps the conversations with a matching message, and
/// filters together keep those that satisfy every one.
#[test]
fn filters_keep_matching_conversations_alone_and_together() {
    let f = Fixture::new();
    let read = f.mail("read@x", 100, &[], f.inbox, Flags::SEEN, false);
    let unread = f.mail("unread@x", 200, &[], f.inbox, NEW, false);
    let starred = f.mail("starred@x", 300, &[], f.inbox, Flags(Flags::SEEN.0 | Flags::FLAGGED.0), false);
    let file = f.mail("file@x", 400, &[], f.inbox, Flags::SEEN, true);
    let unread_file = f.mail("unread-file@x", 500, &[], f.inbox, NEW, true);

    assert_eq!(f.inbox(filter(false, false, false)), vec![unread_file.0, file.0, starred.0, unread.0, read.0]);
    assert_eq!(f.inbox(filter(true, false, false)), vec![unread_file.0, unread.0]);
    assert_eq!(f.inbox(filter(false, true, false)), vec![starred.0]);
    assert_eq!(f.inbox(filter(false, false, true)), vec![unread_file.0, file.0]);
    assert_eq!(f.inbox(filter(true, false, true)), vec![unread_file.0]);
    assert!(f.inbox(filter(true, true, false)).is_empty());
}

/// No filter lists exactly what the plain list does.
#[test]
fn an_empty_filter_is_the_plain_list() {
    let f = Fixture::new();
    f.mail("a@x", 100, &[], f.inbox, NEW, true);
    f.mail("b@x", 200, &[], f.inbox, Flags::SEEN, false);
    assert!(ConversationFilter::default().is_empty());
    assert_eq!(
        f.store
            .list_conversations_filtered(Scope::Mailbox(f.inbox), ConversationFilter::default(), &[], 0, 10)
            .unwrap(),
        f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap()
    );
}

/// A conversation matches by any of its messages in the list's mailbox:
/// an older unread message or an older file keeps it, and it stays one row
/// showing its newest message. Messages outside the mailbox do not count.
#[test]
fn a_conversation_matches_by_any_of_its_messages_in_the_mailbox() {
    let f = Fixture::new();
    let a = f.mail("a1@x", 100, &[], f.inbox, NEW, true);
    f.mail("a2@x", 300, &["a1@x"], f.inbox, Flags::SEEN, false);
    let b = f.mail("b1@x", 200, &[], f.inbox, Flags::SEEN, false);
    f.mail("b2@x", 50, &["b1@x"], f.archive, NEW, true);

    let rows =
        f.store.list_conversations_filtered(Scope::Mailbox(f.inbox), filter(true, false, true), &[], 0, 10).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].newest.thread, a);
    assert_eq!(rows[0].newest.date, Some(300));
    assert!(!f.inbox(filter(true, false, false)).contains(&b.0));
}

/// Windows count filtered rows, so paging skips nothing and repeats nothing.
#[test]
fn offset_and_limit_count_filtered_rows() {
    let f = Fixture::new();
    let mut unread = Vec::new();
    for n in 0..6 {
        let flags = if n % 2 == 0 { NEW } else { Flags::SEEN };
        let thread = f.mail(&format!("m{n}@x"), 100 + n, &[], f.inbox, flags, false);
        if n % 2 == 0 {
            unread.push(thread.0);
        }
    }
    unread.reverse();
    let page = |offset: usize| -> Vec<i64> {
        f.store
            .list_conversations_filtered(Scope::Mailbox(f.inbox), filter(true, false, false), &[], offset, 2)
            .unwrap()
            .into_iter()
            .map(|c| c.newest.thread.0)
            .collect()
    };
    assert_eq!(page(0), unread[0..2]);
    assert_eq!(page(2), unread[2..3]);
}

/// Kept conversations are listed although they no longer match, in their
/// usual place, while they are in the mailbox; elsewhere they are not.
#[test]
fn kept_conversations_stay_listed_while_in_the_mailbox() {
    let f = Fixture::new();
    let unread = f.mail("unread@x", 100, &[], f.inbox, NEW, false);
    let read = f.mail("read@x", 200, &[], f.inbox, Flags::SEEN, false);
    let other = f.mail("other@x", 300, &[], f.inbox, Flags::SEEN, false);
    let archived = f.mail("archived@x", 400, &[], f.archive, Flags::SEEN, false);
    let list = |keep: &[ThreadId]| -> Vec<i64> {
        f.store
            .list_conversations_filtered(Scope::Mailbox(f.inbox), filter(true, false, false), keep, 0, 10)
            .unwrap()
            .into_iter()
            .map(|c| c.newest.thread.0)
            .collect()
    };
    assert_eq!(list(&[]), vec![unread.0]);
    assert_eq!(list(&[read, archived]), vec![read.0, unread.0]);
    assert!(!list(&[read]).contains(&other.0));
    // With no filter on, keeping changes nothing.
    let plain = f.store.list_conversations(Scope::Mailbox(f.inbox), 0, 10).unwrap();
    let kept =
        f.store.list_conversations_filtered(Scope::Mailbox(f.inbox), ConversationFilter::default(), &[read], 0, 10);
    assert_eq!(kept.unwrap(), plain);
}
