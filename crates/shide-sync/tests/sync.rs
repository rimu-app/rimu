//! Sync tests against the scripted fake IMAP server.

mod fake_imap;

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};

use fake_imap::{FakeMailbox, FakeMessage, Mailboxes};
use shide_core::Core;
use shide_store::{AccountId, Flags, MailboxRole};
use shide_sync::{login, sync_account, watch_mailbox, SyncError, SyncReport};
use tokio::net::TcpStream;

/// Password the fake server accepts.
const PASSWORD: &str = "test-password";

/// Build a small raw message.
fn raw(id: &str, subject: &str, body: &str) -> Vec<u8> {
    format!(
        "Message-ID: <{id}>\r\nFrom: Anna <anna@example.com>\r\nSubject: {subject}\r\n\
         Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\n{body}\r\n"
    )
    .into_bytes()
}

/// Build a fake message with flags.
fn message(flags: &str, raw: Vec<u8>) -> FakeMessage {
    FakeMessage { flags: flags.to_string(), raw }
}

/// A server with an inbox (two messages), an archive (one), a trash and a container.
fn server_state() -> Mailboxes {
    let mut boxes = BTreeMap::new();
    let mut inbox = FakeMailbox { attributes: "\\HasNoChildren".into(), uidvalidity: 1, ..Default::default() };
    inbox.messages.insert(1, message("", raw("1@x", "Invoice for November", "Please pay the invoice.")));
    inbox.messages.insert(2, message("\\Seen \\Flagged", raw("2@x", "Lunch", "Pizza?")));
    let mut archive =
        FakeMailbox { attributes: "\\HasNoChildren \\Archive".into(), uidvalidity: 1, ..Default::default() };
    archive.messages.insert(7, message("\\Seen", raw("3@x", "Old invoice", "Last year's invoice.")));
    boxes.insert("INBOX".to_string(), inbox);
    boxes.insert("Archive".to_string(), archive);
    boxes.insert(
        "Trash".to_string(),
        FakeMailbox { attributes: "\\Trash".into(), uidvalidity: 1, ..Default::default() },
    );
    boxes.insert("[Folders]".to_string(), FakeMailbox { attributes: "\\Noselect".into(), ..Default::default() });
    Arc::new(Mutex::new(boxes))
}

/// Open a core with one account.
fn core() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    (dir, core, account)
}

/// Connect, log in and run one sync pass.
async fn sync(core: &Core, account: AccountId, addr: std::net::SocketAddr) -> SyncReport {
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let report = sync_account(core, account, &mut session).await.unwrap();
    session.logout().await.unwrap();
    report
}

/// Subjects found by a search, sorted.
fn found(core: &Core, query: &str) -> Vec<String> {
    while core.index_pending(100).unwrap() > 0 {}
    let mut subjects: Vec<String> =
        core.search(query, 10, 0).unwrap().rows.into_iter().map(|r| r.summary.subject).collect();
    subjects.sort();
    subjects
}

#[tokio::test(flavor = "multi_thread")]
async fn first_sync_downloads_everything_and_makes_it_searchable() {
    let state = server_state();
    let addr = fake_imap::start(state, PASSWORD).await;
    let (_dir, core, account) = core();

    let report = sync(&core, account, addr).await;
    assert_eq!((report.mailboxes, report.downloaded, report.new_messages), (3, 3, 3), "{report:?}");

    let boxes = core.store().mailboxes(account).unwrap();
    let roles: Vec<_> = boxes.iter().map(|m| (m.name.as_str(), m.role)).collect();
    assert_eq!(
        roles,
        vec![
            ("Archive", Some(MailboxRole::Archive)),
            ("INBOX", Some(MailboxRole::Inbox)),
            ("Trash", Some(MailboxRole::Trash))
        ]
    );
    let inbox = boxes[1].id;
    assert_eq!((boxes[1].uidvalidity, boxes[1].uidnext), (Some(1), Some(3)));
    let list = core.store().list_mailbox(inbox, 0, 10).unwrap();
    assert_eq!(list.len(), 2);
    let lunch = list.iter().find(|m| m.subject == "Lunch").unwrap();
    assert_eq!(lunch.flags, Flags::SEEN.with(Flags::FLAGGED));

    assert_eq!(found(&core, "invoce"), vec!["Invoice for November", "Old invoice"]);
    assert_eq!(found(&core, "is:unread"), vec!["Invoice for November"]);

    // A second pass with no server changes does nothing.
    let again = sync(&core, account, addr).await;
    assert_eq!(again, SyncReport { mailboxes: 3, ..Default::default() });
}

#[tokio::test(flavor = "multi_thread")]
async fn later_syncs_pick_up_new_mail_flags_moves_and_deletes() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    found(&core, "x");

    {
        let mut boxes = state.lock().unwrap();
        // New mail, a flag change, a move to the archive and a delete.
        let moved = boxes.get_mut("INBOX").unwrap().messages.remove(&1).unwrap();
        boxes.get_mut("INBOX").unwrap().messages.get_mut(&2).unwrap().flags = "\\Seen".into();
        boxes.get_mut("INBOX").unwrap().messages.insert(3, message("", raw("4@x", "Fresh news", "Hello again.")));
        boxes.get_mut("Archive").unwrap().messages.insert(8, moved);
        boxes.get_mut("Archive").unwrap().messages.remove(&7);
    }
    let report = sync(&core, account, addr).await;
    assert_eq!(
        report,
        SyncReport {
            mailboxes: 3,
            downloaded: 2,
            new_messages: 1,
            flag_changes: 1,
            removed_copies: 2,
            deleted_messages: 1,
            unparseable: 0
        }
    );

    assert_eq!(found(&core, "invoice in:archive"), vec!["Invoice for November"]);
    assert!(found(&core, "invoice in:inbox").is_empty());
    assert!(found(&core, "is:starred").is_empty());
    assert_eq!(found(&core, "news"), vec!["Fresh news"]);
    assert_eq!(found(&core, "old"), Vec::<String>::new());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_uidvalidity_change_resyncs_the_mailbox_without_duplicates() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;

    {
        let mut boxes = state.lock().unwrap();
        let inbox = boxes.get_mut("INBOX").unwrap();
        inbox.uidvalidity = 2;
        let old = std::mem::take(&mut inbox.messages);
        for (uid, msg) in old {
            inbox.messages.insert(uid + 100, msg);
        }
    }
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.new_messages, report.deleted_messages), (2, 0, 0), "{report:?}");
    assert_eq!(found(&core, "in:inbox").len(), 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_unchanged_highestmodseq_skips_the_mailbox() {
    let state = server_state();
    state.lock().unwrap().get_mut("INBOX").unwrap().highestmodseq = Some(10);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;

    // A real server bumps HIGHESTMODSEQ with every change. Changing a flag
    // without the bump shows that the mailbox is not even looked at.
    state.lock().unwrap().get_mut("INBOX").unwrap().messages.get_mut(&1).unwrap().flags = "\\Seen".into();
    assert_eq!(sync(&core, account, addr).await.flag_changes, 0);

    state.lock().unwrap().get_mut("INBOX").unwrap().highestmodseq = Some(11);
    assert_eq!(sync(&core, account, addr).await.flag_changes, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn watching_the_inbox_picks_up_new_mail_pushed_by_the_server() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    let stream = TcpStream::connect(addr).await.unwrap();
    let session = login(stream, "me@example.com", PASSWORD).await.unwrap();

    let (reports, mut seen) = tokio::sync::mpsc::unbounded_channel();
    let stop = tokio::sync::Notify::new();
    let watch = watch_mailbox(&core, account, "INBOX", session, |report| reports.send(*report).unwrap(), &stop);
    let driver = async {
        // The watch syncs once on start...
        assert_eq!(seen.recv().await.unwrap().downloaded, 2);
        // ...then idles until the server announces new mail.
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(3, message("", raw("9@x", "Pushed", "Hi.")));
        fake_imap::NEW_MAIL.notify_waiters();
        assert_eq!(seen.recv().await.unwrap().downloaded, 1);
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        stop.notify_one();
    };
    let (session, ()) = tokio::time::timeout(std::time::Duration::from_secs(10), async { tokio::join!(watch, driver) })
        .await
        .expect("watch did not finish in time");
    session.unwrap().logout().await.unwrap();
    assert_eq!(found(&core, "pushed"), vec!["Pushed"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_wrong_password_is_a_login_error() {
    let addr = fake_imap::start(server_state(), PASSWORD).await;
    let stream = TcpStream::connect(addr).await.unwrap();
    let err = login(stream, "me@example.com", "wrong").await.err().unwrap();
    assert!(matches!(err, SyncError::Login(_)), "{err:?}");
}
