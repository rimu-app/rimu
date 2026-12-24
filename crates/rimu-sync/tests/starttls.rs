//! Every way to the IMAP server respects an account set to STARTTLS.
//!
//! The certificate of the fake server is one this computer does not trust,
//! so none of these gets as far as a login; a whole round over STARTTLS is
//! tested next to `run_over` in `src/run.rs`.

mod fake_imap;
mod fake_tls;

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use fake_tls::{Front, Manner};
use rimu_core::Core;
use rimu_store::{Account, Flags, ImapSecurity};
use rimu_sync::{
    check_login, connect_tls, create_mailbox, deliver_account, push_inbox, run_account_with, ConnectProblem,
    Credential, ImapServer, PushEvent, ServerSettings, SmtpServer, SyncError,
};
use tokio::sync::Notify;

/// The password that must never be seen in clear.
const PASSWORD: &str = "test-password";

/// Start a front with an empty IMAP server behind it.
async fn front(manner: Manner) -> Front {
    let imap = fake_imap::start(Arc::new(Mutex::new(BTreeMap::new())), PASSWORD).await;
    fake_tls::start(imap, manner).await
}

/// A core with one account on the front, set to STARTTLS, with one flag
/// change waiting to be sent.
fn core_on(front: &Front) -> (tempfile::TempDir, Arc<Core>, Account) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let id = core.store().add_account("me@example.com", "Me").unwrap();
    core.store().set_secured_imap_server(id, "localhost", front.port, ImapSecurity::StartTls).unwrap();
    let inbox = core.store().upsert_mailbox(id, "INBOX", Some(rimu_store::MailboxRole::Inbox)).unwrap();
    let raw = b"Message-ID: <1@x>\r\nFrom: a@example.com\r\nSubject: Hi\r\n\r\nHello.\r\n";
    let at = rimu_store::Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    let doc = core.ingest(&at, raw).unwrap().doc_id;
    core.store().enqueue_set_flags(inbox, doc, Flags::SEEN, Flags::default(), 0, 0).unwrap();
    let account = core.store().account(id).unwrap();
    (dir, Arc::new(core), account)
}

/// The connection problem an error stands for; panics on any other error.
fn problem(error: SyncError) -> ConnectProblem {
    match error {
        SyncError::Connect { problem, .. } => problem,
        other => panic!("not a connection problem: {other:?}"),
    }
}

/// Reach the front in every way the app can: a round, a delivery pass, the
/// inbox watch, a folder change and the sign-in check. Returns what went
/// wrong in each, except for the watch, which tells only its text.
async fn try_every_way(front: &Front) -> Vec<ConnectProblem> {
    let (_dir, core, account) = core_on(front);
    let password = Credential::Password(PASSWORD.into());
    let mut problems = vec![
        problem(run_account_with(&core, &account, &password, &|_| {}).await.unwrap_err()),
        problem(deliver_account(&core, &account, &password).await.unwrap_err()),
        problem(create_mailbox(&core, &account, &password, "New").await.unwrap_err()),
    ];
    let settings = ServerSettings {
        imap: ImapServer { host: "localhost".into(), port: front.port, security: ImapSecurity::StartTls },
        smtp: SmtpServer { host: "localhost".into(), port: 1 },
    };
    problems.push(problem(check_login(&settings, "me@example.com", &password).await.unwrap_err()));

    let (events, mut seen) = tokio::sync::mpsc::unbounded_channel();
    let stop = Arc::new(Notify::new());
    let on_event = move |event: PushEvent| drop(events.send(event));
    let watching =
        tokio::spawn(push_inbox(core, account, Arc::new(password), on_event, Arc::new(Notify::new()), stop.clone()));
    assert_eq!(seen.recv().await, Some(PushEvent::Connecting));
    let failed = tokio::time::timeout(Duration::from_secs(20), seen.recv()).await.unwrap();
    assert!(matches!(failed, Some(PushEvent::Disconnected { .. })), "{failed:?}");
    stop.notify_one();
    watching.await.unwrap();
    problems
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_without_starttls_is_told_nothing() {
    let front = front(Manner::DoesNotOffer).await;
    assert_eq!(try_every_way(&front).await, vec![ConnectProblem::NotSecure; 4]);
    assert_eq!(*front.clear_lines.lock().unwrap(), vec!["T1 CAPABILITY"; 5]);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_certificate_is_checked_after_starttls() {
    let front = front(Manner::Offers).await;
    for problem in try_every_way(&front).await {
        assert!(
            matches!(problem, ConnectProblem::CertificateUntrusted | ConnectProblem::CertificateInvalid),
            "{problem:?}"
        );
    }
    assert_eq!(*front.clear_lines.lock().unwrap(), ["T1 CAPABILITY", "T2 STARTTLS"].repeat(5));
}

#[tokio::test(flavor = "multi_thread")]
async fn words_in_clear_after_starttls_end_the_connection() {
    let front = front(Manner::InjectsLater).await;
    let server = ImapServer { host: "localhost".into(), port: front.port, security: ImapSecurity::StartTls };
    assert_eq!(problem(connect_tls(&server).await.unwrap_err()), ConnectProblem::NotSecure);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_set_to_tls_is_not_spoken_to_in_clear() {
    let front = front(Manner::Offers).await;
    let server = ImapServer { host: "localhost".into(), port: front.port, security: ImapSecurity::Tls };
    assert_eq!(problem(connect_tls(&server).await.unwrap_err()), ConnectProblem::NotSecure);
    let clear = front.clear_lines.lock().unwrap().join("");
    assert!(!clear.contains("LOGIN") && !clear.contains("STARTTLS"), "{clear:?}");
}
