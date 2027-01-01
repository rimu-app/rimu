//! Answered and forwarded marks from sending to the server and back,
//! against the fake SMTP and IMAP servers.

mod fake_imap;
mod fake_smtp;

use std::collections::BTreeMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use fake_imap::{FakeMailbox, FakeMessage, Mailboxes};
use fake_smtp::Mailbag;
use mail_send::SmtpClientBuilder;
use rimu_core::{Core, Draft};
use rimu_model::{Address, DocId};
use rimu_store::{AccountId, Flags, MailboxId};
use rimu_sync::{login, send_due, sync_account, SendReport, SyncReport};
use tokio::net::TcpStream;

/// Password the fake IMAP server accepts.
const PASSWORD: &str = "test-password";
/// PERMANENTFLAGS of a server that keeps no keywords of its users' own.
const SYSTEM_FLAGS_ONLY: &str = "\\Seen \\Answered \\Flagged \\Deleted \\Draft $MDNSent";

/// A synced account with one message from Anna in its Inbox (UID 1).
struct Fixture {
    dir: tempfile::TempDir,
    core: Core,
    account: AccountId,
    server: Mailboxes,
    imap: SocketAddr,
    smtp: SocketAddr,
    outgoing: Mailbag,
    inbox: MailboxId,
    archive: MailboxId,
    anna: DocId,
}

/// Start the servers and run a first sync.
///
/// Input: the PERMANENTFLAGS the IMAP server names, if any.
async fn fixture(permanent_flags: Option<&'static str>) -> Fixture {
    let mailbox = |attributes: &str| FakeMailbox {
        attributes: attributes.into(),
        uidvalidity: 1,
        permanent_flags,
        ..Default::default()
    };
    let mut inbox = mailbox("");
    let raw = b"Message-ID: <a@x>\r\nFrom: Anna <anna@example.com>\r\nSubject: Plans\r\n\
                Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nShall we?\r\n";
    inbox.messages.insert(1, FakeMessage { flags: String::new(), raw: raw.to_vec(), gmail_id: None });
    let server: Mailboxes = Arc::new(Mutex::new(BTreeMap::from([
        ("INBOX".to_string(), inbox),
        ("Archive".to_string(), mailbox("\\Archive")),
    ])));
    let outgoing: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let imap = fake_imap::start(server.clone(), PASSWORD).await;
    let smtp = fake_smtp::start(outgoing.clone()).await;
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    sync(&core, account, imap).await;
    let named = |name: &str| core.store().mailboxes(account).unwrap().iter().find(|m| m.name == name).unwrap().id;
    let (inbox, archive) = (named("INBOX"), named("Archive"));
    let anna = core.store().list_mailbox(inbox, 0, 1).unwrap()[0].doc_id;
    Fixture { dir, core, account, server, imap, smtp, outgoing, inbox, archive, anna }
}

/// Connect, log in and run one sync pass.
async fn sync(core: &Core, account: AccountId, addr: SocketAddr) -> SyncReport {
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let report = sync_account(core, account, &mut session).await.unwrap();
    session.logout().await.unwrap();
    report
}

/// The current time as Unix seconds.
fn unix_now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// A TLS connector that is never used (the tests connect in plain text).
fn unused_tls() -> tokio_rustls::TlsConnector {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let config = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_root_certificates(rustls::RootCertStore::empty())
        .with_no_client_auth();
    tokio_rustls::TlsConnector::from(Arc::new(config))
}

impl Fixture {
    /// A draft to one address, not yet a reply or a forward.
    fn draft(&self, to: &str) -> Draft {
        Draft {
            account: self.account,
            from: None,
            to: vec![Address { name: None, email: Some(to.to_string()) }],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "Re: Plans".to_string(),
            markdown: "Yes.".to_string(),
            in_reply_to: None,
            forward_of: None,
            quoted: None,
            attachments: Vec::new(),
            encrypt: false,
            may_hold_original: false,
            adds_signature: None,
        }
    }

    /// Queue a reply to Anna's message, sent to the given address.
    fn reply(&self, to: &str) -> rimu_store::OutboxId {
        self.core.send(&Draft { in_reply_to: Some(self.anna), ..self.draft(to) }, Duration::ZERO).unwrap()
    }

    /// Queue a forward of Anna's message to Bob.
    fn forward(&self) -> rimu_store::OutboxId {
        let draft = Draft { forward_of: Some(self.anna), ..self.draft("bob@example.com") };
        self.core.send(&draft, Duration::ZERO).unwrap()
    }

    /// Send what is due over SMTP. Returns the report, or the error text of a broken pass.
    async fn send(&self) -> Result<SendReport, String> {
        let mut client = SmtpClientBuilder::new_with_tls_connector("127.0.0.1", self.smtp.port(), unused_tls())
            .credentials(("me@example.com", "test-password"))
            .connect_plain()
            .await
            .unwrap();
        send_due(&self.core, self.account, &mut client, false, unix_now()).await.map_err(|e| e.to_string())
    }

    /// Run a sync pass.
    async fn sync(&self) -> SyncReport {
        sync(&self.core, self.account, self.imap).await
    }

    /// The marks Anna's message shows, as (answered, forwarded).
    fn marks(&self) -> (bool, bool) {
        let flags = self.core.store().summaries(&[self.anna]).unwrap()[0].flags;
        (flags.contains(Flags::ANSWERED), flags.contains(Flags::FORWARDED))
    }

    /// The flags the server has on a message.
    fn on_server(&self, mailbox: &str, uid: u32) -> String {
        self.server.lock().unwrap()[mailbox].messages[&uid].flags.clone()
    }
}

/// The original is marked when the reply or forward has gone out, not
/// before, and the server hears of it with the next pass.
#[tokio::test(flavor = "multi_thread")]
async fn a_sent_reply_and_a_sent_forward_mark_their_original_here_and_on_the_server() {
    let f = fixture(Some("\\Seen \\Answered \\*")).await;
    f.reply("anna@example.com");
    assert_eq!(f.marks(), (false, false), "only queued");
    assert_eq!(f.send().await.unwrap().sent, 1);
    assert_eq!(f.marks(), (true, false));
    f.forward();
    assert_eq!(f.send().await.unwrap().sent, 1);
    assert_eq!(f.marks(), (true, true));

    let report = f.sync().await;
    assert_eq!((report.actions_applied, report.actions_rejected, report.flag_changes), (2, 0, 0), "{report:?}");
    assert_eq!(f.on_server("INBOX", 1), "\\Answered $Forwarded");
    let again = f.sync().await;
    assert_eq!((again.actions_applied, again.flag_changes), (0, 0));
    assert_eq!(f.marks(), (true, true));
}

/// Mail that did not go out for certain, or that answers nothing, marks nothing.
#[tokio::test(flavor = "multi_thread")]
async fn a_send_that_is_undone_refused_or_uncertain_marks_nothing() {
    let f = fixture(None).await;
    let undone = f.reply("anna@example.com");
    assert!(f.core.store().cancel_outgoing(undone).unwrap());
    f.reply("nobody@refused.example");
    assert_eq!(f.send().await.unwrap(), SendReport { failed: 1, ..Default::default() });
    let deferred = f.reply("slow@busy.example");
    assert_eq!(f.send().await.unwrap(), SendReport { deferred: 1, ..Default::default() });
    f.core.store().cancel_outgoing(deferred).unwrap();
    let cut = f.reply("anna@cut.example");
    f.send().await.unwrap_err();
    f.core.store().cancel_outgoing(cut).unwrap();
    f.reply("anna@drop.example");
    f.send().await.unwrap_err();
    f.core.send(&f.draft("anna@example.com"), Duration::ZERO).unwrap();
    assert_eq!(f.send().await.unwrap().sent, 1, "new mail");
    assert_eq!(f.marks(), (false, false));
    assert!(f.core.store().due_actions(f.account, i64::MAX).unwrap().is_empty());
}

/// A mark that cannot be stored does not fail the send, nor repeat it.
#[tokio::test(flavor = "multi_thread")]
async fn a_mark_that_cannot_be_stored_leaves_the_send_alone() {
    let f = fixture(None).await;
    let db = rusqlite::Connection::open(f.dir.path().join("store").join("rimu.db")).unwrap();
    db.execute_batch(
        "CREATE TRIGGER no_marks BEFORE UPDATE OF sent_marks ON message BEGIN SELECT raise(ABORT, 'no'); END;",
    )
    .unwrap();
    f.reply("anna@example.com");
    assert_eq!(f.send().await.unwrap(), SendReport { sent: 1, ..Default::default() });
    assert_eq!(f.send().await.unwrap(), SendReport::default());
    assert_eq!(f.outgoing.lock().unwrap().len(), 1);
    assert!(f.core.store().outbox(f.account).unwrap().is_empty());
    assert_eq!(f.marks(), (false, false));
}

/// A server that keeps no such keyword is not asked to, and the mark stays
/// here, also after it reported the message without it.
#[tokio::test(flavor = "multi_thread")]
async fn a_forwarded_mark_the_server_does_not_keep_stays_here() {
    let f = fixture(Some(SYSTEM_FLAGS_ONLY)).await;
    f.forward();
    f.reply("anna@example.com");
    f.send().await.unwrap();
    let report = f.sync().await;
    assert_eq!(report.actions_rejected, 0, "{report:?}");
    assert_eq!(f.on_server("INBOX", 1), "\\Answered");
    f.sync().await;
    assert_eq!(f.marks(), (true, true));

    // One that refuses the change outright takes nothing away either.
    let g = fixture(None).await;
    g.server.lock().unwrap().get_mut("INBOX").unwrap().refuse_store = true;
    g.reply("anna@example.com");
    g.send().await.unwrap();
    assert_eq!(g.sync().await.actions_rejected, 1);
    g.sync().await;
    assert_eq!(g.marks(), (true, false));
}

/// Marks set by another mail program are read, in any spelling, and go when
/// they are taken back there.
#[tokio::test(flavor = "multi_thread")]
async fn marks_of_other_mail_programs_are_read_back() {
    let f = fixture(None).await;
    for spelling in ["$Forwarded", "$forwarded", "Forwarded"] {
        let set = |flags: String| {
            f.server.lock().unwrap().get_mut("INBOX").unwrap().messages.get_mut(&1).unwrap().flags = flags
        };
        set(format!("\\Answered {spelling} $Other"));
        f.sync().await;
        assert_eq!(f.marks(), (true, true), "{spelling}");
        set(String::new());
        f.sync().await;
        assert_eq!(f.marks(), (false, false), "{spelling}");
    }
}

/// Answered, then archived before the reply went out: the server is told
/// where the message is now.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_archived_before_its_reply_went_out_is_marked_in_the_archive() {
    let f = fixture(None).await;
    f.reply("anna@example.com");
    f.core.move_to(f.inbox, f.anna, f.archive, Duration::ZERO).unwrap();
    f.send().await.unwrap();
    assert_eq!(f.marks(), (true, false));
    f.sync().await;
    f.sync().await;
    assert_eq!(f.on_server("Archive", 1), "\\Answered");
    assert_eq!(f.marks(), (true, false));
}
