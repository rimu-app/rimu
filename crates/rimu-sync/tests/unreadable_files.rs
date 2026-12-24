//! A message whose stored file is missing or damaged is downloaded again by
//! the next sync, as the same message, against the scripted fake IMAP server.

mod fake_imap;

use std::collections::BTreeMap;
use std::path::Path;
use std::sync::{Arc, Mutex};

use fake_imap::{FakeMailbox, FakeMessage, Mailboxes};
use rimu_core::Core;
use rimu_store::{
    AccountId, ContentHash, MailboxRole, MatchMode, RuleAction, RuleCondition, RuleDraft, RuleField, RuleTest,
};
use rimu_sync::{login, sync_account, SyncReport};
use tokio::net::TcpStream;

/// Password the fake server accepts.
const PASSWORD: &str = "test-password";

/// The message whose file is lost in every test.
const LOST: &[u8] = b"Message-ID: <lost@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: Invoice\r\n\
Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nPlease pay.\r\n";

/// Another message.
const KEPT: &[u8] = b"Message-ID: <kept@x>\r\nFrom: Bob <bob@example.com>\r\nSubject: Lunch\r\n\
Date: Mon, 16 Nov 2026 11:00:00 +0000\r\n\r\nPizza?\r\n";

/// A server whose Inbox holds both messages (UIDs 1 and 2) and says whether
/// anything changed (CONDSTORE), so an unchanged mailbox is skipped.
///
/// Input: whether it is Gmail, where the lost message is in All Mail too.
fn server(gmail: bool) -> Mailboxes {
    let message =
        |raw: &[u8], id: u64| FakeMessage { flags: "\\Seen".into(), raw: raw.to_vec(), gmail_id: gmail.then_some(id) };
    let mailbox = |attributes: &str| FakeMailbox {
        attributes: attributes.into(),
        uidvalidity: 1,
        highestmodseq: Some(5),
        ..Default::default()
    };
    let mut boxes = BTreeMap::new();
    let mut inbox = mailbox("");
    inbox.messages.insert(1, message(LOST, 11));
    inbox.messages.insert(2, message(KEPT, 12));
    boxes.insert("INBOX".to_string(), inbox);
    boxes.insert("Trash".to_string(), mailbox("\\Trash"));
    if gmail {
        let mut all = mailbox("\\All");
        all.messages.insert(70, message(LOST, 11));
        boxes.insert("[Gmail]/All Mail".to_string(), all);
    }
    Arc::new(Mutex::new(boxes))
}

/// Open a core with one account in a directory.
fn core(dir: &Path) -> (Core, AccountId) {
    let core = Core::open(dir).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    (core, account)
}

/// Connect, log in, run one sync pass and index what waits, as the app does.
async fn sync(core: &Core, account: AccountId, addr: std::net::SocketAddr) -> SyncReport {
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let report = sync_account(core, account, &mut session).await.unwrap();
    session.logout().await.unwrap();
    while core.index_pending(10).unwrap() > 0 {}
    report
}

/// Delete the file of the lost message and queue every message for the
/// index again, as after the index was rebuilt.
fn lose_file(core: &Core, dir: &Path) {
    let hex = ContentHash::of(LOST).to_hex();
    let folder = dir.join("store").join("messages").join(&hex[0..2]).join(&hex[2..4]);
    std::fs::remove_file(folder.join(format!("{hex}.eml.zst"))).unwrap();
    core.store().reset_indexed().unwrap();
    while core.index_pending(10).unwrap() > 0 {}
}

/// Every copy stored for the account: mailbox name, UID and message id.
fn copies(core: &Core, account: AccountId) -> Vec<(String, u32, u64)> {
    let mut found = Vec::new();
    for mailbox in core.store().mailboxes(account).unwrap() {
        for identity in core.store().copy_identities(mailbox.id).unwrap() {
            let listed = core.store().list_mailbox(mailbox.id, 0, 10).unwrap();
            let subject = if identity.message_id == "lost@x" { "Invoice" } else { "Lunch" };
            let id = listed.iter().find(|m| m.subject == subject).unwrap().doc_id;
            found.push((mailbox.name.clone(), identity.uid, id));
        }
    }
    found
}

/// The next sync fetches the message again although its copy is stored and
/// the server reports no change; it stays the same message with the same
/// copies, on Gmail too, where a stored message is otherwise only linked.
/// The rules, which run on new mail, do not run on it, and the sync after
/// that fetches nothing.
#[tokio::test(flavor = "multi_thread")]
async fn a_lost_file_is_downloaded_again_as_the_same_message() {
    for gmail in [false, true] {
        let state = server(gmail);
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let dir = tempfile::tempdir().unwrap();
        let (core, account) = core(dir.path());
        sync(&core, account, addr).await;
        let trash = |m: &rimu_store::Mailbox| m.role == Some(MailboxRole::Trash);
        let trash = core.store().mailboxes(account).unwrap().into_iter().find(trash).unwrap().id;
        core.create_rule(&RuleDraft {
            account,
            name: "File invoices".into(),
            enabled: true,
            mode: MatchMode::All,
            conditions: vec![RuleCondition {
                field: RuleField::Subject,
                test: RuleTest::Contains,
                text: "invoice".into(),
            }],
            actions: vec![RuleAction::MoveTo(Some(trash))],
        })
        .unwrap();
        let before = copies(&core, account);

        lose_file(&core, dir.path());
        assert_eq!(core.search("invoice", 10, 0).unwrap().rows.len(), 1, "the index still has it");
        assert_eq!(core.store().message_counts().unwrap(), (2, 1), "it waits for its file");

        let report = sync(&core, account, addr).await;
        assert_eq!((report.downloaded, report.new_messages), (1, 0), "gmail {gmail}: {report:?}");
        assert_eq!((report.deleted_messages, report.rules.applied()), (0, 0), "gmail {gmail}: {report:?}");
        assert_eq!(copies(&core, account), before, "gmail {gmail}");
        assert_eq!(core.store().message_counts().unwrap(), (2, 0), "gmail {gmail}");
        assert!(core.raw_message(before[0].2).is_ok());

        let report = sync(&core, account, addr).await;
        assert_eq!((report.downloaded, report.linked), (0, 0), "gmail {gmail}: {report:?}");
        let kept: usize = state.lock().unwrap().values().map(|mailbox| mailbox.messages.len()).sum();
        assert_eq!(kept, if gmail { 3 } else { 2 }, "nothing changed on the server");
    }
}

/// A message deleted on the server while its file was lost goes as any
/// deleted message does.
#[tokio::test(flavor = "multi_thread")]
async fn a_lost_file_of_a_message_gone_from_the_server_is_not_waited_for() {
    let state = server(false);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let dir = tempfile::tempdir().unwrap();
    let (core, account) = core(dir.path());
    sync(&core, account, addr).await;
    lose_file(&core, dir.path());
    state.lock().unwrap().get_mut("INBOX").unwrap().messages.remove(&1);
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.deleted_messages), (0, 1), "{report:?}");
    assert_eq!(core.store().message_counts().unwrap(), (1, 0));
}
