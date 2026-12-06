//! Outbox sending tests against the scripted fake SMTP server.

mod fake_smtp;

use std::sync::{Arc, Mutex};
use std::time::Duration;

use fake_smtp::Mailbag;
use mail_send::SmtpClientBuilder;
use rimu_core::{Core, Draft};
use rimu_model::Address;
use rimu_store::{AccountId, OutboxState};
use rimu_sync::{deliver_account, send_due, Credential, DeliveryReport, SendReport};

/// Open a core with one account.
fn core() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    (dir, core, account)
}

/// A draft to one recipient.
fn draft(account: AccountId, to: &str, subject: &str) -> Draft {
    Draft {
        account,
        from: None,
        to: vec![Address { name: None, email: Some(to.to_string()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: subject.to_string(),
        markdown: "Hello **there**.".to_string(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
    }
}

/// Connect to the fake server and send what is due.
async fn send(core: &Core, account: AccountId, addr: std::net::SocketAddr, needs_copy: bool, now: i64) -> SendReport {
    let mut client = SmtpClientBuilder::new_with_tls_connector("127.0.0.1", addr.port(), rimu_sync_test_connector())
        .credentials(("me@example.com", "test-password"))
        .connect_plain()
        .await
        .unwrap();
    let report = send_due(core, account, &mut client, needs_copy, now).await.unwrap();
    client.quit().await.unwrap();
    report
}

/// A TLS connector that is never used (the tests connect in plain text).
fn rimu_sync_test_connector() -> tokio_rustls::TlsConnector {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let config = rustls::ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_root_certificates(rustls::RootCertStore::empty())
        .with_no_client_auth();
    tokio_rustls::TlsConnector::from(Arc::new(config))
}

#[tokio::test(flavor = "multi_thread")]
async fn due_mail_is_delivered_once_and_leaves_the_outbox() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (_dir, core, account) = core();
    core.send(&draft(account, "anna@example.com", "Now"), Duration::ZERO).unwrap();
    core.send(&draft(account, "bob@example.com", "Later"), Duration::from_secs(3600)).unwrap();

    let far_future = i64::MAX / 2;
    // "Later" is still inside its undo window; only "Now" goes.
    let report = send(&core, account, addr, false, unix_now()).await;
    assert_eq!(report, SendReport { sent: 1, ..Default::default() });
    {
        let delivered = bag.lock().unwrap();
        assert_eq!(delivered.len(), 1);
        assert_eq!(delivered[0].mail_from, "me@example.com");
        assert_eq!(delivered[0].rcpt_to, vec!["anna@example.com"]);
        assert!(delivered[0].data.contains("Subject: Now") && delivered[0].data.contains("<strong>there</strong>"));
    }
    assert_eq!(core.store().outbox(account).unwrap().len(), 1, "only the delayed message is left");

    // Nothing is sent twice; the delayed message goes once its time has come.
    assert_eq!(send(&core, account, addr, false, unix_now()).await, SendReport::default());
    assert_eq!(send(&core, account, addr, false, far_future).await.sent, 1);
    assert_eq!(bag.lock().unwrap().len(), 2);
    assert!(core.store().outbox(account).unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn refused_mail_is_parked_deferred_mail_retried_and_good_mail_still_goes() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (_dir, core, account) = core();
    core.send(&draft(account, "nobody@refused.example", "Bad"), Duration::ZERO).unwrap();
    core.send(&draft(account, "slow@busy.example", "Slow"), Duration::ZERO).unwrap();
    core.send(&draft(account, "anna@example.com", "Good"), Duration::ZERO).unwrap();

    let report = send(&core, account, addr, true, unix_now()).await;
    assert_eq!(report, SendReport { sent: 1, failed: 1, deferred: 1 });
    assert_eq!(bag.lock().unwrap().len(), 1);

    let states: Vec<(String, OutboxState)> =
        core.store().outbox(account).unwrap().into_iter().map(|item| (item.subject, item.state)).collect();
    assert_eq!(
        states,
        vec![
            ("Bad".to_string(), OutboxState::Failed),
            ("Slow".to_string(), OutboxState::Queued),
            ("Good".to_string(), OutboxState::Sent),
        ],
        "the good message waits for its copy to the Sent mailbox"
    );
    let bad = &core.store().outbox(account).unwrap()[0];
    assert!(bad.last_error.as_deref().unwrap().contains("550"), "{:?}", bad.last_error);
}

/// The current time as Unix seconds.
fn unix_now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

#[tokio::test(flavor = "multi_thread")]
async fn a_delivery_pass_contacts_no_server_when_nothing_is_due() {
    let (_dir, core, account) = core();
    // No servers are configured: a pass with nothing to do must still succeed.
    let stored = core.store().account(account).unwrap();
    let password = Credential::Password("test-password".into());
    assert_eq!(deliver_account(&core, &stored, &password).await.unwrap(), DeliveryReport::default());

    // Mail inside its undo window is not due yet either.
    core.send(&draft(account, "anna@example.com", "Later"), Duration::from_secs(3600)).unwrap();
    assert_eq!(deliver_account(&core, &stored, &password).await.unwrap(), DeliveryReport::default());

    // Due mail without an SMTP server is reported, and the message stays queued with the reason.
    core.send(&draft(account, "anna@example.com", "Now"), Duration::ZERO).unwrap();
    let report = deliver_account(&core, &stored, &password).await.unwrap();
    let error = report.send_error.expect("the failure to send is reported");
    assert!(error.contains("no SMTP server is configured"), "{error}");
    let outbox = core.store().outbox(account).unwrap();
    assert_eq!(outbox.len(), 2);
    let now = outbox.iter().find(|item| item.subject == "Now").unwrap();
    assert_eq!((now.state, now.attempts, now.last_error.as_deref()), (OutboxState::Queued, 1, Some(error.as_str())));
}

#[tokio::test(flavor = "multi_thread")]
async fn accepted_mail_is_filed_in_sent_locally_at_once() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (_dir, core, account) = core();
    let sent = core.store().upsert_mailbox(account, "Sent", Some(rimu_store::MailboxRole::Sent)).unwrap();
    core.send(&draft(account, "anna@example.com", "Filed"), Duration::ZERO).unwrap();

    let report = send(&core, account, addr, true, unix_now()).await;
    assert_eq!(report.sent, 1);
    let listed = core.store().list_conversations(rimu_store::Scope::Mailbox(sent), 0, 10).unwrap();
    assert_eq!(listed.iter().map(|c| c.newest.subject.as_str()).collect::<Vec<_>>(), vec!["Filed"]);
    assert!(core.store().waiting_outgoing().unwrap().is_empty());
}
