//! After a recovery, mail whose files are still on this Mac is stored from
//! them and not downloaded, against the scripted fake IMAP server.

mod fake_imap;

use std::collections::BTreeMap;
use std::path::Path;
use std::sync::{Arc, Mutex};

use fake_imap::{FakeMailbox, FakeMessage, Mailboxes};
use rimu_core::{recover, Core};
use rimu_store::AccountId;
use rimu_sync::{login, sync_account, SyncReport};
use tokio::net::TcpStream;

/// Password the fake server accepts.
const PASSWORD: &str = "test-password";

/// A message with an id, a subject and a text.
fn raw(id: &str, text: &str) -> Vec<u8> {
    format!(
        "{id}From: Anna <anna@example.com>\r\nSubject: Invoice\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\n{text}\r\n"
    )
    .into_bytes()
}

/// A server whose Inbox holds three messages: two with a `Message-ID`, one
/// of them in a second folder too, and one without. Input: whether it is
/// Gmail.
fn server(gmail: bool) -> Mailboxes {
    let message =
        |raw: Vec<u8>, id: u64| FakeMessage { flags: "\\Seen".into(), raw, gmail_id: gmail.then_some(id) };
    let mailbox =
        |attributes: &str| FakeMailbox { attributes: attributes.into(), uidvalidity: 1, ..Default::default() };
    let mut inbox = mailbox("");
    inbox.messages.insert(1, message(raw("Message-ID: <one@x>\r\n", "Please pay."), 11));
    inbox.messages.insert(2, message(raw("Message-ID: <two@x>\r\n", "Please pay now."), 12));
    inbox.messages.insert(3, message(raw("", "Nobody knows my id."), 13));
    let mut other = mailbox(if gmail { "\\All" } else { "" });
    other.messages.insert(70, message(raw("Message-ID: <one@x>\r\n", "Please pay."), 11));
    let boxes = BTreeMap::from([("INBOX".to_string(), inbox), ("Other".to_string(), other)]);
    Arc::new(Mutex::new(boxes))
}

/// Connect, log in and run one sync pass.
async fn sync(core: &Core, account: AccountId, addr: std::net::SocketAddr) -> SyncReport {
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let report = sync_account(core, account, &mut session).await.unwrap();
    session.logout().await.unwrap();
    report
}

/// Overwrite the start of a data directory's database, and its log.
fn damage(dir: &Path) {
    let path = dir.join("store").join("rimu.db");
    let mut bytes = std::fs::read(&path).unwrap();
    bytes[..4096].fill(0x55);
    std::fs::write(&path, bytes).unwrap();
    // The log would put the first page right again.
    std::fs::write(path.with_extension("db-wal"), [0x55; 4096]).unwrap();
}

/// Only the message the server cannot name is downloaded; the others are
/// stored with their flags and copies as before. The next sync has nothing
/// left to do.
#[tokio::test(flavor = "multi_thread")]
async fn mail_that_is_still_here_is_not_downloaded_again() {
    for gmail in [false, true] {
        let addr = fake_imap::start(server(gmail), PASSWORD).await;
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let first = sync(&core, account, addr).await;
        assert_eq!((first.kept, first.new_messages), (0, 3));
        core.store().block_sender("spam@example.net", 1).unwrap();
        core.back_up_if_due(dir.path()).unwrap();
        drop(core);
        damage(dir.path());

        let report = recover(dir.path()).unwrap();
        assert_eq!(report.kept_files, 3);
        let core = Core::open(dir.path()).unwrap();
        assert_eq!(core.store().accounts().unwrap()[0].id, account);
        let again = sync(&core, account, addr).await;
        let copies = if gmail { 2 } else { 3 };
        assert_eq!((again.kept, again.downloaded, again.new_messages), (copies, 1, 3), "gmail: {gmail}");
        assert_eq!(again.linked, first.linked);
        for mailbox in core.store().mailboxes(account).unwrap() {
            let expected = if mailbox.name == "INBOX" { 3 } else { 1 };
            let listed = core.store().list_mailbox(mailbox.id, 0, 10).unwrap();
            assert_eq!(listed.len(), expected);
            assert!(listed.iter().all(|message| core.store().raw_message(message.doc_id).is_ok()));
        }
        let quiet = sync(&core, account, addr).await;
        assert_eq!((quiet.kept, quiet.downloaded, quiet.linked), (0, 0, 0));
    }
}
