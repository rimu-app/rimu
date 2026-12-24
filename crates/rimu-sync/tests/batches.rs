//! Actions on many messages at once against the scripted fake IMAP server.

mod fake_imap;

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};

use fake_imap::{FakeMailbox, FakeMessage, Mailboxes};
use rimu_core::Core;
use rimu_store::{AccountId, BatchUndo, Flags, MailboxId, Scope};
use rimu_sync::{flush_actions, login, sync_account, FlushReport, SyncReport};
use tokio::net::TcpStream;

/// Password the fake server accepts.
const PASSWORD: &str = "test-password";

/// The current time as Unix seconds.
fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// Build a fake message whose Message-ID and subject are made from a number.
fn message(number: u32, flags: &str) -> FakeMessage {
    let raw = format!(
        "Message-ID: <{number}@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: Note {number}\r\n\
         Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nText {number}.\r\n"
    );
    FakeMessage { flags: flags.to_string(), raw: raw.into_bytes(), gmail_id: None }
}

/// Build a mailbox from LIST attributes and messages by UID.
fn mailbox(attributes: &str, messages: impl IntoIterator<Item = (u32, FakeMessage)>) -> FakeMailbox {
    FakeMailbox {
        attributes: attributes.into(),
        uidvalidity: 1,
        messages: messages.into_iter().collect(),
        ..Default::default()
    }
}

/// A server, and a core with one account that has downloaded its mail.
struct Fixture {
    /// Keeps the store's directory alive.
    _dir: tempfile::TempDir,
    /// The core.
    core: Core,
    /// The account.
    account: AccountId,
    /// The server's mailboxes.
    state: Mailboxes,
    /// The server's address.
    addr: std::net::SocketAddr,
}

impl Fixture {
    /// Start a server with these mailboxes and download everything.
    async fn new(boxes: Vec<(&str, FakeMailbox)>) -> Self {
        let boxes: BTreeMap<String, FakeMailbox> =
            boxes.into_iter().map(|(name, mailbox)| (name.to_string(), mailbox)).collect();
        let state: Mailboxes = Arc::new(Mutex::new(boxes));
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let fixture = Self { _dir: dir, core, account, state, addr };
        fixture.sync().await;
        fixture
    }

    /// Connect, log in and run one sync pass.
    async fn sync(&self) -> SyncReport {
        let stream = TcpStream::connect(self.addr).await.unwrap();
        let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
        sync_account(&self.core, self.account, &mut session).await.unwrap()
    }

    /// Connect, log in and send the due actions.
    async fn flush(&self) -> rimu_sync::Result<FlushReport> {
        let stream = TcpStream::connect(self.addr).await.unwrap();
        let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
        flush_actions(&self.core, self.account, &mut session, now()).await
    }

    /// Change a mailbox on the server.
    fn on_server<T>(&self, name: &str, change: impl FnOnce(&mut FakeMailbox) -> T) -> T {
        change(self.state.lock().unwrap().get_mut(name).unwrap())
    }

    /// A mailbox's id.
    fn id(&self, name: &str) -> MailboxId {
        self.core.store().mailboxes(self.account).unwrap().into_iter().find(|m| m.name == name).unwrap().id
    }

    /// How many messages of a mailbox are unread here.
    fn unread(&self, name: &str) -> usize {
        let copies = self.core.store().mailbox_copies(self.id(name)).unwrap();
        copies.iter().filter(|(_, flags)| !flags.contains(Flags::SEEN)).count()
    }

    /// The UIDs that are unread on the server.
    fn unread_on_server(&self, name: &str) -> Vec<u32> {
        self.on_server(name, |m| {
            m.messages.iter().filter(|(_, msg)| !msg.flags.contains("\\Seen")).map(|(uid, _)| *uid).collect()
        })
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn mark_all_as_read_is_one_command_for_exactly_the_messages_that_were_there() {
    // UID 4 is one this app has not seen: the range around it must not cover it.
    let f = Fixture::new(vec![("INBOX", mailbox("", [1, 2, 3, 5, 6].map(|n| (n, message(n, "")))))]).await;
    let queued = f.core.store().enqueue_mark_all_read(Scope::Mailbox(f.id("INBOX")), 0, 0).unwrap();
    f.on_server("INBOX", |m| {
        m.messages.insert(4, message(4, ""));
        m.messages.insert(7, message(7, ""));
    });
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 5, rejected: 0 });
    assert_eq!(f.unread_on_server("INBOX"), vec![4, 7]);
    assert_eq!(f.on_server("INBOX", |m| m.changes.clone()), vec!["UID STORE 1:3,5:6 +FLAGS.SILENT (\\Seen)"]);
    let status = f.core.store().batch_status(queued.batch.unwrap()).unwrap().unwrap();
    assert_eq!((status.total, status.waiting, status.refused), (5, 0, 0));

    // Undone after it was sent: the same messages are unread again.
    let undone = f.core.undo_batch(queued.batch.unwrap()).unwrap();
    assert_eq!(undone, BatchUndo { undone: 5, too_late: 0 });
    assert_eq!(f.unread("INBOX"), 5);
    assert_eq!(f.flush().await.unwrap().applied, 5);
    assert_eq!(f.unread_on_server("INBOX"), vec![1, 2, 3, 4, 5, 6, 7]);
}

/// The connection breaks between two commands: what was sent stays sent, and
/// the next connection sends only the rest.
#[tokio::test(flavor = "multi_thread")]
async fn a_broken_connection_in_the_middle_is_picked_up_where_it_stopped() {
    let f = Fixture::new(vec![("INBOX", mailbox("", (1..=1_100).map(|n| (n, message(n, "")))))]).await;
    let queued = f.core.store().enqueue_mark_all_read(Scope::Mailbox(f.id("INBOX")), 0, 0).unwrap();
    f.on_server("INBOX", |m| m.drop_after_stores = Some(1));
    f.flush().await.unwrap_err();
    let status = f.core.store().batch_status(queued.batch.unwrap()).unwrap().unwrap();
    assert_eq!((status.total, status.waiting), (1_100, 600));
    assert!(status.last_error.is_some());
    assert_eq!(f.unread("INBOX"), 0, "still shown as read");

    f.on_server("INBOX", |m| {
        m.drop_after_stores = None;
        m.changes.clear();
    });
    assert_eq!(f.flush().await.unwrap().applied, 600);
    assert!(f.unread_on_server("INBOX").is_empty());
    let sent = ["501:1000", "1001:1100"].map(|set| format!("UID STORE {set} +FLAGS.SILENT (\\Seen)"));
    assert_eq!(f.on_server("INBOX", |m| m.changes.clone()), sent);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_batch_is_rolled_back_with_the_servers_reason() {
    let f = Fixture::new(vec![
        ("INBOX", mailbox("", [1, 2].map(|n| (n, message(n, ""))))),
        ("Read only", mailbox("", [3, 4].map(|n| (n, message(n, ""))))),
    ])
    .await;
    f.on_server("Read only", |m| m.refuse_store = true);
    let scope = [f.id("INBOX"), f.id("Read only")];
    let queued = f.core.store().enqueue_mark_all_read(Scope::Mailboxes(&scope), 0, 0).unwrap();
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 2, rejected: 2 });
    assert_eq!((f.unread("INBOX"), f.unread("Read only")), (0, 2));
    let status = f.core.store().batch_status(queued.batch.unwrap()).unwrap().unwrap();
    assert_eq!((status.waiting, status.refused), (0, 2));
    assert!(status.last_error.unwrap().contains("flags cannot be changed"));
}

/// UIDs of the old numbering name other messages: nothing is sent.
#[tokio::test(flavor = "multi_thread")]
async fn a_batch_is_not_sent_to_a_renumbered_mailbox() {
    let f = Fixture::new(vec![("INBOX", mailbox("", [1, 2].map(|n| (n, message(n, "")))))]).await;
    let queued = f.core.store().enqueue_mark_all_read(Scope::Mailbox(f.id("INBOX")), 0, 0).unwrap();
    f.on_server("INBOX", |m| m.uidvalidity = 2);
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 0, rejected: 2 });
    assert!(f.on_server("INBOX", |m| m.changes.is_empty()));
    assert_eq!(f.unread("INBOX"), 2);
    assert_eq!(f.core.store().batch_status(queued.batch.unwrap()).unwrap().unwrap().refused, 2);
}

/// Sync before the batch is sent keeps the local read marks.
#[tokio::test(flavor = "multi_thread")]
async fn sync_inside_the_undo_window_leaves_the_batch_alone() {
    let f = Fixture::new(vec![("INBOX", mailbox("", [1, 2].map(|n| (n, message(n, "")))))]).await;
    let queued = f
        .core
        .mark_all_read(Scope::Mailbox(f.id("INBOX")), std::time::Duration::from_secs(3_600))
        .unwrap();
    assert_eq!(f.sync().await.flag_changes, 0);
    assert_eq!((f.unread("INBOX"), f.unread_on_server("INBOX").len()), (0, 2));
    f.core.undo_batch(queued.batch.unwrap()).unwrap();
    f.sync().await;
    assert_eq!((f.unread("INBOX"), f.unread_on_server("INBOX").len()), (2, 2));
}
