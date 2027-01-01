//! Outbox sending tests against the scripted fake SMTP server.

mod fake_smtp;

use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use fake_smtp::{Gate, Mailbag};
use mail_send::{SmtpClient, SmtpClientBuilder};
use rimu_core::{Core, CoreError, Draft, OutgoingAttachment};
use rimu_model::Address;
use rimu_store::{AccountId, OutboxId, OutboxState, MAY_HAVE_BEEN_DELIVERED};
use rimu_sync::{deliver_account, send_due, Credential, DeliveryReport, SendReport, SyncError};

/// Open a core with one account.
fn core() -> (tempfile::TempDir, Core, AccountId) {
    core_of("me@example.com")
}

/// Open a core with one account that has the given address.
fn core_of(email: &str) -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account(email, "Me").unwrap();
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
        encrypt: false,
        may_hold_original: false,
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

/// The account with an address.
///
/// Inputs: the core and the account's address, exactly as it was added.
/// Returns its id; panics when there is no such account.
fn acct(core: &Core, email: &str) -> AccountId {
    let accounts = core.store().accounts().unwrap();
    accounts.iter().find(|account| account.email == email).unwrap_or_else(|| panic!("no account {email}")).id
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

/// The user sends a message the server may have once more, and the server
/// refuses it, puts it off or cannot be reached: it still may have it from
/// the first time, and removing the account does not hand it back as unsent.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_in_doubt_stays_so_when_it_is_tried_again() {
    for again in ["drop.example", "slammed.example", "toobig.example", "busyslam.example", "cut.example"] {
        let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
        let addr = fake_smtp::start(bag.clone()).await;
        let (_dir, core, account) = core();
        let id = core.send(&draft(account, &format!("anna@{again}"), "Lost reply"), Duration::ZERO).unwrap();
        assert!(core.store().claim_outgoing(id).unwrap());
        assert!(core.store().doubt_outgoing(id, "No answer.").unwrap());

        assert!(core.store().retry_outgoing(id).unwrap());
        let connector = rimu_sync_test_connector();
        let builder = SmtpClientBuilder::new_with_tls_connector("127.0.0.1", addr.port(), connector)
            .credentials(("me@example.com", "test-password"));
        let mut client = builder.connect_plain().await.unwrap();
        let _ = send_due(&core, account, &mut client, false, unix_now()).await;
        let item = core.store().outgoing(id).unwrap().unwrap();
        assert_eq!(item.attempts, 2, "{again}");
        assert!(item.last_error.unwrap().starts_with(MAY_HAVE_BEEN_DELIVERED), "{again}: the outbox says it");
        let removed = core.remove_account_with_outgoing(account).unwrap();
        assert!(removed.unsent.is_empty(), "{again}");
        assert_eq!(removed.undelivered.iter().map(|message| message.id).collect::<Vec<_>>(), [id], "{again}");
    }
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

/// A pass that was cut off by a crash: whether the message goes again by
/// itself or waits for the user is told by how far it had got.
#[tokio::test(flavor = "multi_thread")]
async fn a_delivery_pass_recovers_a_message_left_sending() {
    let (_dir, core, account) = core();
    let id = core.send(&draft(account, "anna@example.com", "Interrupted"), Duration::ZERO).unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    assert!(core.store().note_handed_over(id, 0).unwrap());

    let stored = core.store().account(account).unwrap();
    let password = Credential::Password("test-password".into());
    assert_eq!(deliver_account(&core, &stored, &password).await.unwrap(), DeliveryReport::default());
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!(item.state, OutboxState::Failed);
    assert!(item.last_error.unwrap().starts_with(MAY_HAVE_BEEN_DELIVERED));
    assert!(core.store().due_outgoing(account, i64::MAX / 2).unwrap().is_empty(), "not sent again by itself");

    let begun = core.send(&draft(account, "anna@example.com", "Begun"), Duration::ZERO).unwrap();
    assert!(core.store().claim_outgoing(begun).unwrap());
    // It is due again; this account has no server to send it with.
    assert!(deliver_account(&core, &stored, &password).await.unwrap().send_error.is_some());
    let item = core.store().outgoing(begun).unwrap().unwrap();
    assert_eq!((item.state, item.delivery_doubt()), (OutboxState::Queued, None));
}

/// How far a message is on its way out.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Stage {
    /// It waits for a pass.
    Queued,
    /// A pass has it, and the server has not asked for its data yet.
    Claimed,
    /// Some of its data went out.
    BodyUnderWay,
    /// All of it went out, and the server has not answered.
    EndSent,
    /// The server refused it.
    Refused,
    /// The server refused it or put it off while its data went out, and took
    /// no more of it without hanging up.
    Stalled {
        /// Whether it refused the message for good.
        for_good: bool,
        /// Whether an earlier attempt had left the message in doubt.
        doubted: bool,
    },
    /// The connection was lost before the server answered.
    InDoubt,
    /// As before, and the user sent it again: it waits for a pass.
    RetriedInDoubt,
    /// As before, and a pass has it.
    ClaimedInDoubt,
    /// The server refused it or put it off, and has not answered the RSET
    /// that follows.
    Answered {
        /// What the server answered so.
        at: Point,
        /// Whether it refused the message for good.
        for_good: bool,
        /// Whether an earlier attempt had left the message in doubt.
        doubted: bool,
    },
}

/// A point at which a server can refuse a message.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Point {
    /// MAIL FROM.
    Sender,
    /// RCPT TO.
    Recipient,
    /// DATA.
    Data,
    /// The final dot.
    End,
}

impl Stage {
    /// Every stage.
    fn all() -> Vec<Stage> {
        let mut stages = vec![
            Stage::Queued,
            Stage::Claimed,
            Stage::BodyUnderWay,
            Stage::EndSent,
            Stage::Refused,
            Stage::InDoubt,
            Stage::RetriedInDoubt,
            Stage::ClaimedInDoubt,
        ];
        for for_good in [true, false] {
            stages.extend([true, false].map(|doubted| Stage::Stalled { for_good, doubted }));
        }
        for at in [Point::Sender, Point::Recipient, Point::Data, Point::End] {
            for for_good in [true, false] {
                stages.extend([true, false].map(|doubted| Stage::Answered { at, for_good, doubted }));
            }
        }
        stages
    }

    /// The addresses whose domains make the server take the message this far.
    ///
    /// Returns the sender's and the recipient's.
    fn addresses(self) -> (String, String) {
        let to = |recipient: &str| ("me@example.com".to_string(), recipient.to_string());
        match self {
            Stage::Queued | Stage::RetriedInDoubt => to("anna@example.com"),
            Stage::Claimed | Stage::ClaimedInDoubt => to("anna@asked.example"),
            Stage::BodyUnderWay => to("anna@halfway.example"),
            Stage::EndSent => to("anna@gated.example"),
            Stage::Refused => to("anna@slammed.example"),
            Stage::Stalled { for_good: true, doubted: _ } => to("anna@body552.stuck.example"),
            Stage::Stalled { for_good: false, doubted: _ } => to("anna@body452.stuck.example"),
            Stage::InDoubt => to("anna@drop.example"),
            Stage::Answered { at, for_good, doubted: _ } => {
                let code = if for_good { 550 } else { 451 };
                match at {
                    Point::Sender => (format!("me@mail{code}.held.example"), "anna@example.com".to_string()),
                    Point::Recipient => to(&format!("anna@rcpt{code}.held.example")),
                    Point::Data => to(&format!("anna@data{code}.held.example")),
                    Point::End => to(&format!("anna@end{code}.held.example")),
                }
            }
        }
    }

    /// Whether an attempt before this one left the message in doubt.
    fn was_in_doubt(self) -> bool {
        match self {
            Stage::Queued | Stage::Claimed | Stage::BodyUnderWay | Stage::EndSent | Stage::Refused | Stage::InDoubt => {
                false
            }
            Stage::RetriedInDoubt | Stage::ClaimedInDoubt => true,
            Stage::Answered { at: _, for_good: _, doubted } | Stage::Stalled { for_good: _, doubted } => doubted,
        }
    }

    /// Whether it goes out again by itself when the program ends here.
    fn goes_by_itself(self) -> bool {
        match self {
            Stage::EndSent | Stage::Refused | Stage::InDoubt => false,
            Stage::Queued | Stage::Claimed | Stage::BodyUnderWay | Stage::RetriedInDoubt | Stage::ClaimedInDoubt => {
                true
            }
            Stage::Answered { at: _, for_good, doubted: _ } | Stage::Stalled { for_good, doubted: _ } => !for_good,
        }
    }

    /// What the outbox says of the message at this stage.
    fn state(self) -> OutboxState {
        match self {
            Stage::Queued | Stage::RetriedInDoubt => OutboxState::Queued,
            Stage::Claimed | Stage::BodyUnderWay | Stage::EndSent | Stage::ClaimedInDoubt => OutboxState::Sending,
            Stage::Refused | Stage::InDoubt => OutboxState::Failed,
            // The server's word is stored before anything else is waited for.
            Stage::Answered { at: _, for_good: true, doubted: _ } | Stage::Stalled { for_good: true, doubted: _ } => {
                OutboxState::Failed
            }
            Stage::Answered { at: _, for_good: false, doubted: _ } | Stage::Stalled { for_good: false, doubted: _ } => {
                OutboxState::Queued
            }
        }
    }

    /// Whether the server may have the message.
    fn may_be_delivered(self) -> bool {
        match self {
            Stage::Queued | Stage::Claimed | Stage::BodyUnderWay | Stage::Refused => false,
            Stage::EndSent | Stage::InDoubt | Stage::RetriedInDoubt | Stage::ClaimedInDoubt => true,
            Stage::Answered { at: _, for_good: _, doubted } | Stage::Stalled { for_good: _, doubted } => doubted,
        }
    }

    /// Whether a pass waits for the server at this stage.
    fn is_under_way(self) -> bool {
        match self {
            Stage::Claimed | Stage::BodyUnderWay | Stage::EndSent | Stage::ClaimedInDoubt | Stage::Answered { .. } => {
                true
            }
            Stage::Queued | Stage::Refused | Stage::Stalled { .. } | Stage::InDoubt | Stage::RetriedInDoubt => false,
        }
    }

    /// How long the connection may take nothing before the pass gives up.
    fn patience(self) -> Duration {
        match self {
            Stage::Stalled { .. } => Duration::from_millis(200),
            Stage::Queued
            | Stage::Claimed
            | Stage::BodyUnderWay
            | Stage::EndSent
            | Stage::Refused
            | Stage::InDoubt
            | Stage::RetriedInDoubt
            | Stage::ClaimedInDoubt
            | Stage::Answered { .. } => PATIENCE,
        }
    }
}

/// How long the connection of a test may take nothing where that is not tested.
const PATIENCE: Duration = Duration::from_secs(20);

/// What happens to a message at some stage.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Event {
    /// Its account is removed while the pass that has it goes on.
    RemovedDuringThePass,
    /// Its account is removed after the pass was given up.
    Removed,
    /// The program ends and starts again, and the account is removed then.
    Restarted,
    /// The same, and the message is sent once more first.
    RestartedAndRetried,
}

/// Run a pass over a connection that holds only 4 KB.
///
/// Inputs: the core, the account, the server's bag and gate, and how long the
/// connection may take nothing.
async fn pass_over_a_pipe(core: &Core, account: AccountId, bag: &Mailbag, gate: &Arc<Gate>, patience: Duration) {
    let (near, far) = tokio::io::duplex(4096);
    fake_smtp::serve_on(far, bag.clone(), gate.clone());
    let mut client = SmtpClient { stream: near, timeout: patience };
    assert_eq!(client.read().await.unwrap().code, 220);
    let _ = send_due(core, account, &mut client, true, unix_now()).await;
}

/// At every stage and whatever happens then: a message that surely was not
/// sent comes back with its account's removal and never goes out after that,
/// and one the server may have never looks unsent.
#[tokio::test(flavor = "multi_thread")]
async fn nothing_unsent_is_lost_and_nothing_delivered_looks_unsent() {
    for stage in Stage::all() {
        for event in [Event::RemovedDuringThePass, Event::Removed, Event::Restarted, Event::RestartedAndRetried] {
            let case = format!("{stage:?}, {event:?}");
            let (bag, gate) = (Mailbag::default(), Arc::new(Gate::default()));
            let (from, to) = stage.addresses();
            let (dir, core, account) = core_of(&from);
            let mut message = draft(account, &to, "On its way");
            message.attachments.push(OutgoingAttachment {
                filename: "photo.bin".to_string(),
                mime: "application/octet-stream".to_string(),
                data: vec![7; 60_000],
                inline_cid: None,
            });
            let id = core.send(&message, Duration::ZERO).unwrap();
            if stage.was_in_doubt() {
                assert!(core.store().claim_outgoing(id).unwrap());
                assert!(core.store().doubt_outgoing(id, "No answer.").unwrap());
                assert!(core.store().retry_outgoing(id).unwrap());
            }
            let mut pass = Box::pin(pass_over_a_pipe(&core, account, &bag, &gate, stage.patience()));
            if stage.is_under_way() {
                tokio::select! {
                    () = &mut pass => panic!("{case}: the pass ended"),
                    () = gate.arrived.notified() => {}
                }
            } else if matches!(stage, Stage::Refused | Stage::InDoubt | Stage::Stalled { .. }) {
                pass.as_mut().await;
            }
            let item = core.store().outgoing(id).unwrap().unwrap();
            assert_eq!(item.state, stage.state(), "{case}: {item:?}");
            let delivered = bag.lock().unwrap().len();

            let removed = match event {
                Event::RemovedDuringThePass => {
                    let removed = core.remove_account_with_outgoing(account).unwrap();
                    gate.release.notify_one();
                    if stage.is_under_way() {
                        pass.await;
                    }
                    removed
                }
                Event::Removed => {
                    drop(pass);
                    core.remove_account_with_outgoing(account).unwrap()
                }
                Event::Restarted | Event::RestartedAndRetried => {
                    drop(pass);
                    drop(core);
                    let core = Core::open(dir.path()).unwrap();
                    core.store().recover_interrupted_outgoing(account).unwrap();
                    let item = core.store().outgoing(id).unwrap().unwrap();
                    assert_eq!(item.delivery_doubt().is_some(), stage.may_be_delivered(), "{case}: {item:?}");
                    assert_eq!(item.state == OutboxState::Queued, stage.goes_by_itself(), "{case}: {item:?}");
                    if event == Event::RestartedAndRetried {
                        core.store().retry_outgoing(id).unwrap();
                        core.store().claim_outgoing(id).unwrap();
                        core.store().fail_outgoing(id, "451 later", false).unwrap();
                    }
                    core.remove_account_with_outgoing(account).unwrap()
                }
            };
            let unsent: Vec<OutboxId> = removed.unsent.iter().map(|message| message.outbox).collect();
            let named: Vec<OutboxId> = removed.undelivered.iter().map(|message| message.id).collect();
            if stage.may_be_delivered() {
                assert_eq!((unsent, named), (vec![], vec![id]), "{case}");
            } else {
                assert_eq!((unsent, named), (vec![id], vec![]), "{case}");
                assert_eq!(removed.unsent[0].content.attachments[0].data.len(), 60_000, "{case}");
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
            assert_eq!(bag.lock().unwrap().len(), delivered, "{case}: nothing goes out after the removal");
        }
    }
}

/// What was cut off by a crash before its end went out goes with the next
/// pass, once.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_cut_off_before_its_end_is_sent_once_by_the_next_pass() {
    let (bag, gate) = (Mailbag::default(), Arc::new(Gate::default()));
    let (dir, core, account) = core();
    core.send(&draft(account, "anna@asked.example", "Cut off"), Duration::ZERO).unwrap();
    tokio::select! {
        () = pass_over_a_pipe(&core, account, &bag, &gate, PATIENCE) => panic!("the pass ended"),
        () = gate.arrived.notified() => {}
    }
    drop(core);
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.store().recover_interrupted_outgoing(account).unwrap(), 0);
    let gate = Arc::new(Gate::default());
    gate.release.notify_one();
    pass_over_a_pipe(&core, account, &bag, &gate, PATIENCE).await;
    assert_eq!(bag.lock().unwrap().len(), 1);
    assert_eq!(core.store().outbox(account).unwrap()[0].state, OutboxState::Sent);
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

/// An account that is being removed while a message goes out: that one ends
/// as any, and the next is not begun but comes back with the removal.
#[tokio::test(flavor = "multi_thread")]
async fn nothing_more_is_sent_once_an_accounts_sending_is_stopped() {
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let gate = Arc::new(Gate::default());
    let addr = fake_smtp::start_gated(bag.clone(), gate.clone()).await;
    let (_dir, core, account) = core();
    core.send(&draft(account, "anna@gated.example", "First"), Duration::ZERO).unwrap();
    let next = core.send(&draft(account, "bob@example.com", "Next"), Duration::ZERO).unwrap();

    let removal = async {
        gate.arrived.notified().await;
        let stop = core.stop_sending(account);
        gate.release.notify_one();
        stop
    };
    let (report, stop) = tokio::join!(send(&core, account, addr, true, unix_now()), removal);
    assert_eq!(report, SendReport { sent: 1, ..Default::default() });
    assert_eq!(bag.lock().unwrap().len(), 1);
    drop(stop);
    assert!(!core.sending_stopped(account), "a removal that failed lets it send again");
    let removed = core.remove_account_with_outgoing(account).unwrap();
    assert_eq!(removed.unsent.iter().map(|message| message.outbox).collect::<Vec<_>>(), [next], "the first was sent");
    assert!(removed.undelivered.is_empty());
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
    assert!(core.set_pgp_secret_key(acct(&core, "me@example.com"), Some(&key.secret)));
    core.set_pgp_keys_read(true);
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    let id = core.send(&draft(account, "anna@example.com", "Signed"), Duration::ZERO).unwrap();

    // The key is gone when the message is due: nothing is handed to the
    // server, and the Outbox says why.
    core.set_pgp_secret_key(acct(&core, "me@example.com"), None);
    let report = send(&core, account, addr, true, unix_now()).await;
    assert_eq!(report, SendReport { failed: 1, ..Default::default() });
    assert!(bag.lock().unwrap().is_empty(), "an unsigned copy never leaves");
    let parked = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!(parked.state, OutboxState::Failed);
    assert_eq!(parked.last_error.as_deref(), Some(format!("{COULD_NOT_SIGN} PGP key missing").as_str()));

    // With the key back, Retry sends it signed, and the copy for Sent is
    // the signed message.
    assert!(core.set_pgp_secret_key(acct(&core, "me@example.com"), Some(&key.secret)));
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

/// A message queued to be encrypted reaches the server encrypted, and the
/// copy for Sent is that message. Until the server has it, the Outbox keeps
/// the readable one; without the recipient's key nothing goes.
#[tokio::test(flavor = "multi_thread")]
async fn mail_to_be_encrypted_goes_encrypted_or_not_at_all() {
    use rimu_core::{generate_pgp_key, COULD_NOT_ENCRYPT};
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    let (dir, core, account) = core();
    let key = generate_pgp_key("Me", "me@example.com").unwrap();
    assert!(core.set_pgp_secret_key(account, Some(&key.secret)));
    core.set_pgp_keys_read(true);
    let anna = generate_pgp_key("Anna", "anna@example.com").unwrap();
    core.add_sender_key(anna.public_armored.as_bytes(), "anna@example.com").unwrap();
    let secret = Draft { encrypt: true, ..draft(account, "anna@example.com", "The door code") };
    let id = core.send(&secret, Duration::ZERO).unwrap();

    // Her key is gone when the message is to go.
    let database = rusqlite::Connection::open(dir.path().join("store").join("rimu.db")).unwrap();
    database.execute("UPDATE pgp_key_address SET email = 'nobody@example.com'", []).unwrap();
    let report = send(&core, account, addr, true, unix_now()).await;
    assert_eq!(report, SendReport { failed: 1, ..Default::default() });
    assert!(bag.lock().unwrap().is_empty(), "nothing leaves");
    let waiting = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!(waiting.state, OutboxState::Failed);
    assert!(waiting.last_error.unwrap().starts_with(COULD_NOT_ENCRYPT));

    // It is back, and Retry sends it.
    database.execute("UPDATE pgp_key_address SET email = 'anna@example.com'", []).unwrap();
    assert!(core.store().retry_outgoing(id).unwrap());
    let report = send(&core, account, addr, true, unix_now()).await;
    assert_eq!(report, SendReport { sent: 1, ..Default::default() });
    let delivered = bag.lock().unwrap();
    assert_eq!(delivered.len(), 1);
    assert!(delivered[0].data.contains("-----BEGIN PGP MESSAGE-----"), "{}", delivered[0].data);
    assert!(delivered[0].data.contains("Subject: [...]"), "{}", delivered[0].data);
    assert!(!delivered[0].data.contains("door code"), "{}", delivered[0].data);
    let copy = String::from_utf8(core.store().outgoing_raw(id).unwrap()).unwrap();
    assert!(copy.contains("-----BEGIN PGP MESSAGE-----") && !copy.contains("door code"), "{copy}");
    assert_eq!(core.store().outgoing_awaiting_copy(account).unwrap()[0].subject, "[...]");
    let used = core.store().pgp_keys_for("anna@example.com").unwrap();
    assert!(used[0].encrypted_at.is_some());
}

/// A run that has not read the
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
    assert!(core.set_pgp_secret_key(acct(&core, "me@example.com"), Some(&key.secret)));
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
    assert!(app.set_pgp_secret_key(acct(&app, "me@example.com"), Some(&key.secret)));
    app.set_pgp_keys_read(true);
    assert!(app.store().retry_outgoing(id).unwrap());
    let report = send(&app, account, addr, true, unix_now()).await;
    assert_eq!(report, SendReport { sent: 1, ..Default::default() });
    let delivered = bag.lock().unwrap();
    assert_eq!(delivered.len(), 1);
    assert!(delivered[0].data.contains("-----BEGIN PGP SIGNATURE-----"), "{}", delivered[0].data);
}

/// The sample S/MIME certificate (it names reader@rimu.example) with a
/// stand-in for its private key.
struct TestIdentity;

impl rimu_core::SmimeIdentity for TestIdentity {
    fn certificate(&self) -> &[u8] {
        include_bytes!("../../rimu-crypto/tests/fixtures/smime-reader.der")
    }

    fn unwrap_key(&self, _wrap: rimu_core::KeyWrap, _wrapped: &[u8]) -> Option<zeroize::Zeroizing<Vec<u8>>> {
        None
    }

    fn sign_detached(&self, _content: &[u8]) -> Option<Vec<u8>> {
        Some(b"a cms object".to_vec())
    }
}

/// A time the sample certificate is valid at (15 January 2027).
const SIGNING_NOW: i64 = 1_800_000_000;

/// A core whose account is the sample certificate's address.
fn signing_core() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("reader@rimu.example", "Reader").unwrap();
    (dir, core, account)
}

/// As [`send`], signed in as the sample certificate's account.
async fn send_signing(core: &Core, account: AccountId, addr: std::net::SocketAddr, now: i64) -> SendReport {
    let mut client = SmtpClientBuilder::new_with_tls_connector("127.0.0.1", addr.port(), rimu_sync_test_connector())
        .credentials(("reader@rimu.example", "test-password"))
        .connect_plain()
        .await
        .unwrap();
    let report = send_due(core, account, &mut client, false, now).await.unwrap();
    client.quit().await.unwrap();
    report
}

/// A lookup of keys or certificates that was not complete: stored bytes
/// that are not a key, a Keychain identity that could not be read. Mail
/// of an account that signs is not queued then, and what was queued
/// before waits; nothing unsigned reaches the server.
#[tokio::test(flavor = "multi_thread")]
async fn nothing_unsigned_leaves_after_an_incomplete_lookup() {
    use rimu_core::{generate_pgp_key, CredentialLookup, OutgoingSigning};
    let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
    let addr = fake_smtp::start(bag.clone()).await;
    for way in OutgoingSigning::ALL {
        let (_dir, core, account) = signing_core();
        core.set_sign_outgoing(account, Some(way)).unwrap();
        // A complete lookup with a key or certificate: one message is queued to be signed.
        let key = generate_pgp_key("Reader", "reader@rimu.example").unwrap();
        assert!(core.set_pgp_secret_keys(&[(acct(&core, "reader@rimu.example"), key.secret)], true));
        core.set_smime_identities(vec![Arc::new(TestIdentity)]);
        let queued = core.send(&draft(account, "anna@example.com", "Before"), Duration::ZERO).unwrap();
        // The next lookup is incomplete.
        match way {
            OutgoingSigning::Pgp => {
                assert!(!core.set_pgp_secret_keys(&[(acct(&core, "reader@rimu.example"), b"not a key".to_vec())], true));
                assert_eq!(core.pgp_keys_lookup(), CredentialLookup::Failed);
            }
            OutgoingSigning::Smime => {
                core.set_smime_identities_read(Vec::new(), false);
                assert_eq!(core.smime_identities_lookup(), CredentialLookup::Failed);
            }
        }
        let refused = core.send(&draft(account, "anna@example.com", "After"), Duration::ZERO);
        assert!(matches!(refused, Err(CoreError::SigningUnavailable(w)) if w == way), "{refused:?}");
        let report = send_signing(&core, account, addr, SIGNING_NOW).await;
        assert_eq!(report, SendReport { deferred: 1, ..Default::default() }, "{way:?}");
        assert!(bag.lock().unwrap().is_empty(), "{way:?}: nothing reached the server");
        assert_eq!(core.store().outgoing(queued).unwrap().unwrap().state, OutboxState::Queued);
        assert_eq!(core.store().outgoing_signing(queued).unwrap(), Some(way));
    }
}

/// A store upgraded from schema 44 can hold messages that were signed
/// and then refused by the server: their `sign` was cleared and nothing
/// says what they were signed as but the message itself. Cancel and Undo
/// send such a message signed again, and an unsigned one unsigned.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_signed_before_the_upgrade_is_signed_again_after_cancel_and_undo() {
    use rimu_core::{generate_pgp_key, OutgoingSigning, SignedForSending};
    for way in OutgoingSigning::ALL {
        let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
        let addr = fake_smtp::start(bag.clone()).await;
        let (dir, core, account) = signing_core();
        let key = generate_pgp_key("Reader", "reader@rimu.example").unwrap();
        assert!(core.set_pgp_secret_keys(&[(acct(&core, "reader@rimu.example"), key.secret)], true));
        core.set_smime_identities(vec![Arc::new(TestIdentity)]);

        // An unsigned message, queued while signing was off, and a signed
        // one the server refused: both wait in the Outbox.
        let plain = core.send(&draft(account, "anna@example.com", "Plain"), Duration::from_secs(3_600)).unwrap();
        core.set_sign_outgoing(account, Some(way)).unwrap();
        let signed = core.send(&draft(account, "anna@example.com", "Signed"), Duration::ZERO).unwrap();
        assert!(core.store().claim_outgoing(signed).unwrap());
        let raw = core.store().outgoing_raw(signed).unwrap();
        let outcome = core.sign_for_sending(signed, &raw, "reader@rimu.example", SIGNING_NOW).unwrap();
        assert!(matches!(outcome, SignedForSending::Signed(_)), "{outcome:?}");
        assert!(core.store().fail_outgoing(signed, "550 5.7.1 refused", true).unwrap());
        // As schema 44 left the rows: that version did not write `signed_as`.
        rusqlite::Connection::open(dir.path().join("store").join("rimu.db"))
            .unwrap()
            .execute("UPDATE outbox SET signed_as = NULL", [])
            .unwrap();
        // Signing is off by now, so only the message can say it was signed.
        core.set_sign_outgoing(account, None).unwrap();

        for id in [signed, plain] {
            let saved = core.outgoing_to_draft(id).unwrap().expect("moved to Drafts");
            core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        }
        let report = send_signing(&core, account, addr, SIGNING_NOW).await;
        assert_eq!(report, SendReport { sent: 2, ..Default::default() }, "{way:?}");
        let delivered = bag.lock().unwrap();
        let of = |subject: &str| {
            let line = format!("Subject: {subject}\r\n");
            delivered.iter().find(|mail| mail.data.contains(&line)).unwrap_or_else(|| panic!("{subject} was not sent"))
        };
        let protocol = match way {
            OutgoingSigning::Smime => "application/pkcs7-signature",
            OutgoingSigning::Pgp => "application/pgp-signature",
        };
        assert!(of("Signed").data.contains("multipart/signed"), "{way:?}: {}", of("Signed").data);
        assert!(of("Signed").data.contains(protocol), "{way:?}: {}", of("Signed").data);
        assert!(!of("Plain").data.contains("multipart/signed"), "{way:?}: the unsigned one stays unsigned");
    }
}

/// Time limit of the clients made by [`upload_to`].
const LIMIT: Duration = Duration::from_millis(200);

/// Send a message with a 300 KB attachment over a connection that holds only
/// 4 KB, so that the server's pace is the upload's.
///
/// Inputs: the core, the account, the recipient (whose domain scripts the
/// server, see [`fake_smtp`]) and the server's bag. Returns the message's
/// outbox id, what the pass returned and how long it took.
async fn upload_to(
    core: &Core,
    account: AccountId,
    to: &str,
    bag: &Mailbag,
) -> (OutboxId, Result<SendReport, SyncError>, Duration) {
    let mut large = draft(account, to, "Large");
    large.attachments.push(OutgoingAttachment {
        filename: "photo.bin".to_string(),
        mime: "application/octet-stream".to_string(),
        data: vec![7; 300_000],
        inline_cid: None,
    });
    let id = core.send(&large, Duration::ZERO).unwrap();
    let (near, far) = tokio::io::duplex(4096);
    fake_smtp::serve_on(far, bag.clone(), Arc::new(Gate::default()));
    let mut client = SmtpClient { stream: near, timeout: LIMIT };
    assert_eq!(client.read().await.unwrap().code, 220);
    let started = Instant::now();
    let report = send_due(core, account, &mut client, false, unix_now()).await;
    (id, report, started.elapsed())
}

#[tokio::test(flavor = "multi_thread")]
async fn a_slow_upload_is_sent_however_long_it_takes() {
    let bag = Mailbag::default();
    let (_dir, core, account) = core();
    let (_, report, took) = upload_to(&core, account, "anna@crawl.example", &bag).await;
    assert_eq!(report.unwrap(), SendReport { sent: 1, ..Default::default() });
    assert!(took > LIMIT * 3, "{took:?}");
    assert_eq!(bag.lock().unwrap().len(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_slow_to_answer_after_the_message_is_waited_for() {
    let bag = Mailbag::default();
    let (_dir, core, account) = core();
    let (_, report, took) = upload_to(&core, account, "anna@late.example", &bag).await;
    assert_eq!(report.unwrap(), SendReport { sent: 1, ..Default::default() });
    assert!(took > LIMIT * 2, "{took:?}");
}

/// Until the end of the message went out the server cannot have it: it is
/// not sent, and tried again.
#[tokio::test(flavor = "multi_thread")]
async fn an_upload_that_stalls_or_breaks_leaves_the_message_queued() {
    for to in ["anna@stall.example", "anna@cutoff.example"] {
        let bag = Mailbag::default();
        let (_dir, core, account) = core();
        let (id, report, took) = upload_to(&core, account, to, &bag).await;
        assert!(report.is_err(), "{to}: {report:?}");
        assert!(took < LIMIT * 5, "{to}: {took:?}");
        let item = core.store().outgoing(id).unwrap().unwrap();
        assert_eq!((item.state, item.attempts), (OutboxState::Queued, 1), "{to}: {item:?}");
        assert!(!item.last_error.unwrap().starts_with(MAY_HAVE_BEEN_DELIVERED), "{to}");
    }
}

/// A server that hangs up on a message after refusing it is not sent the
/// message again and again.
#[tokio::test(flavor = "multi_thread")]
async fn a_refusal_in_the_middle_of_the_message_counts() {
    let bag = Mailbag::default();
    let (_dir, core, account) = core();
    let (id, report, _) = upload_to(&core, account, "anna@large.example", &bag).await;
    assert_eq!(report.unwrap(), SendReport { failed: 1, ..Default::default() });
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!(item.state, OutboxState::Failed);
    let error = item.last_error.unwrap();
    assert!(error.contains("message too big") && !error.starts_with(MAY_HAVE_BEEN_DELIVERED), "{error}");
}

#[tokio::test(flavor = "multi_thread")]
async fn no_answer_after_the_whole_message_parks_it_as_possibly_delivered() {
    let bag = Mailbag::default();
    let (_dir, core, account) = core();
    let (id, report, _) = upload_to(&core, account, "anna@silent.example", &bag).await;
    assert!(report.is_err());
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!(item.state, OutboxState::Failed);
    assert!(item.last_error.unwrap().starts_with(MAY_HAVE_BEEN_DELIVERED));
}

/// What the server said about a message stands when it hangs up right after,
/// and at the reset that follows a refusal.
#[tokio::test(flavor = "multi_thread")]
async fn a_verdict_stands_when_the_server_hangs_up_after_it() {
    for (to, state, counts, reason) in [
        ("nobody@slammed.example", OutboxState::Failed, SendReport { failed: 1, ..Default::default() }, "550"),
        ("anna@toobig.example", OutboxState::Failed, SendReport { failed: 1, ..Default::default() }, "552"),
        ("anna@busyslam.example", OutboxState::Queued, SendReport { deferred: 1, ..Default::default() }, "451"),
    ] {
        let bag: Mailbag = Arc::new(Mutex::new(Vec::new()));
        let addr = fake_smtp::start(bag.clone()).await;
        let (_dir, core, account) = core();
        core.send(&draft(account, to, "Judged"), Duration::ZERO).unwrap();
        core.send(&draft(account, "anna@example.com", "Next"), Duration::ZERO).unwrap();
        let pass = || async {
            let connector = rimu_sync_test_connector();
            let builder = SmtpClientBuilder::new_with_tls_connector("127.0.0.1", addr.port(), connector)
                .credentials(("me@example.com", "test-password"));
            let mut client = builder.connect_plain().await.unwrap();
            send_due(&core, account, &mut client, false, unix_now()).await.unwrap()
        };

        assert_eq!(pass().await, counts, "{to}");
        let outbox = core.store().outbox(account).unwrap();
        assert_eq!((outbox[0].state, outbox[0].attempts), (state, 1), "{to}");
        let error = outbox[0].last_error.as_deref().unwrap();
        assert!(error.contains(reason) && !error.starts_with(MAY_HAVE_BEEN_DELIVERED), "{to}: {error}");
        assert_eq!((outbox[1].state, outbox[1].attempts), (OutboxState::Queued, 0), "{to}: the next one is untouched");

        // A refused message is not tried again by itself.
        assert_eq!((pass().await.sent, bag.lock().unwrap().len()), (1, 1), "{to}");
    }
}
