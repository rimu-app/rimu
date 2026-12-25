//! A fake IMAP server and a core with one account that has downloaded its
//! mail, for tests of what the queued actions do on the server.

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};

use rimu_core::Core;
use rimu_store::{AccountId, MailboxId};
use rimu_sync::{flush_actions, login, sync_account, FlushReport, SyncReport};
use tokio::net::TcpStream;

use crate::fake_imap::{self, FakeMailbox, FakeMessage, Mailboxes};

/// Password the fake server accepts.
const PASSWORD: &str = "test-password";

/// The current time as Unix seconds.
pub fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// Build a fake message whose Message-ID and subject are made from a number.
pub fn message(number: u32, flags: &str) -> FakeMessage {
    let raw = format!(
        "Message-ID: <{number}@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: Note {number}\r\n\
         Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nText {number}.\r\n"
    );
    FakeMessage { flags: flags.to_string(), raw: raw.into_bytes(), gmail_id: None }
}

/// Build a mailbox from LIST attributes and messages by UID.
pub fn mailbox(attributes: &str, messages: impl IntoIterator<Item = (u32, FakeMessage)>) -> FakeMailbox {
    FakeMailbox {
        attributes: attributes.into(),
        uidvalidity: 1,
        messages: messages.into_iter().collect(),
        ..Default::default()
    }
}

/// A server, and a core with one account that has downloaded its mail.
pub struct Fixture {
    /// Keeps the store's directory alive.
    _dir: tempfile::TempDir,
    /// The core.
    pub core: Core,
    /// The account.
    pub account: AccountId,
    /// The server's mailboxes.
    pub state: Mailboxes,
    /// The server's address.
    pub addr: std::net::SocketAddr,
}

impl Fixture {
    /// Start a server with these mailboxes and download everything.
    pub async fn new(boxes: Vec<(&str, FakeMailbox)>) -> Self {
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
    pub async fn sync(&self) -> SyncReport {
        let stream = TcpStream::connect(self.addr).await.unwrap();
        let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
        sync_account(&self.core, self.account, &mut session).await.unwrap()
    }

    /// Connect, log in and send the due actions.
    pub async fn flush(&self) -> rimu_sync::Result<FlushReport> {
        self.flush_at(now()).await
    }

    /// [`Fixture::flush`] at a time, in Unix seconds.
    pub async fn flush_at(&self, time: i64) -> rimu_sync::Result<FlushReport> {
        let stream = TcpStream::connect(self.addr).await.unwrap();
        let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
        flush_actions(&self.core, self.account, &mut session, time).await
    }

    /// Change a mailbox on the server.
    pub fn on_server<T>(&self, name: &str, change: impl FnOnce(&mut FakeMailbox) -> T) -> T {
        change(self.state.lock().unwrap().get_mut(name).unwrap())
    }

    /// A mailbox's id.
    pub fn id(&self, name: &str) -> MailboxId {
        self.core.store().mailboxes(self.account).unwrap().into_iter().find(|m| m.name == name).unwrap().id
    }
}
