//! Sync tests against the scripted fake IMAP server.

mod fake_imap;

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};

use fake_imap::{AppendRefusal, FakeMailbox, FakeMessage, Mailboxes};
use rimu_core::Core;
use rimu_store::{AccountId, Flags, ListedMailbox, MailboxId, MailboxRole, OutboxId, OutboxState, SyncCursor};
use rimu_sync::{
    create_mailbox_on, flush_actions, login, sync_account, sync_account_with, watch_mailbox, SyncError, SyncProgress,
    SyncReport,
};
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
    FakeMessage { flags: flags.to_string(), raw, gmail_id: None }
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
async fn a_flag_update_nobody_asked_for_does_not_stop_a_download() {
    let state = server_state();
    state.lock().unwrap().get_mut("INBOX").unwrap().unsolicited_flag_updates = true;
    let addr = fake_imap::start(state, PASSWORD).await;
    let (_dir, core, account) = core();

    let report = sync(&core, account, addr).await;
    assert_eq!(report.downloaded, 3, "the update without UID or body is passed over");
    assert_eq!(found(&core, "invoice"), ["Invoice for November", "Old invoice"]);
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
            unparseable: 0,
            ..Default::default()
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

/// A message is counted for its people as soon as it is no draft any more.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_that_loses_its_draft_flag_is_counted() {
    let state = server_state();
    state.lock().unwrap().get_mut("INBOX").unwrap().messages.get_mut(&1).unwrap().flags = "\\Draft".into();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let from_anna = || core.contact("anna@example.com").unwrap().unwrap().received;
    assert_eq!(from_anna(), 2, "all but the draft");

    state.lock().unwrap().get_mut("INBOX").unwrap().messages.get_mut(&1).unwrap().flags = "\\Seen".into();
    assert_eq!(sync(&core, account, addr).await.flag_changes, 1);
    assert_eq!(from_anna(), 3);
    assert!(core.store().uncounted_messages(0, 10).unwrap().is_empty());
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
    let refresh = tokio::sync::Notify::new();
    let watch = watch_mailbox(
        &core,
        account,
        "INBOX",
        session,
        |report| reports.send(report.clone()).unwrap(),
        &refresh,
        &stop,
    );
    let driver = async {
        // The watch syncs once on start...
        assert_eq!(seen.recv().await.unwrap().downloaded, 2);
        // ...then idles until the server announces new mail.
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(3, message("", raw("9@x", "Pushed", "Hi.")));
        fake_imap::NEW_MAIL.notify_waiters();
        assert_eq!(seen.recv().await.unwrap().downloaded, 1);
        // Mail the server did not announce is found when a check is asked for.
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(4, message("", raw("10@x", "Asked", "Hi.")));
        refresh.notify_one();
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

/// Store ids of the inbox, archive and trash after a first sync.
fn boxes(core: &Core, account: AccountId) -> (MailboxId, MailboxId, MailboxId) {
    let all = core.store().mailboxes(account).unwrap();
    let id = |name: &str| all.iter().find(|m| m.name == name).unwrap().id;
    (id("INBOX"), id("Archive"), id("Trash"))
}

/// Store id of the message with the given subject in a mailbox.
fn doc(core: &Core, mailbox: MailboxId, subject: &str) -> u64 {
    core.store().list_mailbox(mailbox, 0, 50).unwrap().into_iter().find(|m| m.subject == subject).unwrap().doc_id
}

#[tokio::test(flavor = "multi_thread")]
async fn queued_actions_reach_the_server_on_the_next_sync() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, archive, _) = boxes(&core, account);
    let invoice = doc(&core, inbox, "Invoice for November");
    let lunch = doc(&core, inbox, "Lunch");

    // Mark one message read, unstar and archive the other; all offline.
    core.store().enqueue_set_flags(inbox, invoice, Flags::SEEN, Flags::default(), 0, 0).unwrap();
    core.store().enqueue_set_flags(inbox, lunch, Flags::default(), Flags::FLAGGED, 0, 0).unwrap();
    core.store().enqueue_move(inbox, lunch, archive, 0, 0).unwrap();
    assert_eq!(found(&core, "lunch in:archive"), vec!["Lunch"], "visible in the archive before any sync");

    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (3, 0), "{report:?}");
    assert_eq!(
        (report.downloaded, report.flag_changes, report.removed_copies),
        (0, 0, 0),
        "nothing to repair: {report:?}"
    );
    {
        let server = state.lock().unwrap();
        assert_eq!(server["INBOX"].messages[&1].flags, "\\Seen");
        assert!(!server["INBOX"].messages.contains_key(&2));
        assert_eq!(server["Archive"].messages[&8].flags, "\\Seen", "moved with the star removed");
    }
    assert_eq!(core.store().mailbox_copies(archive).unwrap().iter().map(|c| c.0).collect::<Vec<_>>(), vec![7, 8]);
    assert!(found(&core, "is:unread").is_empty());

    // The server's state now matches: another pass changes nothing.
    assert_eq!(sync(&core, account, addr).await, SyncReport { mailboxes: 3, ..Default::default() });
}

#[tokio::test(flavor = "multi_thread")]
async fn actions_inside_the_undo_window_are_not_sent_and_survive_a_sync() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, trash) = boxes(&core, account);
    let invoice = doc(&core, inbox, "Invoice for November");

    let far_future = i64::MAX / 2;
    let read =
        core.store().enqueue_set_flags(inbox, invoice, Flags::SEEN, Flags::default(), far_future, 0).unwrap().unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.flag_changes), (0, 0), "sync must not undo the local change");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&1].flags, "");
    assert!(found(&core, "is:unread").is_empty());
    assert!(core.store().undo_action(read).unwrap());
    assert_eq!(found(&core, "is:unread"), vec!["Invoice for November"]);

    // Same for a delete that is still undoable: the message stays in the trash locally.
    let deleted = core.store().enqueue_move(inbox, invoice, trash, far_future, 0).unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.removed_copies, report.deleted_messages), (0, 0, 0), "{report:?}");
    assert_eq!(found(&core, "invoice in:trash"), vec!["Invoice for November"]);
    assert!(core.store().undo_action(deleted).unwrap());
    assert_eq!(found(&core, "invoice in:inbox"), vec!["Invoice for November"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_action_the_server_refuses_is_rolled_back() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, archive, _) = boxes(&core, account);
    let lunch = doc(&core, inbox, "Lunch");

    // The archive disappears on the server before the move is sent.
    core.store().enqueue_move(inbox, lunch, archive, 0, 0).unwrap();
    state.lock().unwrap().remove("Archive");
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (0, 1), "{report:?}");
    assert_eq!(found(&core, "lunch in:inbox"), vec!["Lunch"], "back where it was");
}

/// A message without a readable date, or dated years ahead, is listed by
/// when the server received it; also one stored before that was asked.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_without_a_usable_date_gets_the_time_it_arrived() {
    let state = server_state();
    let dated = |id: &str, date: &str| {
        message("", format!("Message-ID: <{id}>\r\n{date}From: a@x.com\r\nSubject: {id}\r\n\r\nHi.\r\n").into_bytes())
    };
    {
        let mut state = state.lock().unwrap();
        let inbox = state.get_mut("INBOX").unwrap();
        inbox.messages.insert(3, dated("none@x", ""));
        inbox.messages.insert(4, dated("odd@x", "Date: yesterday\r\n"));
        inbox.messages.insert(5, dated("ahead@x", "Date: Mon, 1 Jan 2099 00:00:00 +0000\r\n"));
        inbox.messages.insert(6, dated("fine@x", "Date: Mon, 5 Jan 2026 10:00:00 +0000\r\n"));
    }
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    let dates = || {
        ["none@x", "odd@x", "ahead@x", "fine@x"].map(|subject| {
            let rows = core.store().list_mailbox(inbox, 0, 50).unwrap();
            rows.iter().find(|row| row.subject == subject).unwrap().date
        })
    };
    let arrived = Some(1_772_526_600);
    let expected = [arrived, arrived, arrived, Some(1_767_607_200)];
    assert_eq!(dates(), expected);

    // As an older version left it, in a mailbox where nothing changed since.
    core.store().date_by_arrival(inbox, 3, 0, i64::MAX).unwrap();
    sync(&core, account, addr).await;
    assert_eq!(dates(), expected);
}

/// A copy another client, or a server that cannot move, only marked as
/// deleted is gone here, and comes back when the mark is taken off.
#[tokio::test(flavor = "multi_thread")]
async fn a_copy_marked_deleted_is_not_shown() {
    let state = server_state();
    let mark = |uid: u32, flags: &str| {
        state.lock().unwrap().get_mut("INBOX").unwrap().messages.get_mut(&uid).unwrap().flags = flags.into();
    };
    mark(1, "\\Deleted");
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    assert_eq!(found(&core, "in:inbox"), vec!["Lunch"]);

    mark(1, "");
    mark(2, "\\Seen \\Deleted");
    sync(&core, account, addr).await;
    assert_eq!(found(&core, "in:inbox"), vec!["Invoice for November"]);
}

/// A server that marks no folders still gets sent mail filed and deleted
/// mail moved, by the folders' names.
#[tokio::test(flavor = "multi_thread")]
async fn unmarked_folders_get_their_role_from_their_name() {
    let state = server_state();
    {
        let mut state = state.lock().unwrap();
        state.remove("Trash");
        for name in ["INBOX/Sent Items", "INBOX/Drafts", "INBOX/Deleted Items"] {
            state.insert(name.into(), FakeMailbox { uidvalidity: 1, ..Default::default() });
        }
    }
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let mailboxes = core.store().mailboxes(account).unwrap();
    let role = |role: MailboxRole| mailboxes.iter().find(|m| m.role == Some(role)).map(|m| m.name.as_str());
    assert_eq!(role(MailboxRole::Sent), Some("INBOX/Sent Items"));
    assert_eq!(role(MailboxRole::Drafts), Some("INBOX/Drafts"));
    assert_eq!(role(MailboxRole::Trash), Some("INBOX/Deleted Items"));
}

/// A change the server cannot make just now stays done here and is sent
/// again after a pause, with later changes to the message after it; a day
/// of refusals undoes it.
#[tokio::test(flavor = "multi_thread")]
async fn an_action_a_busy_server_refuses_is_sent_again() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, archive, _) = boxes(&core, account);
    let lunch = doc(&core, inbox, "Lunch");
    let flush = |now: i64| {
        let core = &core;
        async move {
            let stream = TcpStream::connect(addr).await.unwrap();
            let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
            let report = flush_actions(core, account, &mut session, now).await.unwrap();
            (report.applied, report.rejected)
        }
    };

    core.store().enqueue_set_flags(inbox, lunch, Flags::ANSWERED, Flags::default(), 0, 0).unwrap();
    core.store().enqueue_move(inbox, lunch, archive, 0, 0).unwrap();
    state.lock().unwrap().get_mut("INBOX").unwrap().busy = true;
    assert_eq!(flush(1_000).await, (0, 0));
    assert_eq!(found(&core, "lunch in:inbox"), Vec::<String>::new(), "still archived here");
    state.lock().unwrap().get_mut("INBOX").unwrap().busy = false;
    assert_eq!(flush(1_030).await, (0, 0), "not before the pause is over");
    assert_eq!(flush(1_061).await, (2, 0), "the flag, then the move");
    assert!(state.lock().unwrap()["Archive"].messages.values().any(|message| message.flags.contains("Answered")));

    let invoice = doc(&core, inbox, "Invoice for November");
    core.store().enqueue_move(inbox, invoice, archive, 0, 0).unwrap();
    state.lock().unwrap().get_mut("INBOX").unwrap().busy = true;
    let mut now = 2_000;
    for _ in 0..40 {
        if flush(now).await == (0, 1) {
            break;
        }
        now += 3_600;
    }
    assert!((80_000..100_000).contains(&now), "given up after a day, not {now}");
    assert_eq!(found(&core, "invoice in:inbox"), vec!["Invoice for November"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_queued_action_on_a_renumbered_mailbox_is_refused_without_touching_the_server() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, archive, _) = boxes(&core, account);
    let invoice = doc(&core, inbox, "Invoice for November");
    let lunch = doc(&core, inbox, "Lunch");
    core.store().enqueue_set_flags(inbox, invoice, Flags::SEEN, Flags::default(), 0, 0).unwrap();
    core.store().enqueue_move(inbox, lunch, archive, 0, 0).unwrap();

    // The server renumbers the inbox: UIDs 1 and 2 now belong to other messages.
    {
        let mut boxes = state.lock().unwrap();
        let inbox = boxes.get_mut("INBOX").unwrap();
        inbox.uidvalidity = 2;
        let old = std::mem::take(&mut inbox.messages);
        inbox.messages.insert(1, message("", raw("new1@x", "Strangers", "Someone else.")));
        inbox.messages.insert(2, message("", raw("new2@x", "Others", "Someone else again.")));
        for (uid, msg) in old {
            inbox.messages.insert(uid + 100, msg);
        }
    }
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (0, 2), "{report:?}");
    {
        let server = state.lock().unwrap();
        assert_eq!(server["INBOX"].messages[&1].flags, "", "no STORE reached the renumbered UID");
        assert_eq!(server["INBOX"].messages.len(), 4, "no MOVE took a message out");
        assert_eq!(server["Archive"].messages.len(), 1);
    }
    assert!(core.store().due_actions(account, i64::MAX / 2).unwrap().is_empty());
    assert_eq!(found(&core, "lunch in:inbox"), vec!["Lunch"], "shown where the server has it");
    assert!(found(&core, "in:archive").iter().all(|subject| subject != "Lunch"));
}

/// Connect, log in and send the due queued actions once, outside a sync pass.
async fn flush(core: &Core, account: AccountId, addr: std::net::SocketAddr) -> rimu_sync::FlushReport {
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let flushed = flush_actions(core, account, &mut session, i64::MAX / 2).await.unwrap();
    session.logout().await.unwrap();
    flushed
}

/// Run a first sync of `big_inbox(120)` whose connection drops after the
/// first batch, as a quit or a lost network does during a long first import.
/// Returns the inbox's store id; the newest 50 messages are stored.
async fn interrupted_first_import(
    state: &Mailboxes,
    core: &Core,
    account: AccountId,
    addr: std::net::SocketAddr,
) -> MailboxId {
    state.lock().unwrap().get_mut("INBOX").unwrap().drop_after_body_fetches = Some(1);
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    assert!(sync_account(core, account, &mut session).await.is_err());
    state.lock().unwrap().get_mut("INBOX").unwrap().drop_after_body_fetches = None;
    let inbox = core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == "INBOX").unwrap().id;
    assert_eq!(core.store().mailbox_copies(inbox).unwrap().len(), 50);
    inbox
}

/// Give the fake inbox a new UIDVALIDITY and fill UIDs `1..=count` with
/// other messages ("Other 1" ...), as a server that rebuilt its index does.
fn renumber_inbox(state: &Mailboxes, count: u32) {
    let mut boxes = state.lock().unwrap();
    let inbox = boxes.get_mut("INBOX").unwrap();
    inbox.uidvalidity = 2;
    inbox.messages.clear();
    for uid in 1..=count {
        inbox.messages.insert(uid, message("", raw(&format!("other{uid}@x"), &format!("Other {uid}"), "body")));
    }
}

/// Subjects of the copies stored in a mailbox.
fn subjects_in(core: &Core, mailbox: MailboxId) -> Vec<String> {
    core.store().list_mailbox(mailbox, 0, 500).unwrap().into_iter().map(|m| m.subject).collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn an_action_is_sent_while_the_first_download_of_its_mailbox_is_unfinished() {
    let state = big_inbox(120);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    let inbox = interrupted_first_import(&state, &core, account, addr).await;
    assert_eq!(core.store().mailbox(inbox).unwrap().uidvalidity, Some(1), "kept before any copy was stored");
    let newest = doc(&core, inbox, "Message 120");
    core.store().enqueue_set_flags(inbox, newest, Flags::SEEN, Flags::default(), 0, 0).unwrap();

    // The copy was downloaded under the UIDVALIDITY the server still has, so the action goes out.
    let flushed = flush(&core, account, addr).await;
    assert_eq!((flushed.applied, flushed.rejected), (1, 0), "{flushed:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&120].flags, "\\Seen");
    assert!(!core.store().pending_uids(inbox).unwrap().contains(&120));
}

#[tokio::test(flavor = "multi_thread")]
async fn an_interrupted_first_import_of_a_mailbox_the_server_renumbers_keeps_no_stale_copy_or_action() {
    let state = big_inbox(120);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    let inbox = interrupted_first_import(&state, &core, account, addr).await;
    let newest = doc(&core, inbox, "Message 120");
    core.store().enqueue_set_flags(inbox, newest, Flags::SEEN, Flags::default(), 0, 0).unwrap();

    // UID 120 now names another message.
    renumber_inbox(&state, 120);
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (0, 1), "{report:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&120].flags, "", "no STORE reached the reused UID");
    assert!(core.store().due_actions(account, i64::MAX / 2).unwrap().is_empty());
    let subjects = subjects_in(&core, inbox);
    assert_eq!(subjects.len(), 120, "{subjects:?}");
    assert!(subjects.iter().all(|s| s.starts_with("Other ")), "no stale copy kept: {subjects:?}");
    assert!(found(&core, "\"message 120\"").is_empty(), "the old messages left with their last copy");
    let stored = core.store().mailbox(inbox).unwrap();
    assert_eq!((stored.uidvalidity, stored.uidnext), (Some(2), Some(121)));
}

#[tokio::test(flavor = "multi_thread")]
async fn an_interrupted_first_import_resumes_as_existing_mail_and_later_mail_is_new() {
    use rimu_store::RuleAction;
    let state = big_inbox(120);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    rule_on_subject(&core, account, "Stars", "message", vec![RuleAction::Star]);
    interrupted_first_import(&state, &core, account, addr).await;

    let resumed = sync(&core, account, addr).await;
    assert_eq!((resumed.downloaded, resumed.rules.checked), (71, 0), "resumed, and not new mail: {resumed:?}");
    assert!(found(&core, "is:starred").is_empty());

    state
        .lock()
        .unwrap()
        .get_mut("INBOX")
        .unwrap()
        .messages
        .insert(121, message("", raw("big121@x", "Message 121", "new")));
    let later = sync(&core, account, addr).await;
    assert_eq!((later.downloaded, later.rules.checked, later.rules.applied()), (1, 1, 1), "{later:?}");
    assert_eq!(found(&core, "is:starred"), ["Message 121"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_action_from_an_older_unfinished_first_download_waits_until_its_mailbox_is_looked_at() {
    let state = big_inbox(120);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let inbox = core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == "INBOX").unwrap();
    // As an earlier version left an unfinished first download: copies, but no UIDVALIDITY.
    core.store().set_sync_cursor(inbox.id, SyncCursor::default()).unwrap();
    let newest = doc(&core, inbox.id, "Message 120");
    core.store().enqueue_set_flags(inbox.id, newest, Flags::SEEN, Flags::default(), 0, 0).unwrap();

    // Under which UIDVALIDITY the copy was stored is unknown: the action waits, still queued.
    let flushed = flush(&core, account, addr).await;
    assert_eq!((flushed.applied, flushed.rejected), (0, 0), "{flushed:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&120].flags, "");
    assert!(core.store().pending_uids(inbox.id).unwrap().contains(&120));

    // A pass takes the server's UIDVALIDITY (nothing shows the UIDs changed); then it goes out.
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.removed_copies), (0, 0), "{report:?}");
    assert_eq!(core.store().mailbox(inbox.id).unwrap().uidvalidity, Some(1));
    let flushed = flush(&core, account, addr).await;
    assert_eq!((flushed.applied, flushed.rejected), (1, 0), "{flushed:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&120].flags, "\\Seen");
}

/// Copies stored without a UIDVALIDITY are kept when the server has the same
/// messages: also one without a `Message-ID`, and a draft that an earlier
/// version uploaded with the id it had made for such a message.
#[tokio::test(flavor = "multi_thread")]
async fn stored_mail_without_a_message_id_is_not_downloaded_again() {
    let state = server_state();
    {
        let mut boxes = state.lock().unwrap();
        let inbox = boxes.get_mut("INBOX").unwrap();
        inbox.messages.insert(3, message("", b"Subject: Report\r\n\r\nAll jobs ran.\r\n".to_vec()));
        let former = "former-0123456789abcdef0123456789abcdef@synthetic";
        inbox.messages.insert(4, message("", raw(former, "Plan", "A draft")));
    }
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    core.store().set_sync_cursor(inbox, SyncCursor::default()).unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.removed_copies), (0, 0), "{report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_older_unfinished_first_download_with_uids_past_the_servers_is_downloaded_again() {
    let state = big_inbox(120);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let inbox = core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == "INBOX").unwrap().id;
    core.store().set_sync_cursor(inbox, SyncCursor::default()).unwrap();
    let newest = doc(&core, inbox, "Message 120");
    core.store().enqueue_set_flags(inbox, newest, Flags::SEEN, Flags::default(), 0, 0).unwrap();

    // Renumbered to fewer UIDs: stored UID 120 is past the server's UIDNEXT, so the
    // stored UIDs cannot be this server's.
    renumber_inbox(&state, 60);
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (0, 0), "{report:?}");
    assert!(core.store().due_actions(account, i64::MAX / 2).unwrap().is_empty(), "dropped with the old copies");
    assert!(state.lock().unwrap()["INBOX"].messages.values().all(|m| m.flags.is_empty()));
    let subjects = subjects_in(&core, inbox);
    assert_eq!(subjects.len(), 60);
    assert!(subjects.iter().all(|s| s.starts_with("Other ")), "{subjects:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_uid_from_copyuid_is_kept_only_under_the_uidvalidity_stored_for_its_mailbox() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, archive, _) = boxes(&core, account);
    let lunch = doc(&core, inbox, "Lunch");

    // The archive was renumbered on the server since it was downloaded.
    state.lock().unwrap().get_mut("Archive").unwrap().uidvalidity = 2;
    core.store().enqueue_move(inbox, lunch, archive, 0, 0).unwrap();
    let flushed = flush(&core, account, addr).await;
    assert_eq!((flushed.applied, flushed.rejected), (1, 0), "{flushed:?}");
    let uids: Vec<u32> = core.store().mailbox_copies(archive).unwrap().into_iter().map(|c| c.0).collect();
    assert_eq!(uids, [7], "UID 8 of the new numbering is not stored beside the old ones");

    let report = sync(&core, account, addr).await;
    assert_eq!(report.downloaded, 2, "{report:?}");
    assert_eq!(found(&core, "in:archive"), ["Lunch", "Old invoice"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_wrong_password_is_a_login_error() {
    let addr = fake_imap::start(server_state(), PASSWORD).await;
    let stream = TcpStream::connect(addr).await.unwrap();
    let err = login(stream, "me@example.com", "wrong").await.err().unwrap();
    assert!(matches!(err, SyncError::Login(_)), "{err:?}");
}

#[tokio::test(start_paused = true)]
async fn a_server_that_never_greets_times_out() {
    // Accept the connection and say nothing.
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let silent = tokio::spawn(async move {
        let (socket, _) = listener.accept().await.unwrap();
        std::future::pending::<()>().await;
        drop(socket);
    });
    let stream = TcpStream::connect(addr).await.unwrap();
    let err = login(stream, "me@example.com", PASSWORD).await.err().unwrap();
    assert!(matches!(err, SyncError::Timeout { .. }), "{err:?}");
    silent.abort();
}

#[tokio::test(flavor = "multi_thread")]
async fn sent_mail_is_copied_to_the_sent_mailbox_and_comes_back_as_one_message() {
    let state = server_state();
    state
        .lock()
        .unwrap()
        .insert("Sent".into(), FakeMailbox { attributes: "\\Sent".into(), uidvalidity: 1, ..Default::default() });
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();

    // A message the SMTP server has accepted and that still needs its copy.
    let raw = raw("sent-1@x", "Quarterly numbers", "Attached.");
    let rcpt = vec!["anna@example.com".to_string()];
    let outgoing = rimu_store::NewOutgoing {
        account,
        raw: &raw,
        mail_from: "me@example.com",
        rcpt_to: &rcpt,
        subject: "Quarterly numbers",
        thread_anchor: None,
        preview: "",
        encrypt: None,
        sign: None,
        footer: None,
        marks: None,
        files: &[],
    };
    let id = core.store().enqueue_outgoing(&outgoing, 0, 0).unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    assert!(core.store().mark_outgoing_sent(id, true).unwrap());

    let report = sync(&core, account, addr).await;
    assert_eq!(report.sent_copies, 1, "{report:?}");
    assert!(core.store().outbox(account).unwrap().is_empty());
    {
        let server = state.lock().unwrap();
        let copy = &server["Sent"].messages[&1];
        assert_eq!((copy.flags.as_str(), &copy.raw), ("\\Seen", &raw));
    }
    assert_eq!(found(&core, "quarterly in:sent"), vec!["Quarterly numbers"]);
    assert_eq!(sync(&core, account, addr).await.sent_copies, 0);
}

/// Queue a message, let the SMTP server "accept" it and file it locally in
/// Sent, as a send does; it then waits for its copy on the server. Returns
/// its outbox entry.
fn sent_and_waiting_for_its_copy(core: &Core, account: AccountId, raw: &[u8]) -> OutboxId {
    let rcpt = vec!["anna@example.com".to_string()];
    let outgoing = rimu_store::NewOutgoing {
        account,
        raw,
        mail_from: "me@example.com",
        rcpt_to: &rcpt,
        subject: "Quarterly numbers",
        thread_anchor: None,
        preview: "",
        encrypt: None,
        sign: None,
        footer: None,
        marks: None,
        files: &[],
    };
    let id = core.store().enqueue_outgoing(&outgoing, 0, 0).unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    assert!(core.store().mark_outgoing_sent(id, true).unwrap());
    assert!(core.file_sent_locally(account, id, raw).unwrap());
    id
}

#[tokio::test(flavor = "multi_thread")]
async fn sent_mail_waiting_for_its_copy_goes_to_the_sent_mailbox_the_server_lists_now() {
    let state = server_state();
    state
        .lock()
        .unwrap()
        .insert("Sent".into(), FakeMailbox { attributes: "\\Sent".into(), uidvalidity: 1, ..Default::default() });
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let raw = raw("sent-1@x", "Quarterly numbers", "Attached.");
    sent_and_waiting_for_its_copy(&core, account, &raw);

    // The server renames Sent; the old row stays while its placeholder waits.
    {
        let mut boxes = state.lock().unwrap();
        let sent = boxes.remove("Sent").unwrap();
        boxes.insert("Sent Items".into(), sent);
        boxes.get_mut("INBOX").unwrap().messages.insert(3, message("", raw_new()));
    }
    let report = sync(&core, account, addr).await;
    assert_eq!(
        (report.sent_copies, report.downloaded),
        (1, 2),
        "copied, then downloaded with the new mail: {report:?}"
    );
    assert!(core.store().outbox(account).unwrap().is_empty());
    assert_eq!(state.lock().unwrap()["Sent Items"].messages.values().map(|m| &m.raw).collect::<Vec<_>>(), [&raw]);

    // With its placeholder gone, the old row goes on the next pass.
    let report = sync(&core, account, addr).await;
    assert_eq!(report.mailboxes_retired, 1, "{report:?}");
    assert_eq!(mailbox_named(&core, account, "Sent"), None);
    assert_eq!(found(&core, "quarterly in:sent"), ["Quarterly numbers"]);
}

/// A new message for the fake inbox.
fn raw_new() -> Vec<u8> {
    raw("new-1@x", "Fresh news", "Hello again.")
}

#[tokio::test(flavor = "multi_thread")]
async fn a_sent_copy_waits_while_the_server_lists_no_sent_mailbox_and_the_pass_goes_on() {
    let state = server_state();
    state
        .lock()
        .unwrap()
        .insert("Sent".into(), FakeMailbox { attributes: "\\Sent".into(), uidvalidity: 1, ..Default::default() });
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let raw = raw("sent-1@x", "Quarterly numbers", "Attached.");
    sent_and_waiting_for_its_copy(&core, account, &raw);

    // Sent is gone with nothing in its place: the stored one is not a target.
    let sent = {
        let mut boxes = state.lock().unwrap();
        boxes.get_mut("INBOX").unwrap().messages.insert(3, message("", raw_new()));
        boxes.remove("Sent").unwrap()
    };
    let report = sync(&core, account, addr).await;
    assert_eq!((report.sent_copies, report.downloaded), (0, 1), "{report:?}");
    assert_eq!(core.store().outbox(account).unwrap().len(), 1, "still waiting for its copy");

    // Once the server has it again, the copy goes up.
    state.lock().unwrap().insert("Sent".into(), sent);
    let report = sync(&core, account, addr).await;
    assert_eq!(report.sent_copies, 1, "{report:?}");
    assert!(core.store().outbox(account).unwrap().is_empty());
}

/// A sent message whose file is gone waits for its copy by itself: the other
/// copies go up and the mailboxes are synced.
#[tokio::test(flavor = "multi_thread")]
async fn a_sent_copy_that_cannot_be_read_holds_up_nothing_else() {
    let state = server_state();
    state
        .lock()
        .unwrap()
        .insert("Sent".into(), FakeMailbox { attributes: "\\Sent".into(), uidvalidity: 1, ..Default::default() });
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (dir, core, account) = core();
    sync(&core, account, addr).await;
    let files = dir.path().join("store").join("messages");
    let stored = |known: &BTreeMap<std::path::PathBuf, Vec<u8>>| -> BTreeMap<std::path::PathBuf, Vec<u8>> {
        let mut found = BTreeMap::new();
        let mut folders = vec![files.clone()];
        while let Some(folder) = folders.pop() {
            for entry in std::fs::read_dir(folder).unwrap() {
                let path = entry.unwrap().path();
                if path.is_dir() {
                    folders.push(path);
                } else if !known.contains_key(&path) {
                    found.insert(path.clone(), std::fs::read(&path).unwrap());
                }
            }
        }
        found
    };
    let before = stored(&BTreeMap::new());
    let (first, second) = (raw("sent-1@x", "First sent", "One."), raw("sent-2@x", "Second sent", "Two."));
    let first_id = sent_and_waiting_for_its_copy(&core, account, &first);
    let lost = stored(&before);
    assert_eq!(lost.len(), 1);
    sent_and_waiting_for_its_copy(&core, account, &second);
    for (damaged, text) in [(false, "gone"), (true, "damaged")] {
        for path in lost.keys() {
            if damaged {
                std::fs::write(path, b"not what was sent").unwrap();
            } else {
                std::fs::remove_file(path).unwrap();
            }
        }
        let uid = if damaged { 4 } else { 3 };
        let new = raw(&format!("new-{uid}@x"), "Fresh news", "Hello again.");
        state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(uid, message("", new));

        let report = sync(&core, account, addr).await;
        let copied = usize::from(!damaged);
        assert_eq!(
            (report.sent_copies, &report.sent_copies_unreadable),
            (copied, &vec![first_id]),
            "{text}: {report:?}"
        );
        assert_eq!(report.new_messages, 1, "{text}: {report:?}");
        assert_eq!(state.lock().unwrap()["Sent"].messages.values().map(|m| &m.raw).collect::<Vec<_>>(), [&second]);
        let outbox = core.store().outbox(account).unwrap();
        assert_eq!(outbox.iter().map(|item| item.state).collect::<Vec<_>>(), [OutboxState::Sent], "{text}");
        assert!(core.store().due_outgoing(account, i64::MAX).unwrap().is_empty(), "{text}: not sent again");
    }

    // With the file back, its copy goes up like any other. Another message
    // that cannot be read now is reported as itself.
    for (path, bytes) in &lost {
        std::fs::write(path, bytes).unwrap();
    }
    let before = stored(&BTreeMap::new());
    let third_id = sent_and_waiting_for_its_copy(&core, account, &raw("sent-3@x", "Third sent", "Three."));
    for path in stored(&before).keys() {
        std::fs::remove_file(path).unwrap();
    }
    assert_ne!(third_id, first_id);
    let report = sync(&core, account, addr).await;
    assert_eq!((report.sent_copies, &report.sent_copies_unreadable), (1, &vec![third_id]), "{report:?}");
    assert_eq!(state.lock().unwrap()["Sent"].messages.len(), 2);
    let outbox = core.store().outbox(account).unwrap();
    assert_eq!(outbox.iter().map(|item| (item.id, item.state)).collect::<Vec<_>>(), [(third_id, OutboxState::Sent)]);
    assert!(core.store().due_outgoing(account, i64::MAX).unwrap().is_empty(), "not sent again");
}

#[tokio::test(flavor = "multi_thread")]
async fn gmail_progress_counts_each_message_once() {
    // Two messages, both in All Mail; one also in the inbox and under a label.
    let mut boxes = BTreeMap::new();
    for (name, attributes, uids) in
        [("INBOX", "", vec![(4, 1)]), ("Work", "", vec![(7, 1)]), ("[Gmail]/All Mail", "\\All", vec![(90, 1), (91, 2)])]
    {
        let mut mailbox = FakeMailbox { attributes: attributes.into(), uidvalidity: 1, ..Default::default() };
        for (uid, id) in uids {
            let msg = FakeMessage {
                flags: String::new(),
                raw: raw(&format!("g{id}@x"), &format!("Message {id}"), "Body."),
                gmail_id: Some(1000 + id),
            };
            mailbox.messages.insert(uid, msg);
        }
        boxes.insert(name.to_string(), mailbox);
    }
    let state: Mailboxes = Arc::new(Mutex::new(boxes));
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();

    let seen: Mutex<Vec<SyncProgress>> = Mutex::new(Vec::new());
    let on_progress = |p: &SyncProgress| seen.lock().unwrap().push(p.clone());
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let report = sync_account_with(&core, account, &mut session, &on_progress).await.unwrap();
    session.logout().await.unwrap();

    assert_eq!((report.downloaded, report.linked), (2, 2), "{report:?}");
    let seen = seen.into_inner().unwrap();
    assert!(seen.iter().all(|p| p.total == 2), "two messages, not four copies: {seen:?}");
    assert_eq!(seen.last().map(|p| p.done), Some(2));
    assert_eq!(core.store().account_message_count(account).unwrap(), 2);

    // A later pass starts from what is stored, counted the same way.
    let first: Mutex<Option<SyncProgress>> = Mutex::new(None);
    let on_progress = |p: &SyncProgress| {
        first.lock().unwrap().get_or_insert_with(|| p.clone());
    };
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    sync_account_with(&core, account, &mut session, &on_progress).await.unwrap();
    session.logout().await.unwrap();
    let first = first.into_inner().unwrap().unwrap();
    assert_eq!((first.done, first.total), (2, 2));
}

#[tokio::test(flavor = "multi_thread")]
async fn gmail_label_copies_are_linked_instead_of_downloaded_again() {
    // The same message under two labels, as Gmail presents it over IMAP.
    let mut boxes = BTreeMap::new();
    for (name, attributes, uid) in [("INBOX", "", 4), ("[Gmail]/All Mail", "\\All", 90)] {
        let mut mailbox = FakeMailbox { attributes: attributes.into(), uidvalidity: 1, ..Default::default() };
        let msg = FakeMessage {
            flags: String::new(),
            raw: raw("g1@x", "Labelled", "Same message."),
            gmail_id: Some(1234567890123),
        };
        mailbox.messages.insert(uid, msg);
        boxes.insert(name.to_string(), mailbox);
    }
    let state: Mailboxes = Arc::new(Mutex::new(boxes));
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();

    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.linked, report.new_messages), (1, 1, 1), "{report:?}");
    assert_eq!(found(&core, "labelled in:inbox"), vec!["Labelled"]);
    assert_eq!(found(&core, "labelled in:all").len(), 1);
    let boxes = core.store().mailboxes(account).unwrap();
    for mailbox in &boxes {
        assert_eq!(core.store().list_mailbox(mailbox.id, 0, 10).unwrap().len(), 1, "{}", mailbox.name);
    }

    // A new label on the server is picked up without another download.
    {
        let mut server = state.lock().unwrap();
        let copy = server["INBOX"].messages[&4].clone();
        let mut label = FakeMailbox { uidvalidity: 1, ..Default::default() };
        label.messages.insert(1, copy);
        server.insert("Receipts".into(), label);
    }
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.linked), (0, 1), "{report:?}");
}

/// A folder the server calls Drafts at first and Sent later: its mail counts
/// then, except what is still a draft or gone. A folder change may have
/// recorded the new kind before.
#[tokio::test(flavor = "multi_thread")]
async fn mail_counts_when_its_folder_is_no_longer_drafts() {
    let kept = message("\\Seen", raw("o1@x", "Outgoing", "Sent long ago."));
    let draft = message("\\Seen \\Draft", kept.raw.clone());
    for recorded in [false, true] {
        for (now, received) in [(Some(&kept), Some(1)), (Some(&draft), None), (None, None)] {
            let name = format!("recorded: {recorded}, now: {:?}", now.map(|message| &message.flags));
            let mut folder = FakeMailbox { attributes: "\\Drafts".into(), uidvalidity: 1, ..Default::default() };
            folder.messages.insert(1, kept.clone());
            let state: Mailboxes = Arc::new(Mutex::new(BTreeMap::from([
                ("INBOX".to_string(), FakeMailbox { uidvalidity: 1, ..Default::default() }),
                ("Custom".to_string(), folder),
            ])));
            let addr = fake_imap::start(state.clone(), PASSWORD).await;
            let (_dir, core, account) = core();
            sync(&core, account, addr).await;
            assert_eq!(core.contact("anna@example.com").unwrap(), None, "{name}");

            {
                let mut state = state.lock().unwrap();
                let folder = state.get_mut("Custom").unwrap();
                folder.attributes = "\\Sent".into();
                folder.messages.clear();
                folder.messages.extend(now.map(|message| (1, message.clone())));
            }
            if recorded {
                let listed = ListedMailbox { name: "Custom", role: Some(MailboxRole::Sent), delimiter: Some('/') };
                core.store().record_listing(account, &[listed]).unwrap();
                // What the app does when it is opened again.
                assert_eq!(core.count_people_step(0, 10).unwrap(), None, "{name}");
            }
            sync(&core, account, addr).await;
            assert_eq!(core.contact("anna@example.com").unwrap().map(|who| who.received), received, "{name}");
        }
    }
}

/// Gmail lists a message that was a draft in another label: its people count
/// from then on, also when its bytes are not downloaded again.
#[tokio::test(flavor = "multi_thread")]
async fn a_gmail_draft_is_counted_once_a_copy_is_no_draft() {
    let message = |flags: &str| FakeMessage {
        flags: flags.into(),
        raw: raw("d1@x", "Finished", "Now it is mail."),
        gmail_id: Some(77),
    };
    let mut drafts = FakeMailbox { attributes: "\\Drafts".into(), uidvalidity: 1, ..Default::default() };
    drafts.messages.insert(1, message("\\Draft"));
    let state: Mailboxes = Arc::new(Mutex::new(BTreeMap::from([
        ("INBOX".to_string(), FakeMailbox { uidvalidity: 1, ..Default::default() }),
        ("[Gmail]/Drafts".to_string(), drafts),
    ])));
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    assert_eq!(core.contact("anna@example.com").unwrap(), None);

    state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(1, message(""));
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.linked), (0, 1), "{report:?}");
    assert_eq!(core.contact("anna@example.com").unwrap().map(|who| who.received), Some(1));
}

#[tokio::test(flavor = "multi_thread")]
async fn push_reconnects_after_a_dropped_connection_retries_at_once_when_asked_and_stops_on_request() {
    use rimu_sync::{push_inbox, PushEvent};
    // The push loop needs TLS to a real host, so point it at a closed local
    // port: every attempt fails fast, which exercises the retry path.
    let (_dir, core, account) = core();
    core.store().set_imap_server(account, "127.0.0.1", 1).unwrap();
    let account = core.store().account(account).unwrap();
    let core = Arc::new(core);
    let stop = Arc::new(tokio::sync::Notify::new());
    let refresh = Arc::new(tokio::sync::Notify::new());
    let (events, mut seen) = tokio::sync::mpsc::unbounded_channel();
    let task = tokio::spawn(push_inbox(
        core,
        account,
        Arc::new(rimu_sync::Credential::Password(PASSWORD.into())),
        move |e| events.send(e).unwrap(),
        refresh.clone(),
        stop.clone(),
    ));

    // Every attempt is announced when it starts.
    let starting = tokio::time::timeout(std::time::Duration::from_secs(10), seen.recv()).await.unwrap().unwrap();
    assert_eq!(starting, PushEvent::Connecting);
    let first = tokio::time::timeout(std::time::Duration::from_secs(10), seen.recv()).await.unwrap().unwrap();
    assert!(matches!(first, PushEvent::Disconnected { retry_in: 5, .. }), "{first:?}");
    // Asking to check now cuts the 5 second wait short, and the waits start over at 5.
    let asked = std::time::Instant::now();
    refresh.notify_one();
    let starting = tokio::time::timeout(std::time::Duration::from_secs(10), seen.recv()).await.unwrap().unwrap();
    assert_eq!(starting, PushEvent::Connecting);
    assert!(asked.elapsed() < std::time::Duration::from_secs(3), "started only after {:?}", asked.elapsed());
    let second = tokio::time::timeout(std::time::Duration::from_secs(10), seen.recv()).await.unwrap().unwrap();
    assert!(matches!(second, PushEvent::Disconnected { retry_in: 5, .. }), "{second:?}");
    assert!(asked.elapsed() < std::time::Duration::from_secs(3), "retried only after {:?}", asked.elapsed());
    stop.notify_one();
    tokio::time::timeout(std::time::Duration::from_secs(10), task).await.expect("push did not stop").unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn push_asked_to_check_now_gives_up_a_stalled_connection_attempt_and_can_be_stopped_during_one() {
    use rimu_sync::{push_inbox, PushEvent};
    // A server that accepts connections and then says nothing: the TLS
    // handshake stalls, like a connection that died while the computer slept.
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let (accepted, mut connections) = tokio::sync::mpsc::unbounded_channel();
    tokio::spawn(async move {
        let mut held = Vec::new();
        while let Ok((socket, _)) = listener.accept().await {
            held.push(socket);
            accepted.send(()).unwrap();
        }
    });
    let (_dir, core, account) = core();
    core.store().set_imap_server(account, "127.0.0.1", port).unwrap();
    let account = core.store().account(account).unwrap();
    let stop = Arc::new(tokio::sync::Notify::new());
    let refresh = Arc::new(tokio::sync::Notify::new());
    let (events, mut seen) = tokio::sync::mpsc::unbounded_channel();
    let task = tokio::spawn(push_inbox(
        Arc::new(core),
        account,
        Arc::new(rimu_sync::Credential::Password(PASSWORD.into())),
        move |e| events.send(e).unwrap(),
        refresh.clone(),
        stop.clone(),
    ));
    let soon = std::time::Duration::from_secs(3);
    tokio::time::timeout(soon, connections.recv()).await.expect("no first attempt").unwrap();

    // Asking to check now does not wait for the stalled attempt's time limit.
    refresh.notify_one();
    tokio::time::timeout(soon, connections.recv()).await.expect("the stalled attempt was not given up").unwrap();
    // Giving up an attempt on request is not a failure to report: only the two starts are.
    assert_eq!(seen.try_recv(), Ok(PushEvent::Connecting));
    assert_eq!(seen.try_recv(), Ok(PushEvent::Connecting));
    assert!(seen.try_recv().is_err());

    // Neither does stopping.
    stop.notify_one();
    tokio::time::timeout(soon, task).await.expect("push did not stop during a stalled attempt").unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn an_action_already_sent_is_undone_on_the_server_by_its_opposite() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, archive, _) = boxes(&core, account);
    let lunch = doc(&core, inbox, "Lunch");

    let archived = core.move_to(inbox, lunch, archive, std::time::Duration::ZERO).unwrap();
    assert_eq!(sync(&core, account, addr).await.actions_applied, 1);
    assert!(!state.lock().unwrap()["INBOX"].messages.contains_key(&2), "archived on the server");

    assert!(core.undo(archived).unwrap(), "undone after it was sent");
    assert_eq!(found(&core, "lunch in:inbox"), vec!["Lunch"], "back locally at once");
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.downloaded), (1, 0), "{report:?}");
    let server = state.lock().unwrap();
    assert_eq!(server["INBOX"].messages.len(), 2, "back on the server");
    assert_eq!(server["Archive"].messages.len(), 1);
    drop(server);
    assert!(!core.undo(archived).unwrap(), "only once");
}

#[tokio::test(flavor = "multi_thread")]
async fn drafts_are_mirrored_to_the_server_as_one_current_copy() {
    let state = server_state();
    state
        .lock()
        .unwrap()
        .insert("Drafts".into(), FakeMailbox { attributes: "\\Drafts".into(), uidvalidity: 1, ..Default::default() });
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;

    let draft = |subject: &str, body: &str| rimu_store::DraftContent {
        account,
        from: None,
        to: vec!["anna@example.com".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: subject.into(),
        markdown: body.into(),
        in_reply_to: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = core.store().save_draft(None, &draft("Plan", "first version"), 100).unwrap();
    assert_eq!(sync(&core, account, addr).await.drafts_uploaded, 1);
    {
        let server = state.lock().unwrap();
        let copies: Vec<_> = server["Drafts"].messages.values().collect();
        assert_eq!(copies.len(), 1);
        assert!(copies[0].flags.contains("\\Draft"));
        let text = String::from_utf8_lossy(&copies[0].raw);
        assert!(
            text.contains("Subject: Plan") && text.contains("first version") && text.contains("anna@example.com"),
            "{text}"
        );
    }
    assert_eq!(sync(&core, account, addr).await.drafts_uploaded, 0, "unchanged drafts are not uploaded again");

    // A second version replaces the first on the server.
    core.store().save_draft(Some(id), &draft("Plan", "second version"), 200).unwrap();
    assert_eq!(sync(&core, account, addr).await.drafts_uploaded, 1);
    {
        let server = state.lock().unwrap();
        let copies: Vec<_> = server["Drafts"].messages.values().collect();
        assert_eq!(copies.len(), 1, "one current copy");
        assert!(String::from_utf8_lossy(&copies[0].raw).contains("second version"));
    }
    // The server copy of a draft being edited here is not listed as mail; the local draft is.
    let drafts_box = core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == "Drafts").unwrap().id;
    assert!(core.store().list_conversations(rimu_store::Scope::Mailbox(drafts_box), 0, 10).unwrap().is_empty());
    assert_eq!(core.store().drafts().unwrap().len(), 1);

    // Discarding (or sending) the draft removes it from the server.
    core.store().delete_draft(id).unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.drafts_removed, report.drafts_uploaded), (1, 0), "{report:?}");
    assert!(state.lock().unwrap()["Drafts"].messages.is_empty());
    assert!(core.store().draft_tombstones(account).unwrap().is_empty());
}

/// A server like [`server_state`] that also has a Drafts mailbox.
fn server_with_drafts() -> Mailboxes {
    let state = server_state();
    state
        .lock()
        .unwrap()
        .insert("Drafts".into(), FakeMailbox { attributes: "\\Drafts".into(), uidvalidity: 1, ..Default::default() });
    state
}

/// A plain draft from `account`.
fn plain_draft(account: AccountId, body: &str) -> rimu_store::DraftContent {
    rimu_store::DraftContent {
        account,
        from: None,
        to: vec!["anna@example.com".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Plan".into(),
        markdown: body.into(),
        in_reply_to: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

/// The bodies of the messages in a server's Drafts mailbox.
fn server_drafts(state: &Mailboxes) -> Vec<String> {
    state.lock().unwrap()["Drafts"].messages.values().map(|m| String::from_utf8_lossy(&m.raw).into_owned()).collect()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_draft_moved_to_another_account_leaves_only_that_accounts_copy() {
    for old_account_first in [true, false] {
        let (first_state, second_state) = (server_with_drafts(), server_with_drafts());
        let first_server = fake_imap::start(first_state.clone(), PASSWORD).await;
        let second_server = fake_imap::start(second_state.clone(), PASSWORD).await;
        let (_dir, core, first) = core();
        let second = core.store().add_account("other@example.com", "Other").unwrap();
        sync(&core, first, first_server).await;
        sync(&core, second, second_server).await;

        let id = core.store().save_draft(None, &plain_draft(first, "written on the first"), 100).unwrap();
        assert_eq!(sync(&core, first, first_server).await.drafts_uploaded, 1);
        assert_eq!(server_drafts(&first_state).len(), 1);

        // The user picks the other account in From.
        core.store().save_draft(Some(id), &plain_draft(second, "sent from the second"), 200).unwrap();
        if old_account_first {
            assert_eq!(sync(&core, first, first_server).await.drafts_removed, 1);
            assert_eq!(sync(&core, second, second_server).await.drafts_uploaded, 1);
        } else {
            assert_eq!(sync(&core, second, second_server).await.drafts_uploaded, 1);
            assert_eq!(sync(&core, first, first_server).await.drafts_removed, 1);
        }
        assert!(server_drafts(&first_state).is_empty(), "old_account_first: {old_account_first}");
        let copies = server_drafts(&second_state);
        assert_eq!(copies.len(), 1);
        assert!(copies[0].contains("sent from the second"));
        let (first_report, second_report) =
            (sync(&core, first, first_server).await, sync(&core, second, second_server).await);
        assert_eq!((first_report.drafts_uploaded, first_report.drafts_removed), (0, 0));
        assert_eq!((second_report.drafts_uploaded, second_report.drafts_removed), (0, 0));
        assert_eq!(core.store().drafts().unwrap().len(), 1, "the local draft stays");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_draft_moved_away_and_back_before_a_sync_keeps_one_copy_on_its_account() {
    let (first_state, second_state) = (server_with_drafts(), server_with_drafts());
    let first_server = fake_imap::start(first_state.clone(), PASSWORD).await;
    let second_server = fake_imap::start(second_state.clone(), PASSWORD).await;
    let (_dir, core, first) = core();
    let second = core.store().add_account("other@example.com", "Other").unwrap();

    let id = core.store().save_draft(None, &plain_draft(first, "first version"), 100).unwrap();
    assert_eq!(sync(&core, first, first_server).await.drafts_uploaded, 1);
    core.store().save_draft(Some(id), &plain_draft(second, "second version"), 200).unwrap();
    core.store().save_draft(Some(id), &plain_draft(first, "third version"), 300).unwrap();

    for _ in 0..2 {
        sync(&core, second, second_server).await;
        sync(&core, first, first_server).await;
    }
    assert!(server_drafts(&second_state).is_empty());
    let copies = server_drafts(&first_state);
    assert_eq!(copies.len(), 1, "{copies:?}");
    assert!(copies[0].contains("third version"));
    assert!(core.store().draft_tombstones(first).unwrap().is_empty());
    assert!(core.store().draft_tombstones(second).unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn two_saves_in_the_same_second_both_reach_the_server() {
    let state = server_with_drafts();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();

    let id = core.store().save_draft(None, &plain_draft(account, "first version"), 100).unwrap();
    let listed = core.store().drafts_to_upload(account).unwrap();
    // The second save lands in the same second, after the first was listed for upload.
    core.store().save_draft(Some(id), &plain_draft(account, "second version"), 100).unwrap();
    assert!(!core.store().mark_draft_uploaded(id, listed[0].revision).unwrap(), "the newer save stays to upload");
    assert_eq!(core.store().drafts_to_upload(account).unwrap().len(), 1);

    assert_eq!(sync(&core, account, addr).await.drafts_uploaded, 1);
    let copies = server_drafts(&state);
    assert_eq!(copies.len(), 1);
    assert!(copies[0].contains("second version"));
    assert!(core.store().drafts_to_upload(account).unwrap().is_empty());
}

/// A server whose inbox holds `count` messages and whose archive holds one.
fn big_inbox(count: u32) -> Mailboxes {
    let mut inbox = FakeMailbox { uidvalidity: 1, ..Default::default() };
    for uid in 1..=count {
        inbox.messages.insert(uid, message("", raw(&format!("big{uid}@x"), &format!("Message {uid}"), "body")));
    }
    let mut archive = FakeMailbox { attributes: "\\Archive".into(), uidvalidity: 1, ..Default::default() };
    archive.messages.insert(1, message("", raw("arch@x", "Archived", "old")));
    let mut boxes = BTreeMap::new();
    boxes.insert("Archive".to_string(), archive);
    boxes.insert("INBOX".to_string(), inbox);
    Arc::new(Mutex::new(boxes))
}

#[tokio::test(flavor = "multi_thread")]
async fn two_accounts_sync_at_the_same_time() {
    // Two servers, two accounts, one core: the rounds overlap and both finish complete.
    let first_server = fake_imap::start(big_inbox(120), PASSWORD).await;
    let second_server = fake_imap::start(big_inbox(80), PASSWORD).await;
    let (_dir, core, first) = core();
    let second = core.store().add_account("other@example.com", "Other").unwrap();

    let (first_report, second_report) =
        tokio::join!(sync(&core, first, first_server), sync(&core, second, second_server));
    // Both accounts hold the same test messages: each downloads its own copies.
    assert_eq!((first_report.downloaded, second_report.downloaded), (121, 81));
    assert_eq!(core.store().account_message_count(first).unwrap(), 121);
    assert_eq!(core.store().account_message_count(second).unwrap(), 81);
    for (account, inbox_total) in [(first, 120), (second, 80)] {
        let boxes = core.store().mailboxes(account).unwrap();
        assert_eq!(boxes.len(), 2);
        let inbox = boxes.iter().find(|m| m.name == "INBOX").unwrap();
        assert_eq!(core.store().mailbox_counts(inbox.id).unwrap().0, inbox_total);
    }
    while core.index_pending(100).unwrap() > 0 {}
    assert_eq!(core.store().message_counts().unwrap(), (202, 0), "everything stored is indexed once");

    // A second overlapping pass finds nothing to do and removes nothing.
    let (first_report, second_report) =
        tokio::join!(sync(&core, first, first_server), sync(&core, second, second_server));
    assert_eq!((first_report.downloaded, second_report.downloaded), (0, 0));
    assert_eq!((first_report.deleted_messages, second_report.deleted_messages), (0, 0));
    assert_eq!(core.store().message_counts().unwrap().0, 202);
}

#[tokio::test(flavor = "multi_thread")]
async fn progress_is_reported_per_batch_inbox_first_and_newest_first() {
    let addr = fake_imap::start(big_inbox(120), PASSWORD).await;
    let (_dir, core, account) = core();
    let seen: Mutex<Vec<SyncProgress>> = Mutex::new(Vec::new());
    let newest_after_first_batch: Mutex<Option<String>> = Mutex::new(None);
    let on_progress = |p: &SyncProgress| {
        let mut seen = seen.lock().unwrap();
        if seen.is_empty() {
            // Mail is usable as soon as the first batch lands: it can be indexed and found.
            while core.index_pending(100).unwrap() > 0 {}
            let top = core.search("message", 1, 0).unwrap().rows.first().map(|r| r.summary.subject.clone());
            *newest_after_first_batch.lock().unwrap() = top;
        }
        seen.push(p.clone());
    };
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    sync_account_with(&core, account, &mut session, &on_progress).await.unwrap();

    let seen = seen.into_inner().unwrap();
    assert_eq!(
        (seen[0].mailbox.as_str(), seen[0].done, seen[0].total),
        ("INBOX", 50, 121),
        "inbox first, one batch at a time"
    );
    assert!(newest_after_first_batch.into_inner().unwrap().is_some(), "searchable after the first batch");
    assert!(seen.windows(2).all(|w| w[0].done <= w[1].done), "never goes backwards");
    let last = seen.last().unwrap();
    assert_eq!((last.done, last.total), (121, 121));
    // Newest first: the first batch holds the highest UIDs.
    let inbox = core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == "INBOX").unwrap().id;
    assert_eq!(core.store().mailbox_copies(inbox).unwrap().len(), 120);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_interrupted_first_sync_resumes_without_downloading_again() {
    let state = big_inbox(120);
    state.lock().unwrap().get_mut("INBOX").unwrap().drop_after_body_fetches = Some(1);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();

    // The connection drops after the first batch of 50.
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    assert!(sync_account(&core, account, &mut session).await.is_err());
    let inbox = core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == "INBOX").unwrap().id;
    let kept: Vec<u32> = core.store().mailbox_copies(inbox).unwrap().into_iter().map(|c| c.0).collect();
    assert_eq!(kept, (71..=120).collect::<Vec<_>>(), "the newest 50 are kept");

    // The next pass downloads only what is missing and starts its progress from what is there.
    state.lock().unwrap().get_mut("INBOX").unwrap().drop_after_body_fetches = None;
    let first_progress: Mutex<Option<SyncProgress>> = Mutex::new(None);
    let on_progress = |p: &SyncProgress| {
        first_progress.lock().unwrap().get_or_insert_with(|| p.clone());
    };
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let report = sync_account_with(&core, account, &mut session, &on_progress).await.unwrap();
    assert_eq!(report.downloaded, 71, "70 remaining inbox messages and the archive");
    assert_eq!(first_progress.into_inner().unwrap().unwrap().done, 100, "50 kept plus the next batch");
}

#[tokio::test(flavor = "multi_thread")]
async fn gmail_labels_are_added_by_a_copy_and_removed_without_deleting() {
    let mut boxes = BTreeMap::new();
    for (name, attributes, uid) in
        [("INBOX", "", Some(4)), ("[Gmail]/All Mail", "\\All", Some(90)), ("Clients", "", None)]
    {
        let mut mailbox = FakeMailbox { attributes: attributes.into(), uidvalidity: 1, ..Default::default() };
        if let Some(uid) = uid {
            let msg = FakeMessage {
                flags: String::new(),
                raw: raw("g1@x", "Labelled", "Same message."),
                gmail_id: Some(1234567890123),
            };
            mailbox.messages.insert(uid, msg);
        }
        boxes.insert(name.to_string(), mailbox);
    }
    let state: Mailboxes = Arc::new(Mutex::new(boxes));
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let all = core.store().mailboxes(account).unwrap();
    let id = |name: &str| all.iter().find(|m| m.name == name).unwrap().id;
    let (inbox, clients) = (id("INBOX"), id("Clients"));
    let message = doc(&core, inbox, "Labelled");

    core.store().enqueue_add_label(inbox, message, clients, 0, 0).unwrap().unwrap();
    assert_eq!(core.store().list_mailbox(clients, 0, 10).unwrap().len(), 1, "labelled before any sync");
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected, report.downloaded), (1, 0, 0), "{report:?}");
    {
        let server = state.lock().unwrap();
        assert_eq!(server["Clients"].messages.len(), 1);
        assert!(server["INBOX"].messages.contains_key(&4), "still in the inbox");
    }
    assert_eq!(core.store().mailbox_copies(clients).unwrap().len(), 1);
    assert_eq!(core.store().mailbox_copies(inbox).unwrap().len(), 1);

    core.store().enqueue_remove_label(clients, message, 0, 0).unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (1, 0), "{report:?}");
    {
        let server = state.lock().unwrap();
        assert!(server["Clients"].messages.is_empty());
        assert_eq!((server["INBOX"].messages.len(), server["[Gmail]/All Mail"].messages.len()), (1, 1));
    }
    assert!(core.store().list_mailbox(clients, 0, 10).unwrap().is_empty());
    assert_eq!(found(&core, "labelled in:inbox"), vec!["Labelled"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn removing_a_label_checks_the_uidvalidity_of_the_mailbox_it_is_sent_from() {
    let labelled = || FakeMessage {
        flags: String::new(),
        raw: raw("g1@x", "Labelled", "Same message."),
        gmail_id: Some(1234567890123),
    };
    let mut boxes = BTreeMap::new();
    for (name, attributes, uid) in [("INBOX", "", 4), ("[Gmail]/All Mail", "\\All", 90), ("Clients", "", 3)] {
        let mut mailbox = FakeMailbox { attributes: attributes.into(), uidvalidity: 1, ..Default::default() };
        mailbox.messages.insert(uid, labelled());
        boxes.insert(name.to_string(), mailbox);
    }
    let state: Mailboxes = Arc::new(Mutex::new(boxes));
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let clients = core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == "Clients").unwrap().id;
    let message = doc(&core, clients, "Labelled");
    core.store().enqueue_remove_label(clients, message, 0, 0).unwrap();

    // The removal is sent from the copy in All Mail, which the server has
    // renumbered: its old UID now names another message.
    {
        let mut boxes = state.lock().unwrap();
        let all = boxes.get_mut("[Gmail]/All Mail").unwrap();
        all.uidvalidity = 2;
        all.messages.clear();
        all.messages.insert(190, labelled());
        let stranger =
            FakeMessage { flags: String::new(), raw: raw("g2@x", "Stranger", "Another."), gmail_id: Some(42) };
        all.messages.insert(90, stranger);
    }
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (0, 1), "{report:?}");
    assert_eq!(state.lock().unwrap()["Clients"].messages.len(), 1, "the label is still on the server");
    assert_eq!(core.store().list_mailbox(clients, 0, 10).unwrap().len(), 1, "and shown again");
}

#[tokio::test(flavor = "multi_thread")]
async fn removing_a_label_is_refused_where_folders_are_not_labels() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    let lunch = doc(&core, inbox, "Lunch");

    core.store().enqueue_remove_label(inbox, lunch, 0, 0).unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (0, 1), "{report:?}");
    assert!(state.lock().unwrap()["INBOX"].messages.contains_key(&2), "nothing was deleted");
    assert_eq!(found(&core, "lunch in:inbox"), vec!["Lunch"], "back where it was");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_mailbox_is_created_on_the_server_and_usable_at_once() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    let lunch = doc(&core, inbox, "Lunch");

    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let taxes = create_mailbox_on(&core, account, &mut session, "  Счета ").await.unwrap();
    assert!(state.lock().unwrap().contains_key("&BCEERwQ1BEIEMA-"), "created under its modified UTF-7 name");
    assert_eq!(core.store().mailbox(taxes).unwrap().name, "&BCEERwQ1BEIEMA-");

    // The server refuses a name that exists; an empty one never reaches it.
    assert!(matches!(create_mailbox_on(&core, account, &mut session, "Archive").await, Err(SyncError::Imap(_))));
    assert!(matches!(create_mailbox_on(&core, account, &mut session, "  ").await, Err(SyncError::Protocol(_))));
    session.logout().await.unwrap();

    core.store().enqueue_move(inbox, lunch, taxes, 0, 0).unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (1, 0), "{report:?}");
    assert_eq!(state.lock().unwrap()["&BCEERwQ1BEIEMA-"].messages.len(), 1);
}

/// Save a rule "subject contains `text`" with the given actions.
fn rule_on_subject(core: &Core, account: AccountId, name: &str, text: &str, actions: Vec<rimu_store::RuleAction>) {
    let draft = rimu_store::RuleDraft {
        account,
        name: name.into(),
        enabled: true,
        mode: rimu_store::MatchMode::All,
        conditions: vec![rimu_store::RuleCondition {
            field: rimu_store::RuleField::Subject,
            test: rimu_store::RuleTest::Contains,
            text: text.into(),
        }],
        actions,
    };
    core.create_rule(&draft).unwrap();
}

/// New mail seen first in another mailbox waits for the look at the Inbox.
/// The rules run on it once the Inbox is listed, however often the server
/// refused that before.
#[tokio::test(flavor = "multi_thread")]
async fn new_mail_waits_for_the_rules_until_the_inbox_is_listed() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    rule_on_subject(&core, account, "Star", "Dinner", vec![rimu_store::RuleAction::Star]);
    sync(&core, account, addr).await;
    {
        let mut boxes = state.lock().unwrap();
        let dinner = || message("", raw("6@x", "Dinner", "Pasta?"));
        boxes.get_mut("Archive").unwrap().messages.insert(9, dinner());
        let inbox = boxes.get_mut("INBOX").unwrap();
        inbox.messages.insert(3, dinner());
        inbox.refuse_search = true;
    }
    for _ in 0..2 {
        assert!(sync(&core, account, addr).await.rules.rules.is_empty(), "not seen in the Inbox yet");
    }
    state.lock().unwrap().get_mut("INBOX").unwrap().refuse_search = false;
    let report = sync(&core, account, addr).await;
    assert_eq!(report.rules.rules.iter().map(|rule| rule.acted).collect::<Vec<_>>(), [1], "{report:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&3].flags, "\\Flagged");
}

#[tokio::test(flavor = "multi_thread")]
async fn rules_run_on_new_inbox_mail_but_not_on_what_the_first_sync_finds() {
    use rimu_store::RuleAction;
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    // The account's mailboxes must exist before a rule can name one.
    let archive = core.store().upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    rule_on_subject(
        &core,
        account,
        "Invoices",
        "invoice",
        vec![RuleAction::MarkRead, RuleAction::MoveTo(Some(archive))],
    );
    rule_on_subject(&core, account, "Quiet news", "news", vec![RuleAction::DontNotify]);

    // The first sync finds an invoice in the Inbox that was there all along: left alone.
    let first = sync(&core, account, addr).await;
    assert_eq!((first.downloaded, first.rules.checked, first.rules.rules.len()), (3, 0, 0), "{first:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages.len(), 2);
    let mark = core.store().latest_message_id().unwrap();

    {
        let mut boxes = state.lock().unwrap();
        let inbox = boxes.get_mut("INBOX").unwrap();
        inbox.messages.insert(3, message("", raw("4@x", "Invoice for December", "Please pay.")));
        inbox.messages.insert(4, message("", raw("5@x", "Fresh news", "Hello again.")));
        inbox.messages.insert(5, message("", raw("6@x", "Dinner", "Pasta?")));
        // New mail outside the Inbox is not for the rules.
        boxes
            .get_mut("Archive")
            .unwrap()
            .messages
            .insert(9, message("", raw("7@x", "Filed invoice", "By the server.")));
    }
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.new_messages), (4, 4), "{report:?}");
    assert_eq!(report.rules.checked, 3);
    let ran: Vec<(&str, usize, usize)> =
        report.rules.rules.iter().map(|rule| (rule.name.as_str(), rule.matched, rule.acted)).collect();
    assert_eq!(ran, [("Invoices", 1, 1), ("Quiet news", 1, 1)]);
    // What the rule queued went to the server in the same pass.
    assert_eq!((report.actions_applied, report.actions_rejected), (2, 0), "{report:?}");
    {
        let server = state.lock().unwrap();
        assert_eq!(server["INBOX"].messages.keys().copied().collect::<Vec<_>>(), [1, 2, 4, 5]);
        assert_eq!(server["Archive"].messages[&10].flags, "\\Seen", "moved after it was marked read");
        assert_eq!(server["Archive"].messages[&9].flags, "");
    }
    assert_eq!(found(&core, "invoice in:inbox"), vec!["Invoice for November"]);
    // The notifier asks for the Inbox mail stored since its mark: the archived and the quiet one are not in it.
    let notify: Vec<String> =
        core.store().inbox_messages_after(account, mark, 10).unwrap().into_iter().map(|(m, _)| m.subject).collect();
    assert_eq!(notify, ["Dinner"]);

    // Nothing is waiting: the next pass leaves everything as it is.
    assert_eq!(sync(&core, account, addr).await, SyncReport { mailboxes: 3, ..Default::default() });
}

#[tokio::test(flavor = "multi_thread")]
async fn mail_left_waiting_for_the_rules_is_handled_by_the_next_inbox_sync() {
    use rimu_store::{Arrival, Location, RuleAction};
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    rule_on_subject(&core, account, "Star news", "news", vec![RuleAction::Star]);

    // As if the app had quit right after storing the new message: it is in
    // the store and marked, and the rules have not run.
    let body = raw("4@x", "Fresh news", "Hello again.");
    state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(3, message("", body.clone()));
    let location = Location { mailbox: inbox, uid: 3, flags: Flags::default(), modseq: None };
    core.ingest_as(&location, &body, Arrival::New).unwrap();

    let report = sync(&core, account, addr).await;
    assert_eq!(report.downloaded, 0, "{report:?}");
    assert_eq!((report.rules.checked, report.rules.rules[0].acted), (1, 1), "{report:?}");
    assert_eq!(report.actions_applied, 1);
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&3].flags, "\\Flagged");
}

#[tokio::test(flavor = "multi_thread")]
async fn rules_run_on_mail_the_inbox_watch_brings_in() {
    use rimu_store::RuleAction;
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    rule_on_subject(&core, account, "Read pushes", "pushed", vec![RuleAction::MarkRead]);
    let stream = TcpStream::connect(addr).await.unwrap();
    let session = login(stream, "me@example.com", PASSWORD).await.unwrap();

    let (reports, mut seen) = tokio::sync::mpsc::unbounded_channel();
    let stop = tokio::sync::Notify::new();
    let refresh = tokio::sync::Notify::new();
    let watch = watch_mailbox(
        &core,
        account,
        "INBOX",
        session,
        |report| reports.send(report.clone()).unwrap(),
        &refresh,
        &stop,
    );
    let driver = async {
        let first = seen.recv().await.unwrap();
        assert_eq!((first.downloaded, first.rules.checked), (2, 0), "the first sync is not new mail");
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(3, message("", raw("9@x", "Pushed", "Hi.")));
        refresh.notify_one();
        let pushed = seen.recv().await.unwrap();
        assert_eq!((pushed.downloaded, pushed.rules.checked, pushed.rules.applied()), (1, 1, 1), "{pushed:?}");
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        stop.notify_one();
    };
    let (session, ()) = tokio::time::timeout(std::time::Duration::from_secs(10), async { tokio::join!(watch, driver) })
        .await
        .expect("watch did not finish in time");
    session.unwrap().logout().await.unwrap();
    let inbox = core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == "INBOX").unwrap().id;
    let pushed = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Pushed").unwrap();
    assert_eq!(pushed.flags, Flags::SEEN, "read locally at once");
    // The watch only downloads; the queued change goes up with the next round or delivery pass.
    assert_eq!(core.store().due_actions(account, i64::MAX).unwrap().len(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn gmail_mail_downloaded_from_all_mail_first_still_gets_its_rules_in_the_inbox() {
    use rimu_store::RuleAction;
    let mut boxes = BTreeMap::new();
    for (name, attributes) in [("INBOX", ""), ("[Gmail]/All Mail", "\\All")] {
        let mut mailbox = FakeMailbox { attributes: attributes.into(), uidvalidity: 1, ..Default::default() };
        let old = FakeMessage { flags: String::new(), raw: raw("g1@x", "Old", "There before."), gmail_id: Some(1) };
        mailbox.messages.insert(1, old);
        boxes.insert(name.to_string(), mailbox);
    }
    let state: Mailboxes = Arc::new(Mutex::new(boxes));
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    rule_on_subject(&core, account, "Star", "raced", vec![RuleAction::Star]);

    // A message arrives after a pass looked at the Inbox but before it
    // reached All Mail: only All Mail shows it to that pass.
    let raced = FakeMessage { flags: String::new(), raw: raw("g2@x", "Raced", "New."), gmail_id: Some(2) };
    let filed = FakeMessage {
        flags: String::new(),
        raw: raw("g3@x", "Raced past", "Archived by a filter."),
        gmail_id: Some(3),
    };
    {
        let mut server = state.lock().unwrap();
        let all = server.get_mut("[Gmail]/All Mail").unwrap();
        all.messages.insert(2, raced.clone());
        all.messages.insert(3, filed.clone());
    }
    let report = sync(&core, account, addr).await;
    assert_eq!((report.new_messages, report.rules.checked), (2, 0), "{report:?}");

    // The next pass finds the first one's Inbox copy and runs the rules on it once.
    state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(2, raced);
    let report = sync(&core, account, addr).await;
    assert_eq!((report.linked, report.rules.checked, report.rules.applied()), (1, 1, 1), "{report:?}");

    // The other one was not in the Inbox when that pass looked. Moved there
    // by the user later, it is not new mail any more.
    state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(3, filed);
    let report = sync(&core, account, addr).await;
    assert_eq!((report.linked, report.rules.checked), (1, 0), "{report:?}");
}

/// [`server_state`] with a folder "Projects" holding a message of its own
/// (UID 1) and a copy of the archive's message (UID 2).
fn server_with_projects() -> Mailboxes {
    let state = server_state();
    {
        let mut boxes = state.lock().unwrap();
        let mut projects = FakeMailbox { attributes: "\\HasNoChildren".into(), uidvalidity: 1, ..Default::default() };
        projects.messages.insert(1, message("", raw("p1@x", "Kickoff notes", "Project kickoff.")));
        let filed = boxes["Archive"].messages[&7].clone();
        projects.messages.insert(2, filed);
        boxes.insert("Projects".to_string(), projects);
    }
    state
}

/// The id of an account's mailbox with the given name, if the store has it.
fn mailbox_named(core: &Core, account: AccountId, name: &str) -> Option<MailboxId> {
    core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == name).map(|m| m.id)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_deleted_on_the_server_is_retired_with_its_copies() {
    let state = server_with_projects();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    assert!(mailbox_named(&core, account, "Projects").is_some());
    assert_eq!(found(&core, "kickoff"), vec!["Kickoff notes"]);

    state.lock().unwrap().remove("Projects");
    let report = sync(&core, account, addr).await;
    assert_eq!(
        report,
        SyncReport { mailboxes: 3, mailboxes_retired: 1, deleted_messages: 1, ..Default::default() },
        "only the message no other mailbox holds is deleted"
    );
    assert_eq!(mailbox_named(&core, account, "Projects"), None);
    assert!(found(&core, "kickoff").is_empty(), "search no longer finds it");
    assert_eq!(found(&core, "\"old invoice\""), vec!["Old invoice"], "still in the archive");
    assert_eq!(core.store().recount_counts().unwrap(), 0, "the sidebar counts follow");

    // Nothing more to do on the next pass.
    assert_eq!(sync(&core, account, addr).await, SyncReport { mailboxes: 3, ..Default::default() });
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_with_queued_work_is_kept_until_the_work_is_done() {
    let state = server_with_projects();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    // A move into Projects inside its undo window (a placeholder there) and
    // a flag change on a copy in Projects, neither sent yet.
    let far_future = i64::MAX / 4;
    let lunch = doc(&core, inbox, "Lunch");
    let moved = core.store().enqueue_move(inbox, lunch, projects, far_future, 0).unwrap();
    let kickoff = doc(&core, projects, "Kickoff notes");
    let read = core
        .store()
        .enqueue_set_flags(projects, kickoff, Flags::SEEN, Flags::default(), far_future, 0)
        .unwrap()
        .unwrap();

    state.lock().unwrap().remove("Projects");
    let report = sync(&core, account, addr).await;
    assert_eq!((report.mailboxes_retired, report.deleted_messages), (0, 0), "{report:?}");
    assert_eq!(mailbox_named(&core, account, "Projects"), Some(projects));

    core.store().undo_action(moved).unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!(report.mailboxes_retired, 0, "the flag change still waits: {report:?}");

    core.store().undo_action(read).unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.mailboxes_retired, report.deleted_messages), (1, 1), "{report:?}");
    assert_eq!(mailbox_named(&core, account, "Projects"), None);
    assert_eq!(found(&core, "lunch in:inbox"), vec!["Lunch"], "the undone move left it in the inbox");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_created_while_a_sync_lists_mailboxes_is_kept() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;

    // The pass takes the server's list of names, then the folder is created
    // over another connection before the pass looks at the answer.
    let pause = Arc::new(tokio::sync::Barrier::new(2));
    state.lock().unwrap().get_mut("INBOX").unwrap().list_pause = Some(pause.clone());
    let core = Arc::new(core);
    let syncing = {
        let core = core.clone();
        tokio::spawn(async move { sync(&core, account, addr).await })
    };
    pause.wait().await;
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let created = create_mailbox_on(&core, account, &mut session, "Receipts").await.unwrap();
    session.logout().await.unwrap();
    state.lock().unwrap().get_mut("INBOX").unwrap().list_pause = None;
    pause.wait().await;
    let report = syncing.await.unwrap();

    assert_eq!(report.mailboxes_retired, 0, "{report:?}");
    assert_eq!(mailbox_named(&core, account, "Receipts"), Some(created));
    assert_eq!(sync(&core, account, addr).await.mailboxes, 4, "the next pass lists and syncs it");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_listing_that_fails_or_has_no_inbox_retires_nothing() {
    let state = server_with_projects();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let names = |core: &Core| core.store().mailboxes(account).unwrap().into_iter().map(|m| m.name).collect::<Vec<_>>();
    let before = names(&core);

    // Refused, then cut off right after the line naming INBOX (async-imap
    // alone would take the lines so far as the whole answer, without
    // Projects and Trash).
    for (refuse, drop) in [(true, false), (false, true)] {
        {
            let mut boxes = state.lock().unwrap();
            let inbox = boxes.get_mut("INBOX").unwrap();
            (inbox.refuse_list, inbox.drop_list) = (refuse, drop);
        }
        let stream = TcpStream::connect(addr).await.unwrap();
        let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
        let result = sync_account(&core, account, &mut session).await;
        assert!(
            matches!(result, Err(SyncError::Imap(_) | SyncError::Io(_))),
            "refused {refuse}, dropped {drop}: {result:?}"
        );
        assert_eq!(names(&core), before, "refused {refuse}, dropped {drop}");
    }
    {
        let mut boxes = state.lock().unwrap();
        let inbox = boxes.get_mut("INBOX").unwrap();
        (inbox.refuse_list, inbox.drop_list) = (false, false);
    }

    // A listing without the Inbox is not the whole account (RFC 3501 says
    // every account has one): the pass syncs what it lists, deletes nothing.
    state.lock().unwrap().remove("Projects");
    let inbox = state.lock().unwrap().remove("INBOX").unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.mailboxes, report.mailboxes_retired, report.deleted_messages), (2, 0, 0), "{report:?}");
    assert_eq!(names(&core), before);

    state.lock().unwrap().insert("INBOX".to_string(), inbox);
    assert_eq!(sync(&core, account, addr).await.mailboxes_retired, 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_renamed_on_the_server_keeps_its_mail_under_the_new_name() {
    let state = server_with_projects();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let kickoff = doc(&core, mailbox_named(&core, account, "Projects").unwrap(), "Kickoff notes");

    {
        let mut boxes = state.lock().unwrap();
        let mut renamed = boxes.remove("Projects").unwrap();
        renamed.uidvalidity = 2;
        boxes.insert("Projects 2026".to_string(), renamed);
    }
    let report = sync(&core, account, addr).await;
    // Not Gmail: the bodies come down again, but they are the messages
    // already stored (same bytes), so nothing is new and nothing is deleted.
    assert_eq!(
        (report.mailboxes_retired, report.downloaded, report.new_messages, report.deleted_messages),
        (1, 2, 0, 0),
        "{report:?}"
    );
    assert_eq!(mailbox_named(&core, account, "Projects"), None);
    let renamed = mailbox_named(&core, account, "Projects 2026").unwrap();
    assert_eq!(doc(&core, renamed, "Kickoff notes"), kickoff, "the same stored message");
    assert_eq!(found(&core, "kickoff"), vec!["Kickoff notes"]);
    assert_eq!(core.store().recount_counts().unwrap(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_rule_whose_folder_was_deleted_on_the_server_is_skipped_and_kept() {
    use rimu_store::RuleAction;
    let state = server_with_projects();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    rule_on_subject(&core, account, "File projects", "project", vec![RuleAction::MoveTo(Some(projects))]);

    {
        let mut boxes = state.lock().unwrap();
        boxes.remove("Projects");
        let inbox = boxes.get_mut("INBOX").unwrap();
        inbox.messages.insert(3, message("", raw("p2@x", "Project update", "Status.")));
    }
    let report = sync(&core, account, addr).await;
    assert_eq!(report.mailboxes_retired, 1, "{report:?}");
    let ran: Vec<(&str, usize, usize, Option<rimu_core::RuleSkip>)> =
        report.rules.rules.iter().map(|rule| (rule.name.as_str(), rule.matched, rule.acted, rule.skipped)).collect();
    assert_eq!(ran, [("File projects", 1, 0, Some(rimu_core::RuleSkip::MailboxMissing))]);
    assert_eq!((report.actions_applied, report.actions_rejected), (0, 0), "nothing was sent to a folder that is gone");
    assert_eq!(found(&core, "update in:inbox"), vec!["Project update"]);
    let rules = core.store().rules(Some(account)).unwrap();
    assert_eq!(rules.len(), 1, "the rule stays for the user to fix");
    assert_eq!(rules[0].actions, [RuleAction::MoveTo(None)], "its folder is cleared, not pointed elsewhere");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_role_mailbox_is_retired_only_when_another_one_has_its_role() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (_, archive, trash) = boxes(&core, account);

    // Trash missing from a listing with no other Trash: kept, the app needs one.
    let gone_trash = state.lock().unwrap().remove("Trash").unwrap();
    let report = sync(&core, account, addr).await;
    assert_eq!((report.mailboxes, report.mailboxes_retired), (2, 0), "{report:?}");
    assert_eq!(mailbox_named(&core, account, "Trash"), Some(trash));

    // The server now calls it "Bin": the old one is retired.
    state.lock().unwrap().insert("Bin".to_string(), gone_trash);
    let report = sync(&core, account, addr).await;
    assert_eq!(report.mailboxes_retired, 1, "{report:?}");
    let trashes: Vec<String> = core
        .store()
        .mailboxes(account)
        .unwrap()
        .into_iter()
        .filter(|m| m.role == Some(MailboxRole::Trash))
        .map(|m| m.name)
        .collect();
    assert_eq!(trashes, ["Bin"]);

    // The archive found by name follows the same rule.
    let filed = state.lock().unwrap().remove("Archive").unwrap();
    assert_eq!(sync(&core, account, addr).await.mailboxes_retired, 0);
    assert_eq!(mailbox_named(&core, account, "Archive"), Some(archive));
    let mut renamed = filed;
    renamed.attributes = "\\HasNoChildren".into();
    state.lock().unwrap().insert("Archives".to_string(), renamed);
    let report = sync(&core, account, addr).await;
    assert_eq!((report.mailboxes_retired, report.deleted_messages), (1, 0), "{report:?}");
    assert_eq!(found(&core, "\"old invoice\""), vec!["Old invoice"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn gmail_a_deleted_or_renamed_label_drops_only_its_copies() {
    // One message in the Inbox, All Mail and two labels; Gmail's All Mail
    // then shows up under its German name after a language change.
    let mut boxes = BTreeMap::new();
    for (name, attributes, uid) in
        [("INBOX", "", 4), ("[Gmail]/All Mail", "\\All", 90), ("Clients", "", 3), ("Old", "", 8)]
    {
        let mut mailbox = FakeMailbox { attributes: attributes.into(), uidvalidity: 1, ..Default::default() };
        let msg =
            FakeMessage { flags: String::new(), raw: raw("g1@x", "Labelled", "Same message."), gmail_id: Some(77) };
        mailbox.messages.insert(uid, msg);
        boxes.insert(name.to_string(), mailbox);
    }
    let state: Mailboxes = Arc::new(Mutex::new(boxes));
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let message = doc(&core, mailbox_named(&core, account, "INBOX").unwrap(), "Labelled");

    {
        let mut server = state.lock().unwrap();
        server.remove("Old");
        let clients = server.remove("Clients").unwrap();
        server.insert("Customers".to_string(), clients);
        let all = server.remove("[Gmail]/All Mail").unwrap();
        server.insert("[Gmail]/Alle Nachrichten".to_string(), all);
    }
    let report = sync(&core, account, addr).await;
    assert_eq!(
        (report.mailboxes_retired, report.downloaded, report.linked, report.deleted_messages),
        (3, 0, 2, 0),
        "{report:?}"
    );
    let names: Vec<String> = core.store().mailboxes(account).unwrap().into_iter().map(|m| m.name).collect();
    assert_eq!(names, ["Customers", "INBOX", "[Gmail]/Alle Nachrichten"]);
    let customers = mailbox_named(&core, account, "Customers").unwrap();
    assert_eq!(doc(&core, customers, "Labelled"), message, "linked to the stored message, not downloaded");
    assert_eq!(found(&core, "labelled in:all"), vec!["Labelled"]);
}

/// The UIDNEXT of the sync cursor stored for an account's mailbox.
fn stored_uidnext(core: &Core, account: AccountId, name: &str) -> Option<u32> {
    core.store().mailbox(mailbox_named(core, account, name).unwrap()).unwrap().uidnext
}

/// The UIDs of the copies stored for an account's mailbox, sorted.
fn stored_uids(core: &Core, account: AccountId, name: &str) -> Vec<u32> {
    let mut uids: Vec<u32> = core
        .store()
        .mailbox_copies(mailbox_named(core, account, name).unwrap())
        .unwrap()
        .into_iter()
        .map(|(uid, _)| uid)
        .collect();
    uids.sort_unstable();
    uids
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_uid_search_removes_no_copy_keeps_the_cursor_and_the_pass_goes_on() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    assert_eq!((stored_uids(&core, account, "INBOX"), stored_uidnext(&core, account, "INBOX")), (vec![1, 2], Some(3)));

    // Message 1 is gone and a new one came, but the server refuses to list
    // the inbox: async-imap alone reads the NO as an empty mailbox.
    {
        let mut boxes = state.lock().unwrap();
        let inbox = boxes.get_mut("INBOX").unwrap();
        inbox.messages.remove(&1);
        inbox.messages.insert(3, message("", raw_new()));
        inbox.refuse_search = true;
        boxes.get_mut("Archive").unwrap().messages.insert(8, message("", raw("8@x", "Filed", "Filed away.")));
    }
    let report = sync(&core, account, addr).await;
    assert_eq!((report.removed_copies, report.downloaded), (0, 1), "only the archive's new mail: {report:?}");
    assert_eq!(stored_uids(&core, account, "INBOX"), [1, 2], "nothing removed");
    assert_eq!(stored_uidnext(&core, account, "INBOX"), Some(3), "cursor kept");

    state.lock().unwrap().get_mut("INBOX").unwrap().refuse_search = false;
    let report = sync(&core, account, addr).await;
    assert_eq!((report.removed_copies, report.downloaded), (1, 1), "{report:?}");
    assert_eq!((stored_uids(&core, account, "INBOX"), stored_uidnext(&core, account, "INBOX")), (vec![2, 3], Some(4)));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_body_fetch_keeps_the_cursor_and_the_next_pass_downloads_the_mail() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;

    {
        let mut boxes = state.lock().unwrap();
        let inbox = boxes.get_mut("INBOX").unwrap();
        inbox.messages.insert(3, message("", raw_new()));
        inbox.refuse_body_fetch = true;
        boxes.get_mut("Archive").unwrap().messages.insert(8, message("", raw("8@x", "Filed", "Filed away.")));
    }
    // The connection is still fine after the NO: the pass goes on.
    let report = sync(&core, account, addr).await;
    assert_eq!(report.downloaded, 1, "only the archive's new mail: {report:?}");
    assert_eq!(stored_uids(&core, account, "INBOX"), [1, 2]);
    assert_eq!(stored_uidnext(&core, account, "INBOX"), Some(3), "cursor kept");

    state.lock().unwrap().get_mut("INBOX").unwrap().refuse_body_fetch = false;
    let report = sync(&core, account, addr).await;
    assert_eq!(report.downloaded, 1, "{report:?}");
    assert_eq!(
        (stored_uids(&core, account, "INBOX"), stored_uidnext(&core, account, "INBOX")),
        (vec![1, 2, 3], Some(4))
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_connection_lost_during_a_body_fetch_keeps_the_cursor() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;

    {
        let mut boxes = state.lock().unwrap();
        let inbox = boxes.get_mut("INBOX").unwrap();
        inbox.messages.insert(3, message("", raw("3@x", "Third", "Three.")));
        inbox.messages.insert(4, message("", raw("4@x", "Fourth", "Four.")));
        inbox.drop_during_body_fetch = true;
    }
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let result = sync_account(&core, account, &mut session).await;
    assert!(matches!(result, Err(SyncError::Imap(_) | SyncError::Io(_))), "{result:?}");
    assert_eq!(stored_uidnext(&core, account, "INBOX"), Some(3), "cursor kept");

    state.lock().unwrap().get_mut("INBOX").unwrap().drop_during_body_fetch = false;
    sync(&core, account, addr).await;
    assert_eq!(
        (stored_uids(&core, account, "INBOX"), stored_uidnext(&core, account, "INBOX")),
        (vec![1, 2, 3, 4], Some(5))
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn a_draft_tombstone_survives_a_refused_search_and_goes_after_a_successful_one() {
    let state = server_with_drafts();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let id = core.store().save_draft(None, &plain_draft(account, "first version"), 100).unwrap();
    assert_eq!(sync(&core, account, addr).await.drafts_uploaded, 1);

    core.store().delete_draft(id).unwrap();
    state.lock().unwrap().get_mut("Drafts").unwrap().refuse_search = true;
    let report = sync(&core, account, addr).await;
    assert_eq!(report.drafts_removed, 0, "{report:?}");
    assert_eq!(server_drafts(&state).len(), 1, "the copy is still on the server");
    assert_eq!(core.store().draft_tombstones(account).unwrap().len(), 1, "so the tombstone stays");

    state.lock().unwrap().get_mut("Drafts").unwrap().refuse_search = false;
    let report = sync(&core, account, addr).await;
    assert_eq!(report.drafts_removed, 1, "{report:?}");
    assert!(server_drafts(&state).is_empty());
    assert!(core.store().draft_tombstones(account).unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_sent_copy_refused_before_or_after_the_message_waits_and_the_pass_goes_on() {
    for refusal in [AppendRefusal::BeforeContinuation, AppendRefusal::AfterBody] {
        let state = server_state();
        state
            .lock()
            .unwrap()
            .insert("Sent".into(), FakeMailbox { attributes: "\\Sent".into(), uidvalidity: 1, ..Default::default() });
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let raw = raw("sent-1@x", "Quarterly numbers", "Attached.");
        sent_and_waiting_for_its_copy(&core, account, &raw);

        {
            let mut boxes = state.lock().unwrap();
            boxes.get_mut("INBOX").unwrap().messages.insert(3, message("", raw_new()));
            boxes.get_mut("Sent").unwrap().refuse_append = Some(refusal);
        }
        let report = sync(&core, account, addr).await;
        assert_eq!((report.sent_copies, report.downloaded), (0, 1), "{refusal:?}: {report:?}");
        assert_eq!(core.store().outbox(account).unwrap().len(), 1, "{refusal:?}: still waiting for its copy");
        assert!(state.lock().unwrap()["Sent"].messages.is_empty(), "{refusal:?}");

        state.lock().unwrap().get_mut("Sent").unwrap().refuse_append = None;
        let report = sync(&core, account, addr).await;
        assert_eq!(report.sent_copies, 1, "{refusal:?}: {report:?}");
        assert!(core.store().outbox(account).unwrap().is_empty(), "{refusal:?}");
    }
}

/// Ways the server can refuse to take a draft.
#[derive(Debug, Clone, Copy)]
enum DraftsRefusal {
    /// SELECT of the Drafts mailbox is answered NO.
    Select,
    /// APPEND is answered NO in place of the continuation request.
    AppendAtOnce,
    /// APPEND is answered NO after the message was sent.
    AppendAfterBody,
}

#[tokio::test(flavor = "multi_thread")]
async fn a_draft_the_server_refuses_stays_marked_for_upload_and_the_pass_goes_on() {
    for refusal in [DraftsRefusal::Select, DraftsRefusal::AppendAtOnce, DraftsRefusal::AppendAfterBody] {
        let state = server_with_drafts();
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        core.store().save_draft(None, &plain_draft(account, "first version"), 100).unwrap();

        let set = |on: bool| {
            let mut boxes = state.lock().unwrap();
            let drafts = boxes.get_mut("Drafts").unwrap();
            match refusal {
                DraftsRefusal::Select => drafts.refuse_select = on,
                DraftsRefusal::AppendAtOnce => {
                    drafts.refuse_append = on.then_some(AppendRefusal::BeforeContinuation);
                }
                DraftsRefusal::AppendAfterBody => drafts.refuse_append = on.then_some(AppendRefusal::AfterBody),
            }
        };
        set(true);
        state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(3, message("", raw_new()));
        let report = sync(&core, account, addr).await;
        assert_eq!((report.drafts_uploaded, report.downloaded), (0, 1), "{refusal:?}: {report:?}");
        assert_eq!(core.store().drafts_to_upload(account).unwrap().len(), 1, "{refusal:?}: still to upload");
        assert!(server_drafts(&state).is_empty(), "{refusal:?}");

        set(false);
        assert_eq!(sync(&core, account, addr).await.drafts_uploaded, 1, "{refusal:?}");
        assert_eq!(server_drafts(&state).len(), 1, "{refusal:?}");
        assert!(core.store().drafts_to_upload(account).unwrap().is_empty(), "{refusal:?}");
    }
}

/// Sync the inbox once over a connection of its own, as the live inbox
/// watch does next to a full pass. Returns the watch's report.
async fn watch_once(core: &Core, account: AccountId, addr: std::net::SocketAddr) -> SyncReport {
    let stream = TcpStream::connect(addr).await.unwrap();
    let session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let (refresh, stop) = (tokio::sync::Notify::new(), tokio::sync::Notify::new());
    // Asked to stop before it starts: it syncs once and ends.
    stop.notify_one();
    let mut last = None;
    let session = watch_mailbox(core, account, "INBOX", session, |report| last = Some(report.clone()), &refresh, &stop)
        .await
        .unwrap();
    let mut session = session;
    session.logout().await.unwrap();
    last.unwrap()
}

/// Connect, log in and run one sync pass, returning its result.
async fn sync_result(core: &Core, account: AccountId, addr: std::net::SocketAddr) -> Result<SyncReport, SyncError> {
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let report = sync_account(core, account, &mut session).await;
    let _ = session.logout().await;
    report
}

/// Connect, log in and send the due queued actions once, returning the result.
async fn flush_result(
    core: &Core,
    account: AccountId,
    addr: std::net::SocketAddr,
) -> Result<rimu_sync::FlushReport, SyncError> {
    let stream = TcpStream::connect(addr).await.unwrap();
    let mut session = login(stream, "me@example.com", PASSWORD).await.unwrap();
    let flushed = flush_actions(core, account, &mut session, i64::MAX / 2).await;
    let _ = session.logout().await;
    flushed
}

#[tokio::test(flavor = "multi_thread")]
async fn an_action_read_before_another_pass_renumbered_its_mailbox_is_not_sent() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    let invoice = doc(&core, inbox, "Invoice for November");
    core.store().enqueue_set_flags(inbox, invoice, Flags::SEEN, Flags::default(), 0, 0).unwrap();

    // The flush has read the action and is selecting the inbox ...
    let pause = Arc::new(tokio::sync::Barrier::new(2));
    state.lock().unwrap().get_mut("INBOX").unwrap().select_pause = Some(pause.clone());
    let core = Arc::new(core);
    let flushing = {
        let core = core.clone();
        tokio::spawn(async move { flush_result(&core, account, addr).await })
    };
    pause.wait().await;
    // ... when the server renumbers it and the live inbox sync, on its own
    // connection, resets it and stores the new UIDVALIDITY.
    renumber_inbox(&state, 2);
    state.lock().unwrap().get_mut("INBOX").unwrap().select_pause = None;
    watch_once(&core, account, addr).await;
    assert_eq!(core.store().mailbox(inbox).unwrap().uidvalidity, Some(2));
    pause.wait().await;

    let flushed = flushing.await.unwrap().unwrap();
    assert_eq!(flushed.applied, 0, "{flushed:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&1].flags, "", "UID 1 of the new numbering is untouched");
    assert!(core.store().due_actions(account, i64::MAX / 2).unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pass_whose_mailbox_another_pass_renumbered_meanwhile_stores_no_copy_or_cursor() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);

    // A full pass takes the server's answer for new mail under UIDVALIDITY 1 ...
    let pause = Arc::new(tokio::sync::Barrier::new(2));
    {
        let mut server = state.lock().unwrap();
        let mailbox = server.get_mut("INBOX").unwrap();
        mailbox.messages.insert(3, message("", raw("late@x", "Late arrival", "New.")));
        mailbox.body_fetch_pause = Some(pause.clone());
    }
    let core = Arc::new(core);
    let syncing = {
        let core = core.clone();
        tokio::spawn(async move { sync_result(&core, account, addr).await })
    };
    pause.wait().await;
    // ... and before it stores it, the server renumbers the inbox and the
    // live inbox sync downloads it again under UIDVALIDITY 2.
    renumber_inbox(&state, 3);
    state.lock().unwrap().get_mut("INBOX").unwrap().body_fetch_pause = None;
    watch_once(&core, account, addr).await;
    pause.wait().await;
    syncing.await.unwrap().unwrap();

    let mut subjects = subjects_in(&core, inbox);
    subjects.sort();
    assert_eq!(subjects, ["Other 1", "Other 2", "Other 3"], "UID 3 keeps the message it names now");
    let stored = core.store().mailbox(inbox).unwrap();
    assert_eq!((stored.uidvalidity, stored.uidnext), (Some(2), Some(4)), "the cursor of the new numbering stays");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_older_unfinished_first_download_whose_copies_check_out_is_kept_and_its_held_actions_go_out() {
    let state = big_inbox(120);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let inbox = mailbox_named(&core, account, "INBOX").unwrap();
    let archive = mailbox_named(&core, account, "Archive").unwrap();
    // As an earlier version left an unfinished first download: copies, but no UIDVALIDITY.
    core.store().set_sync_cursor(inbox, SyncCursor::default()).unwrap();
    let newest = doc(&core, inbox, "Message 120");
    core.store().enqueue_set_flags(inbox, newest, Flags::SEEN, Flags::default(), 0, 0).unwrap();
    // A moved copy has left the inbox locally; its UID is checked all the same.
    let moved = doc(&core, inbox, "Message 119");
    core.store().enqueue_move(inbox, moved, archive, i64::MAX / 4, 0).unwrap();

    // Every stored UID still names the stored message: taken as of the
    // server's UIDVALIDITY, without downloading anything again.
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.removed_copies), (0, 0), "{report:?}");
    assert_eq!(core.store().mailbox(inbox).unwrap().uidvalidity, Some(1));
    let flushed = flush(&core, account, addr).await;
    assert_eq!((flushed.applied, flushed.rejected), (2, 0), "{flushed:?}");
    let server = state.lock().unwrap();
    assert_eq!(server["INBOX"].messages[&120].flags, "\\Seen");
    assert!(!server["INBOX"].messages.contains_key(&119));
}

#[tokio::test(flavor = "multi_thread")]
async fn an_older_unfinished_first_download_whose_uids_now_name_other_messages_is_downloaded_again() {
    let state = big_inbox(120);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let inbox = mailbox_named(&core, account, "INBOX").unwrap();
    core.store().set_sync_cursor(inbox, SyncCursor::default()).unwrap();
    let newest = doc(&core, inbox, "Message 120");
    core.store().enqueue_set_flags(inbox, newest, Flags::SEEN, Flags::default(), 0, 0).unwrap();

    // Renumbered with more messages: every stored UID is still given out,
    // with messages of the same size, but they are other messages.
    renumber_inbox(&state, 121);
    let report = sync(&core, account, addr).await;
    assert_eq!((report.actions_applied, report.actions_rejected), (0, 0), "{report:?}");
    assert!(core.store().due_actions(account, i64::MAX / 2).unwrap().is_empty(), "rolled back with the old copies");
    assert!(state.lock().unwrap()["INBOX"].messages.values().all(|m| m.flags.is_empty()), "nothing was sent");
    let subjects = subjects_in(&core, inbox);
    assert_eq!(subjects.len(), 121);
    assert!(subjects.iter().all(|s| s.starts_with("Other ")), "{subjects:?}");
    assert_eq!(core.store().mailbox(inbox).unwrap().uidvalidity, Some(2));
}

/// Remove an account and add another one with mailboxes of the same names
/// in the same order. Account ids (migration 0036) and mailbox ids
/// (migration 0035) are never given out again, so both get new ids.
///
/// Inputs: the core and the account to replace. Returns the new account.
fn replace_account(core: &Core, account: AccountId) -> AccountId {
    let before: Vec<(String, MailboxId)> =
        core.store().mailboxes(account).unwrap().into_iter().map(|m| (m.name, m.id)).collect();
    let mut by_id = before.clone();
    by_id.sort_by_key(|(_, id)| *id);
    let highest = by_id.last().map(|(_, id)| *id).unwrap();
    core.remove_account(account).unwrap();
    let newer = core.store().add_account("other@example.com", "Other").unwrap();
    assert!(newer > account, "the removed account's id is not given out again");
    for (name, _) in by_id {
        let id = core.store().upsert_mailbox(newer, &name, None).unwrap();
        assert!(id > highest, "{name} gets a new id");
    }
    newer
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pass_that_outlives_its_accounts_removal_stores_nothing_in_an_account_added_after_it() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;

    let pause = Arc::new(tokio::sync::Barrier::new(2));
    {
        let mut server = state.lock().unwrap();
        let mailbox = server.get_mut("INBOX").unwrap();
        mailbox.messages.insert(3, message("", raw("late@x", "Late arrival", "New.")));
        mailbox.body_fetch_pause = Some(pause.clone());
    }
    let core = Arc::new(core);
    let syncing = {
        let core = core.clone();
        tokio::spawn(async move { sync_result(&core, account, addr).await })
    };
    pause.wait().await;
    let newer = replace_account(&core, account);
    state.lock().unwrap().get_mut("INBOX").unwrap().body_fetch_pause = None;
    pause.wait().await;

    let result = syncing.await.unwrap();
    assert!(
        matches!(result, Err(SyncError::Core(rimu_core::CoreError::Store(rimu_store::StoreError::NotFound(_))))),
        "{result:?}"
    );
    for mailbox in core.store().mailboxes(newer).unwrap() {
        assert!(core.store().mailbox_copies(mailbox.id).unwrap().is_empty(), "{}", mailbox.name);
        assert_eq!((mailbox.uidvalidity, mailbox.uidnext), (None, None), "{}", mailbox.name);
    }
    assert_eq!(core.store().account_message_count(newer).unwrap(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn queued_actions_of_a_removed_account_are_not_sent_once_another_account_is_added() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    let invoice = doc(&core, inbox, "Invoice for November");
    core.store().enqueue_set_flags(inbox, invoice, Flags::SEEN, Flags::default(), 0, 0).unwrap();

    let pause = Arc::new(tokio::sync::Barrier::new(2));
    state.lock().unwrap().get_mut("INBOX").unwrap().select_pause = Some(pause.clone());
    let core = Arc::new(core);
    let flushing = {
        let core = core.clone();
        tokio::spawn(async move { flush_result(&core, account, addr).await })
    };
    pause.wait().await;
    replace_account(&core, account);
    state.lock().unwrap().get_mut("INBOX").unwrap().select_pause = None;
    pause.wait().await;

    let result = flushing.await.unwrap();
    assert!(result.is_err(), "{result:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&1].flags, "", "nothing was sent");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_flag_change_the_server_refuses_is_rolled_back_not_applied() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    let invoice = doc(&core, inbox, "Invoice for November");
    core.store().enqueue_set_flags(inbox, invoice, Flags::SEEN, Flags::default(), 0, 0).unwrap();
    assert!(!found(&core, "is:unread").contains(&"Invoice for November".to_string()), "read locally at once");

    state.lock().unwrap().get_mut("INBOX").unwrap().refuse_store = true;
    let flushed = flush(&core, account, addr).await;
    assert_eq!((flushed.applied, flushed.rejected), (0, 1), "{flushed:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&1].flags, "");
    assert!(core.store().due_actions(account, i64::MAX / 2).unwrap().is_empty());
    assert!(found(&core, "is:unread").contains(&"Invoice for November".to_string()), "rolled back");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_connection_lost_during_select_leaves_the_action_queued() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let (inbox, _, _) = boxes(&core, account);
    let invoice = doc(&core, inbox, "Invoice for November");
    core.store().enqueue_set_flags(inbox, invoice, Flags::SEEN, Flags::default(), 0, 0).unwrap();

    // SELECT reads as an answer without UIDVALIDITY: not a renumbering.
    state.lock().unwrap().get_mut("INBOX").unwrap().drop_during_select = true;
    let result = flush_result(&core, account, addr).await;
    assert!(result.is_err(), "{result:?}");
    assert!(core.store().pending_uids(inbox).unwrap().contains(&1), "still queued");
    assert!(!found(&core, "is:unread").contains(&"Invoice for November".to_string()), "still read locally");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&1].flags, "");

    state.lock().unwrap().get_mut("INBOX").unwrap().drop_during_select = false;
    let flushed = flush(&core, account, addr).await;
    assert_eq!((flushed.applied, flushed.rejected), (1, 0), "{flushed:?}");
    assert_eq!(state.lock().unwrap()["INBOX"].messages[&1].flags, "\\Seen");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_older_unfinished_first_download_whose_check_is_refused_is_left_for_the_next_sync() {
    let state = big_inbox(120);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let inbox = mailbox_named(&core, account, "INBOX").unwrap();
    // As an earlier version left an unfinished first download: copies, but no UIDVALIDITY.
    core.store().set_sync_cursor(inbox, SyncCursor::default()).unwrap();
    let newest = doc(&core, inbox, "Message 120");
    core.store().enqueue_set_flags(inbox, newest, Flags::SEEN, Flags::default(), 0, 0).unwrap();

    // The identity check is refused: nothing is adopted, dropped or downloaded.
    state.lock().unwrap().get_mut("INBOX").unwrap().refuse_envelope_fetch = true;
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.removed_copies, report.actions_rejected), (0, 0, 0), "{report:?}");
    assert_eq!(core.store().mailbox(inbox).unwrap().uidvalidity, None);
    assert_eq!(core.store().mailbox_copies(inbox).unwrap().len(), 120);
    assert!(core.store().pending_uids(inbox).unwrap().contains(&120), "held, still queued");

    // Answered next time: the copies are taken and the action goes out.
    state.lock().unwrap().get_mut("INBOX").unwrap().refuse_envelope_fetch = false;
    let report = sync(&core, account, addr).await;
    assert_eq!((report.downloaded, report.removed_copies), (0, 0), "{report:?}");
    assert_eq!(core.store().mailbox(inbox).unwrap().uidvalidity, Some(1));
    let flushed = flush(&core, account, addr).await;
    assert_eq!((flushed.applied, flushed.rejected), (1, 0), "{flushed:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn new_mail_in_a_snoozed_conversation_ends_the_snooze_and_a_quiet_sync_keeps_it() {
    let state = server_state();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let inbox = core.store().mailboxes_with_role(MailboxRole::Inbox).unwrap()[0];
    let rows = core.store().list_conversations(rimu_store::Scope::Mailbox(inbox), 0, 10).unwrap();
    let invoice = rows.iter().find(|row| row.newest.subject == "Invoice for November").unwrap().newest.thread;
    core.snooze_thread(invoice, i64::MAX).unwrap();

    // A sync that brings nothing new leaves the snooze alone.
    sync(&core, account, addr).await;
    assert_eq!(core.store().snooze_state(invoice).unwrap(), (Some(i64::MAX), None));

    let reply =
        b"Message-ID: <reply@x>\r\nIn-Reply-To: <1@x>\r\nReferences: <1@x>\r\nFrom: Anna <anna@example.com>\r\n\
                  Subject: Re: Invoice for November\r\nDate: Tue, 17 Nov 2026 10:00:00 +0000\r\n\r\nPaid?\r\n";
    state.lock().unwrap().get_mut("INBOX").unwrap().messages.insert(3, message("", reply.to_vec()));
    sync(&core, account, addr).await;
    assert_eq!(core.store().snooze_state(invoice).unwrap(), (None, None), "new mail ends the snooze");
    let rows = core.store().list_conversations(rimu_store::Scope::Mailbox(inbox), 0, 10).unwrap();
    assert_eq!(rows[0].newest.thread, invoice, "back in the Inbox with its new mail on top");
}

/// Run one sync pass that may fail.
///
/// Inputs: the core, the account and the server's address. Returns what the
/// pass returned.
async fn try_sync(core: &Core, account: AccountId, addr: std::net::SocketAddr) -> Result<SyncReport, SyncError> {
    let mut session = login(TcpStream::connect(addr).await.unwrap(), "me@example.com", PASSWORD).await.unwrap();
    sync_account(core, account, &mut session).await
}

/// Subjects stored in a mailbox, sorted.
fn subjects_of(core: &Core, account: AccountId, name: &str) -> Vec<String> {
    let mailbox = core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == name).unwrap().id;
    let mut subjects: Vec<String> =
        core.store().list_mailbox(mailbox, 0, 50).unwrap().into_iter().map(|m| m.subject).collect();
    subjects.sort();
    subjects
}

/// A shared folder without access (or one the server cannot open just now)
/// is left as it was, with its cursor, and the others are synced.
#[tokio::test(flavor = "multi_thread")]
async fn a_folder_the_server_refuses_does_not_stop_the_others() {
    for answer in ["NO [NOPERM] no access", "BAD cannot open that"] {
        let state = server_state();
        let mut shared = FakeMailbox { uidvalidity: 1, ..Default::default() };
        shared.messages.insert(1, message("", raw("s@x", "Shared", "For all.")));
        let mut work = FakeMailbox { uidvalidity: 1, ..Default::default() };
        work.messages.insert(1, message("", raw("w@x", "Work mail", "Hi.")));
        state.lock().unwrap().extend([("AShared".to_string(), shared), ("Work".to_string(), work)]);
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        assert_eq!(sync(&core, account, addr).await.mailboxes, 5);
        let stored = |core: &Core| core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == "AShared");
        let before = stored(&core);

        {
            let mut boxes = state.lock().unwrap();
            let shared = boxes.get_mut("AShared").unwrap();
            (shared.refuse_status, shared.refuse_examine) = (true, Some(answer));
            shared.messages.clear();
            boxes.get_mut("Work").unwrap().messages.insert(2, message("", raw("w2@x", "More work", "Hi.")));
        }
        let report = sync(&core, account, addr).await;
        assert_eq!((report.mailboxes, report.mailboxes_refused, report.downloaded), (4, 1, 1), "{answer}: {report:?}");
        assert_eq!(subjects_of(&core, account, "AShared"), ["Shared"], "{answer}: left as it is");
        assert_eq!(stored(&core), before, "{answer}: with its cursor");
        assert_eq!(subjects_of(&core, account, "Work"), ["More work", "Work mail"]);

        // Access is back: the folder is read again.
        {
            let mut boxes = state.lock().unwrap();
            let shared = boxes.get_mut("AShared").unwrap();
            (shared.refuse_status, shared.refuse_examine) = (false, None);
        }
        let report = sync(&core, account, addr).await;
        assert_eq!((report.mailboxes, report.mailboxes_refused, report.removed_copies), (5, 0, 1), "{report:?}");
    }
}

/// Without the Inbox the account is not up to date: the others are synced,
/// and the round fails.
#[tokio::test(flavor = "multi_thread")]
async fn a_refused_inbox_fails_the_round_after_the_other_folders() {
    let state = server_state();
    state.lock().unwrap().get_mut("INBOX").unwrap().refuse_examine = Some("NO [UNAVAILABLE] try later");
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();

    let failed = try_sync(&core, account, addr).await;
    assert!(matches!(failed, Err(SyncError::Imap(async_imap::error::Error::No(_)))), "{failed:?}");
    assert_eq!(subjects_of(&core, account, "Archive"), ["Old invoice"]);

    state.lock().unwrap().get_mut("INBOX").unwrap().refuse_examine = None;
    assert_eq!(sync(&core, account, addr).await.downloaded, 2);
}
