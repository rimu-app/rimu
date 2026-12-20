//! Outbox sending tests against the scripted fake SMTP server.

mod fake_smtp;

use std::sync::{Arc, Mutex};
use std::time::Duration;

use fake_smtp::{Gate, Mailbag};
use mail_send::SmtpClientBuilder;
use rimu_core::{Core, CoreError, Draft};
use rimu_model::Address;
use rimu_store::{AccountId, OutboxState, MAY_HAVE_BEEN_DELIVERED};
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
        adds_signature: None,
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

/// Connect to the fake server and send what is due, for a pass that ends
/// with a broken connection.
///
/// Inputs as [`send`]. Returns the pass's error text.
async fn send_failing(core: &Core, account: AccountId, addr: std::net::SocketAddr, now: i64) -> String {
    let mut client = SmtpClientBuilder::new_with_tls_connector("127.0.0.1", addr.port(), rimu_sync_test_connector())
        .credentials(("me@example.com", "test-password"))
        .connect_plain()
        .await
        .unwrap();
    send_due(core, account, &mut client, false, now).await.expect_err("the connection breaks").to_string()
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

#[tokio::test(flavor = "multi_thread")]
async fn a_message_on_its_way_out_cannot_be_cancelled_or_edited_and_goes_once() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let gate = Arc::new(Gate::default());
    let addr = fake_smtp::start_gated(bag.clone(), gate.clone()).await;
    let (_dir, core, account) = core();
    let id = core.send(&draft(account, "anna@gated.example", "In flight"), Duration::ZERO).unwrap();

    let user = async {
        // The server has the message data and has not answered yet.
        gate.arrived.notified().await;
        assert_eq!(core.store().outgoing(id).unwrap().unwrap().state, OutboxState::Sending);
        assert!(!core.cancel_send(id).unwrap(), "too late to cancel");
        assert!(matches!(core.outgoing_to_draft(id), Err(CoreError::AlreadySending)));
        assert!(core.store().drafts().unwrap().is_empty(), "no editable copy to send again");
        gate.release.notify_one();
    };
    let (report, ()) = tokio::join!(send(&core, account, addr, false, unix_now()), user);
    assert_eq!(report, SendReport { sent: 1, ..Default::default() });
    assert!(core.store().outbox(account).unwrap().is_empty());

    assert_eq!(send(&core, account, addr, false, unix_now()).await, SendReport::default());
    assert_eq!(bag.lock().unwrap().len(), 1, "delivered exactly once");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_connection_lost_after_the_data_parks_the_message_as_possibly_delivered() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (_dir, core, account) = core();
    let id = core.send(&draft(account, "anna@drop.example", "Lost reply"), Duration::ZERO).unwrap();
    let later = core.send(&draft(account, "bob@example.com", "Next"), Duration::ZERO).unwrap();

    send_failing(&core, account, addr, unix_now()).await;
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!((item.state, item.attempts), (OutboxState::Failed, 1));
    let error = item.last_error.unwrap();
    assert!(error.starts_with(MAY_HAVE_BEEN_DELIVERED), "{error}");
    assert_eq!(core.store().outgoing(later).unwrap().unwrap().state, OutboxState::Queued, "not tried yet");

    // The next pass sends the other message and leaves this one for the user.
    assert_eq!(send(&core, account, addr, false, unix_now()).await, SendReport { sent: 1, ..Default::default() });
    let delivered: Vec<Vec<String>> = bag.lock().unwrap().iter().map(|d| d.rcpt_to.clone()).collect();
    assert_eq!(delivered, vec![vec!["anna@drop.example".to_string()], vec!["bob@example.com".to_string()]]);
    assert_eq!(core.store().outgoing(id).unwrap().unwrap().state, OutboxState::Failed);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_failure_before_the_data_leaves_the_message_queued_for_the_next_pass() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (_dir, core, account) = core();
    let cut = core.send(&draft(account, "anna@cut.example", "Cut"), Duration::ZERO).unwrap();
    send_failing(&core, account, addr, unix_now()).await;
    let item = core.store().outgoing(cut).unwrap().unwrap();
    assert_eq!((item.state, item.attempts), (OutboxState::Queued, 1));

    // A temporary refusal is tried again on every pass.
    core.store().cancel_outgoing(cut).unwrap();
    let slow = core.send(&draft(account, "slow@busy.example", "Slow"), Duration::ZERO).unwrap();
    for pass in 1..=2 {
        assert_eq!(send(&core, account, addr, false, unix_now()).await.deferred, 1);
        let item = core.store().outgoing(slow).unwrap().unwrap();
        assert_eq!((item.state, item.attempts), (OutboxState::Queued, pass));
    }
    assert!(bag.lock().unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_delivery_pass_recovers_a_message_left_sending() {
    let (_dir, core, account) = core();
    let id = core.send(&draft(account, "anna@example.com", "Interrupted"), Duration::ZERO).unwrap();
    // A send that was cut off by a crash: claimed, never settled.
    assert!(core.store().claim_outgoing(id).unwrap());

    let stored = core.store().account(account).unwrap();
    let password = Credential::Password("test-password".into());
    assert_eq!(deliver_account(&core, &stored, &password).await.unwrap(), DeliveryReport::default());
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!(item.state, OutboxState::Failed);
    assert!(item.last_error.unwrap().starts_with(MAY_HAVE_BEEN_DELIVERED));
    assert!(core.store().due_outgoing(account, i64::MAX / 2).unwrap().is_empty(), "not sent again by itself");
}

/// A message cancelled after the pass listed what is due and before it got
/// to that message is skipped: the pass goes on and sends the next one.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_cancelled_during_the_pass_is_skipped_and_the_next_one_goes() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let gate = Arc::new(Gate::default());
    let addr = fake_smtp::start_gated(bag.clone(), gate.clone()).await;
    let (_dir, core, account) = core();
    core.send(&draft(account, "anna@gated.example", "First"), Duration::ZERO).unwrap();
    let cancelled = core.send(&draft(account, "bob@example.com", "Cancelled"), Duration::ZERO).unwrap();
    core.send(&draft(account, "cleo@example.com", "Last"), Duration::ZERO).unwrap();

    let user = async {
        // The pass has listed all three and is sending the first.
        gate.arrived.notified().await;
        assert!(core.cancel_send(cancelled).unwrap());
        gate.release.notify_one();
    };
    let (report, ()) = tokio::join!(send(&core, account, addr, false, unix_now()), user);
    assert_eq!(report, SendReport { sent: 2, ..Default::default() });
    let delivered: Vec<Vec<String>> = bag.lock().unwrap().iter().map(|d| d.rcpt_to.clone()).collect();
    assert_eq!(delivered, vec![vec!["anna@gated.example".to_string()], vec!["cleo@example.com".to_string()]]);
    assert!(core.store().outbox(account).unwrap().is_empty());
}

/// A message whose stored file is missing fails on its own, with the reason
/// shown on it; the pass goes on and sends the next one.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_whose_file_is_missing_fails_alone() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (dir, core, account) = core();
    let broken = core.send(&draft(account, "anna@example.com", "Broken"), Duration::ZERO).unwrap();
    core.send(&draft(account, "bob@example.com", "Fine"), Duration::ZERO).unwrap();
    let raw = core.store().outgoing_raw(broken).unwrap();
    let name = format!("{}.eml.zst", rimu_store::ContentHash::of(&raw).to_hex());
    remove_named_file(dir.path(), &name);

    let report = send(&core, account, addr, false, unix_now()).await;
    assert_eq!(report, SendReport { sent: 1, failed: 1, ..Default::default() });
    assert_eq!(bag.lock().unwrap().len(), 1);
    let left = core.store().outbox(account).unwrap();
    assert_eq!((left.len(), left[0].id, left[0].state), (1, broken, OutboxState::Failed));
    assert!(left[0].last_error.is_some());
}

/// Delete the one file with a given name anywhere under a directory.
///
/// Inputs: the directory and the file name. Panics unless exactly one was found.
fn remove_named_file(dir: &std::path::Path, name: &str) {
    fn find(dir: &std::path::Path, name: &str, found: &mut Vec<std::path::PathBuf>) {
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                find(&path, name, found);
            } else if path.file_name().and_then(|n| n.to_str()) == Some(name) {
                found.push(path);
            }
        }
    }
    let mut found = Vec::new();
    find(dir, name, &mut found);
    assert_eq!(found.len(), 1, "{name}");
    std::fs::remove_file(&found[0]).unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_scheduled_message_goes_at_its_time_and_not_before() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (_dir, core, account) = core();
    let now = unix_now();
    let at = now + 3_600;
    let id = core.send_at(&draft(account, "anna@example.com", "Later"), None, at, now).unwrap();

    assert_eq!(send(&core, account, addr, true, now).await, SendReport::default(), "not before its time");
    assert_eq!(send(&core, account, addr, true, at - 1).await, SendReport::default());
    assert!(bag.lock().unwrap().is_empty());
    // The app was closed past the time: the message is simply due next time.
    assert_eq!(send(&core, account, addr, true, at + 86_400).await.sent, 1);
    let delivered = bag.lock().unwrap();
    assert_eq!(delivered.len(), 1);
    assert!(delivered[0].data.contains("Subject: Later"));
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!((item.state, item.scheduled), (OutboxState::Sent, false), "awaits its copy in Sent as any other");
    // Sent a day late: dated when it went, in the bytes sent and in the copy kept for Sent.
    let sent_at = rimu_mime::parse_message(delivered[0].data.as_bytes(), &rimu_mime::no_extract).unwrap().date;
    assert_eq!(sent_at, Some(at + 86_400));
    let kept = core.store().outgoing_raw(id).unwrap();
    assert_eq!(rimu_mime::parse_message(&kept, &rimu_mime::no_extract).unwrap().date, Some(at + 86_400));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_scheduled_message_sent_early_is_dated_when_it_goes_and_an_ordinary_one_when_queued() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (_dir, core, account) = core();
    let now = unix_now();
    let later = core.send_at(&draft(account, "anna@example.com", "Later"), None, now + 86_400, now).unwrap();
    core.send(&draft(account, "anna@example.com", "Plain"), Duration::ZERO).unwrap();
    assert!(core.send_now(later).unwrap());

    assert_eq!(send(&core, account, addr, true, now + 600).await.sent, 2);

    let delivered = bag.lock().unwrap();
    let date = |subject: &str| {
        let message = delivered.iter().find(|m| m.data.contains(&format!("Subject: {subject}"))).unwrap();
        rimu_mime::parse_message(message.data.as_bytes(), &rimu_mime::no_extract).unwrap().date.unwrap()
    };
    assert_eq!(date("Later"), now + 600, "never the future time it was scheduled for");
    assert!((now..=now + 5).contains(&date("Plain")), "an ordinary message keeps the date it was written");
    let kept = core.store().outgoing_raw(later).unwrap();
    assert_eq!(rimu_mime::parse_message(&kept, &rimu_mime::no_extract).unwrap().date, Some(now + 600));
}

#[tokio::test(flavor = "multi_thread")]
async fn mail_to_be_signed_goes_signed_or_not_at_all() {
    use rimu_core::{generate_pgp_key, OutgoingSigning, COULD_NOT_SIGN};
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (_dir, core, account) = core();
    let key = generate_pgp_key("Me", "me@example.com").unwrap();
    assert!(core.set_pgp_secret_key("me@example.com", Some(&key.secret)));
    core.set_pgp_keys_read(true);
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let id = core.send(&draft(account, "anna@example.com", "Signed"), Duration::ZERO).unwrap();

    // The key is gone when the message is due: nothing is handed to the
    // server, and the Outbox says why.
    core.set_pgp_secret_key("me@example.com", None);
    let report = send(&core, account, addr, true, unix_now()).await;
    assert_eq!(report, SendReport { failed: 1, ..Default::default() });
    assert!(bag.lock().unwrap().is_empty(), "an unsigned copy never leaves");
    let parked = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!(parked.state, OutboxState::Failed);
    assert_eq!(parked.last_error.as_deref(), Some(format!("{COULD_NOT_SIGN} PGP key missing").as_str()));

    // With the key back, Retry sends it signed, and the copy for Sent is
    // the signed message.
    assert!(core.set_pgp_secret_key("me@example.com", Some(&key.secret)));
    assert!(core.store().retry_outgoing(id).unwrap());
    let report = send(&core, account, addr, true, unix_now()).await;
    assert_eq!(report, SendReport { sent: 1, ..Default::default() });
    let delivered = bag.lock().unwrap();
    assert_eq!(delivered.len(), 1);
    assert!(delivered[0].data.contains("multipart/signed"), "{}", delivered[0].data);
    assert!(delivered[0].data.contains("-----BEGIN PGP SIGNATURE-----"), "{}", delivered[0].data);
    assert!(delivered[0].data.contains("Subject: Signed"), "{}", delivered[0].data);
    let copy = String::from_utf8(core.store().outgoing_raw(id).unwrap()).unwrap();
    assert!(copy.contains("multipart/signed") && copy.contains("-----BEGIN PGP SIGNATURE-----"), "{copy}");
}

/// Review of outgoing signing, finding 1: a run that has not read the
/// user's keys (the command-line tool's `sync`) meets a message the app
/// queued to be signed. It neither sends it unsigned nor marks it as
/// missing its key: the message waits for a run that has the keys.
#[tokio::test(flavor = "multi_thread")]
async fn a_run_without_the_keys_leaves_mail_to_be_signed_waiting() {
    use rimu_core::{generate_pgp_key, OutgoingSigning, COULD_NOT_SIGN};
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (dir, core, account) = core();
    let key = generate_pgp_key("Me", "me@example.com").unwrap();
    assert!(core.set_pgp_secret_key("me@example.com", Some(&key.secret)));
    core.set_pgp_keys_read(true);
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let id = core.send(&draft(account, "anna@example.com", "Signed"), Duration::ZERO).unwrap();
    drop(core);

    let bare = rimu_core::Core::open(dir.path()).unwrap();
    let report = send(&bare, account, addr, true, unix_now()).await;
    assert_eq!(report, SendReport { deferred: 1, ..Default::default() });
    assert!(bag.lock().unwrap().is_empty(), "an unsigned copy never leaves");
    let waiting = bare.store().outgoing(id).unwrap().unwrap();
    assert_eq!(waiting.state, OutboxState::Queued, "not failed: nothing is known to be wrong with it");
    assert_eq!(waiting.last_error.as_deref(), Some(format!("{COULD_NOT_SIGN} PGP keys not read").as_str()));
    assert_eq!(bare.store().outgoing_signing(id).unwrap(), Some(OutgoingSigning::Pgp));
    drop(bare);

    // The app, with the key, then sends it signed.
    let app = rimu_core::Core::open(dir.path()).unwrap();
    assert!(app.set_pgp_secret_key("me@example.com", Some(&key.secret)));
    app.set_pgp_keys_read(true);
    assert!(app.store().retry_outgoing(id).unwrap());
    let report = send(&app, account, addr, true, unix_now()).await;
    assert_eq!(report, SendReport { sent: 1, ..Default::default() });
    let delivered = bag.lock().unwrap();
    assert_eq!(delivered.len(), 1);
    assert!(delivered[0].data.contains("-----BEGIN PGP SIGNATURE-----"), "{}", delivered[0].data);
}
