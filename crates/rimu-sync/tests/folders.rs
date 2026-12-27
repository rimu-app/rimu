//! Folder management against the scripted fake IMAP server: the stored
//! delimiter, creating inside a folder, renaming, moving and deleting with
//! subfolders, the refusals, and sync passes that overlap a change.

mod fake_imap;

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};

use fake_imap::{FakeMailbox, FakeMessage, Mailboxes};
use rimu_core::{Core, CoreError, FolderRefusal, MailboxNameProblem, MoveParent};
use rimu_store::{
    encode_mailbox_name, AccountId, MailboxDeleteSummary, MailboxId, MailboxRole, RuleAction, SavedSearchSort,
    SyncCursor,
};
use rimu_sync::{
    create_mailbox_in_on, delete_mailbox_on, login, move_mailbox_on, rename_mailbox_on, sync_account, MailboxDeletion,
    SyncError, SyncReport,
};
use tokio::net::TcpStream;

/// Password the fake server accepts.
const PASSWORD: &str = "test-password";

/// Build a small raw message.
fn raw(id: &str, subject: &str) -> Vec<u8> {
    format!(
        "Message-ID: <{id}>\r\nFrom: Anna <anna@example.com>\r\nSubject: {subject}\r\n\
         Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nBody of {subject}.\r\n"
    )
    .into_bytes()
}

/// A fake mailbox with the given attributes and messages (UID, Message-ID, subject).
fn fake(attributes: &str, messages: &[(u32, &str, &str)]) -> FakeMailbox {
    let mut mailbox = FakeMailbox { attributes: attributes.into(), uidvalidity: 1, ..Default::default() };
    for (uid, id, subject) in messages {
        mailbox.messages.insert(*uid, FakeMessage { flags: String::new(), raw: raw(id, subject), gmail_id: None });
    }
    mailbox
}

/// A server with an Inbox, a Trash and a tree of folders under "Projects",
/// separated by `delimiter`: "Projects" (one message), "Projects<d>2026"
/// (one message, also in the Inbox), "Projects<d>2026<d>Q1" (empty) and the
/// unrelated "Projects 2025".
fn server(delimiter: char) -> Mailboxes {
    let d = delimiter;
    let mut boxes = BTreeMap::new();
    let mut inbox = fake("", &[(1, "i1@x", "Lunch"), (2, "y1@x", "Yearly report")]);
    inbox.delimiter = Some(d);
    boxes.insert("INBOX".to_string(), inbox);
    boxes.insert("Trash".to_string(), fake("\\Trash", &[]));
    boxes.insert("Projects".to_string(), fake("\\HasChildren", &[(1, "p1@x", "Kickoff notes")]));
    boxes.insert(format!("Projects{d}2026"), fake("\\HasChildren", &[(1, "y1@x", "Yearly report")]));
    boxes.insert(format!("Projects{d}2026{d}Q1"), fake("", &[]));
    boxes.insert("Projects 2025".to_string(), fake("", &[(1, "old@x", "Old plan")]));
    Arc::new(Mutex::new(boxes))
}

/// Open a core with one account.
fn core() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    (dir, core, account)
}

/// Connect and log in.
async fn session(addr: std::net::SocketAddr) -> async_imap::Session<TcpStream> {
    let stream = TcpStream::connect(addr).await.unwrap();
    login(stream, "me@example.com", PASSWORD).await.unwrap()
}

/// Connect, log in and run one sync pass.
async fn sync(core: &Core, account: AccountId, addr: std::net::SocketAddr) -> SyncReport {
    let mut session = session(addr).await;
    let report = sync_account(core, account, &mut session).await.unwrap();
    session.logout().await.unwrap();
    report
}

/// The id of an account's mailbox with the given server name, if stored.
fn mailbox_named(core: &Core, account: AccountId, name: &str) -> Option<MailboxId> {
    core.store().mailboxes(account).unwrap().into_iter().find(|m| m.name == name).map(|m| m.id)
}

/// The stored mailbox names of an account, by name.
fn stored_names(core: &Core, account: AccountId) -> Vec<String> {
    core.store().mailboxes(account).unwrap().into_iter().map(|m| m.name).collect()
}

/// The fake server's mailbox names.
fn server_names(state: &Mailboxes) -> Vec<String> {
    state.lock().unwrap().keys().cloned().collect()
}

/// The folder refusal inside a sync error, if it is one.
fn refusal(error: &SyncError) -> Option<FolderRefusal> {
    match error {
        SyncError::Core(CoreError::Folder(refusal)) => Some(*refusal),
        _ => None,
    }
}

/// Subjects found by a search, sorted.
fn found(core: &Core, query: &str) -> Vec<String> {
    while core.index_pending(100).unwrap() > 0 {}
    let mut subjects: Vec<String> =
        core.search(query, 10, 0).unwrap().rows.into_iter().map(|r| r.summary.subject).collect();
    subjects.sort();
    subjects
}

/// Save a rule "subject contains `text`" that moves into `target`.
fn rule_into(core: &Core, account: AccountId, target: MailboxId) -> rimu_store::RuleId {
    core.create_rule(&rimu_store::RuleDraft {
        account,
        name: "File".into(),
        enabled: true,
        mode: rimu_store::MatchMode::All,
        conditions: vec![rimu_store::RuleCondition {
            field: rimu_store::RuleField::Subject,
            test: rimu_store::RuleTest::Contains,
            text: "report".into(),
        }],
        actions: vec![RuleAction::MoveTo(Some(target))],
    })
    .unwrap()
}

/// Delete a folder with what is in it right now approved.
///
/// Inputs: the core, the account, a session and the folder. Returns the ids
/// removed; fails the test when more than that was found.
async fn delete_as_asked(
    core: &Core,
    account: AccountId,
    session: &mut async_imap::Session<TcpStream>,
    mailbox: MailboxId,
) -> Result<Vec<MailboxId>, SyncError> {
    let approved = core.store().mailbox_delete_summary(mailbox).unwrap();
    match delete_mailbox_on(core, account, session, mailbox, &approved).await? {
        MailboxDeletion::Deleted(folders) => Ok(folders),
        MailboxDeletion::MoreThanApproved(now) => panic!("{now:?} instead of {approved:?}"),
    }
}

/// The summary in the answer to a delete that would take more than was approved.
fn more_than_approved(deletion: MailboxDeletion) -> MailboxDeleteSummary {
    match deletion {
        MailboxDeletion::Deleted(folders) => panic!("deleted {folders:?}"),
        MailboxDeletion::MoreThanApproved(now) => now,
    }
}

/// The folders in a delete summary.
fn folder_ids(summary: &MailboxDeleteSummary) -> Vec<MailboxId> {
    summary.folders.iter().map(|folder| folder.id).collect()
}

/// What a sync pass reports when nothing changed: every mailbox visited.
fn quiet(mailboxes: usize) -> SyncReport {
    SyncReport { mailboxes, ..Default::default() }
}

#[tokio::test(flavor = "multi_thread")]
async fn the_servers_delimiter_is_stored_for_every_mailbox() {
    for delimiter in ['/', '.'] {
        let state = server(delimiter);
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let delimiters: Vec<Option<char>> =
            core.store().mailboxes(account).unwrap().into_iter().map(|m| m.delimiter).collect();
        assert_eq!(delimiters, vec![Some(delimiter); 6], "{delimiter}");
        assert_eq!(core.store().account_delimiter(account).unwrap(), Some(delimiter));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_is_created_inside_another_on_slash_and_dot_servers() {
    for delimiter in ['/', '.'] {
        let state = server(delimiter);
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let year = mailbox_named(&core, account, &format!("Projects{delimiter}2026")).unwrap();

        let mut session = session(addr).await;
        let inside = create_mailbox_in_on(&core, account, &mut session, Some(year), " Счета ").await.unwrap();
        let top = create_mailbox_in_on(&core, account, &mut session, None, "Receipts").await.unwrap();
        session.logout().await.unwrap();

        let wire = format!("Projects{delimiter}2026{delimiter}&BCEERwQ1BEIEMA-");
        assert_eq!((inside.name.as_str(), inside.delimiter), (wire.as_str(), Some(delimiter)));
        assert_eq!(top.name, "Receipts");
        assert!(server_names(&state).contains(&wire), "{delimiter}: {:?}", server_names(&state));
        assert!(server_names(&state).contains(&"Receipts".to_string()));
        // Nothing to download or retire on the next pass: it lists and syncs the new ones.
        assert_eq!(sync(&core, account, addr).await, quiet(8), "{delimiter}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn names_specials_duplicates_and_busy_folders_are_refused_before_anything_is_sent() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    let inbox = mailbox_named(&core, account, "INBOX").unwrap();
    let trash = mailbox_named(&core, account, "Trash").unwrap();
    let before = server_names(&state);
    let mut session = session(addr).await;

    let name_problems = [
        ("   ", MailboxNameProblem::Empty),
        ("a/b", MailboxNameProblem::ContainsDelimiter('/')),
        ("tab\there", MailboxNameProblem::ControlCharacter),
    ];
    for (name, problem) in name_problems {
        let created = create_mailbox_in_on(&core, account, &mut session, Some(projects), name).await.unwrap_err();
        assert_eq!(refusal(&created), Some(FolderRefusal::NameInvalid(problem)), "{name:?}");
        let renamed = rename_mailbox_on(&core, account, &mut session, projects, name).await.unwrap_err();
        assert_eq!(refusal(&renamed), Some(FolderRefusal::NameInvalid(problem)), "{name:?}");
    }
    // A sibling of that name exists (compared exactly); "projects 2025" does not.
    let exists = create_mailbox_in_on(&core, account, &mut session, None, "Projects 2025").await.unwrap_err();
    assert_eq!(refusal(&exists), Some(FolderRefusal::Exists));
    let exists = create_mailbox_in_on(&core, account, &mut session, Some(projects), "2026").await.unwrap_err();
    assert_eq!(refusal(&exists), Some(FolderRefusal::Exists));
    let exists = rename_mailbox_on(&core, account, &mut session, projects, "Projects 2025").await.unwrap_err();
    assert_eq!(refusal(&exists), Some(FolderRefusal::Exists));
    // Special folders keep their names and stay.
    for special in [inbox, trash] {
        let renamed = rename_mailbox_on(&core, account, &mut session, special, "Mine").await.unwrap_err();
        assert_eq!(refusal(&renamed), Some(FolderRefusal::Protected));
        let deleted = delete_as_asked(&core, account, &mut session, special).await.unwrap_err();
        assert_eq!(refusal(&deleted), Some(FolderRefusal::Protected));
    }
    // A move into a subfolder is still waiting: the tree is busy.
    let lunch = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    let q1 = mailbox_named(&core, account, "Projects/2026/Q1").unwrap();
    let moved = core.store().enqueue_move(inbox, lunch.doc_id, q1, i64::MAX / 4, 0).unwrap();
    let busy = rename_mailbox_on(&core, account, &mut session, projects, "Clients").await.unwrap_err();
    assert_eq!(refusal(&busy), Some(FolderRefusal::Busy));
    let busy = delete_as_asked(&core, account, &mut session, projects).await.unwrap_err();
    assert_eq!(refusal(&busy), Some(FolderRefusal::Busy));
    assert_eq!(busy.plain_text(), "this folder has changes that are still being sent");
    assert_eq!(core.store().due_actions(account, i64::MAX).unwrap().len(), 1, "the queued move is kept");
    // Not the account's folder.
    let other = core.store().add_account("other@example.com", "Other").unwrap();
    let foreign = rename_mailbox_on(&core, other, &mut session, projects, "Clients").await.unwrap_err();
    assert!(matches!(foreign, SyncError::Core(CoreError::Store(rimu_store::StoreError::NotFound(_)))), "{foreign:?}");

    assert_eq!(server_names(&state), before, "nothing reached the server");
    assert!(!core.store().mailbox_admin_active(account), "every change let its guard go");
    core.store().undo_action(moved).unwrap();

    // The server knows a folder, and a container, the store does not yet:
    // its ALREADYEXISTS is the same refusal, and nothing is stored.
    state.lock().unwrap().insert("Clients".to_string(), fake("", &[]));
    state.lock().unwrap().insert("Suppliers".to_string(), fake("\\Noselect", &[]));
    let exists = create_mailbox_in_on(&core, account, &mut session, None, "Clients").await.unwrap_err();
    assert_eq!(refusal(&exists), Some(FolderRefusal::Exists));
    assert_eq!(mailbox_named(&core, account, "Clients"), None);
    let exists = rename_mailbox_on(&core, account, &mut session, projects, "Suppliers").await.unwrap_err();
    assert_eq!(refusal(&exists), Some(FolderRefusal::Exists));
    assert_eq!(mailbox_named(&core, account, "Suppliers"), None);
    // A rename takes over the server's folders first, so the store refuses this one.
    let exists = rename_mailbox_on(&core, account, &mut session, projects, "Clients").await.unwrap_err();
    assert_eq!(refusal(&exists), Some(FolderRefusal::Exists));
    assert_eq!(mailbox_named(&core, account, "Projects"), Some(projects));
    assert!(mailbox_named(&core, account, "Clients").is_some());
    session.logout().await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn on_gmail_nothing_is_created_inside_a_special_folder_and_its_own_labels_stay() {
    let mut boxes = BTreeMap::new();
    boxes.insert("INBOX".to_string(), fake("", &[]));
    boxes.insert("[Gmail]".to_string(), fake("\\Noselect \\HasChildren", &[]));
    boxes.insert("[Gmail]/All Mail".to_string(), fake("\\All", &[]));
    boxes.insert("[Gmail]/Important".to_string(), fake("\\Important", &[]));
    boxes.insert("Clients".to_string(), fake("", &[]));
    let state: Mailboxes = Arc::new(Mutex::new(boxes));
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let inbox = mailbox_named(&core, account, "INBOX").unwrap();
    let important = mailbox_named(&core, account, "[Gmail]/Important").unwrap();
    let clients = mailbox_named(&core, account, "Clients").unwrap();
    let mut session = session(addr).await;

    let inside = create_mailbox_in_on(&core, account, &mut session, Some(inbox), "Mine").await.unwrap_err();
    assert_eq!(refusal(&inside), Some(FolderRefusal::Protected));
    let renamed = rename_mailbox_on(&core, account, &mut session, important, "Mine").await.unwrap_err();
    assert_eq!(refusal(&renamed), Some(FolderRefusal::Protected));
    let deleted = delete_as_asked(&core, account, &mut session, important).await.unwrap_err();
    assert_eq!(refusal(&deleted), Some(FolderRefusal::Protected));
    // A label inside a label of the user's own is fine.
    let nested = create_mailbox_in_on(&core, account, &mut session, Some(clients), "Acme").await.unwrap();
    assert_eq!(nested.name, "Clients/Acme");
    session.logout().await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn inside_a_special_folder_elsewhere_the_server_decides() {
    let state = server('.');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let inbox = mailbox_named(&core, account, "INBOX").unwrap();
    let mut session = session(addr).await;
    let created = create_mailbox_in_on(&core, account, &mut session, Some(inbox), "Receipts").await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(created.name, "INBOX.Receipts");
    assert!(server_names(&state).contains(&"INBOX.Receipts".to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_rename_takes_the_subfolders_along_and_keeps_mail_counts_rules_and_searches() {
    for delimiter in ['/', '.'] {
        let d = delimiter;
        let state = server(d);
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let projects = mailbox_named(&core, account, "Projects").unwrap();
        let year = mailbox_named(&core, account, &format!("Projects{d}2026")).unwrap();
        let rule = rule_into(&core, account, year);
        let counts = |core: &Core| -> Vec<(u32, u32)> {
            [projects, year].iter().map(|m| core.store().mailbox_counts(*m).unwrap()).collect()
        };
        let before = counts(&core);
        let saved = [
            format!("in:Projects{d}2026 report"),
            "-folder:\"projects\" lunch".to_string(),
            "in:\"Projects 2025\"".to_string(),
        ];
        for query in &saved {
            core.store().save_search(query, query, SavedSearchSort::NewestFirst).unwrap();
        }

        let mut session = session(addr).await;
        let renamed = rename_mailbox_on(&core, account, &mut session, projects, "Клиенты").await.unwrap();
        session.logout().await.unwrap();

        let wire = encode_mailbox_name("Клиенты");
        assert_eq!((renamed.mailbox.id, renamed.mailbox.name.as_str()), (projects, wire.as_str()));
        assert_eq!(renamed.saved_searches, 2, "{d}");
        let expected = |prefix: &str| {
            let mut names = vec![
                "INBOX".to_string(),
                "Projects 2025".to_string(),
                "Trash".to_string(),
                prefix.to_string(),
                format!("{prefix}{d}2026"),
                format!("{prefix}{d}2026{d}Q1"),
            ];
            names.sort();
            names
        };
        assert_eq!(server_names(&state), expected(&wire), "{d}");
        assert_eq!(stored_names(&core, account), expected(&wire), "{d}");
        assert_eq!(counts(&core), before, "{d}");
        assert_eq!(core.store().recount_counts().unwrap(), 0, "{d}");
        let rules = core.store().rules(Some(account)).unwrap();
        assert_eq!((rules[0].id, rules[0].actions.clone()), (rule, vec![RuleAction::MoveTo(Some(year))]));
        let queries: Vec<String> = core.store().saved_searches().unwrap().into_iter().map(|s| s.query).collect();
        assert_eq!(
            queries,
            [format!("in:Клиенты{d}2026 report"), "-folder:\"Клиенты\" lunch".to_string(), saved[2].clone()],
            "{d}"
        );
        assert_eq!(found(&core, &format!("report in:Клиенты{d}2026")), ["Yearly report"], "{d}");

        // The next pass finds everything where it is: nothing downloaded,
        // nothing retired.
        assert_eq!(sync(&core, account, addr).await, quiet(6), "{d}");
        assert_eq!(found(&core, "kickoff"), ["Kickoff notes"]);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_renamed_folder_the_server_renumbers_is_downloaded_again_under_its_new_name() {
    let state = server('/');
    state.lock().unwrap().get_mut("Projects").unwrap().uidvalidity_after_rename = Some(7);
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    let kickoff = core.store().list_mailbox(projects, 0, 10).unwrap()[0].doc_id;

    let mut session = session(addr).await;
    rename_mailbox_on(&core, account, &mut session, projects, "Clients").await.unwrap();
    session.logout().await.unwrap();

    let report = sync(&core, account, addr).await;
    // The same bytes come down again and join the stored message.
    assert_eq!((report.downloaded, report.new_messages, report.mailboxes_retired), (1, 0, 0), "{report:?}");
    assert_eq!(core.store().mailbox(projects).unwrap().uidvalidity, Some(7));
    assert_eq!(core.store().list_mailbox(projects, 0, 10).unwrap()[0].doc_id, kickoff);
    assert_eq!(core.store().recount_counts().unwrap(), 0);
    assert_eq!(sync(&core, account, addr).await, quiet(6));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_sync_that_listed_before_a_rename_keeps_the_renamed_folder_and_does_not_bring_back_the_old_name() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();

    // The pass takes the server's names (the old ones), then the folder is
    // renamed over another connection before it looks at the answer.
    let pause = Arc::new(tokio::sync::Barrier::new(2));
    state.lock().unwrap().get_mut("INBOX").unwrap().list_pause = Some(pause.clone());
    let core = Arc::new(core);
    let syncing = {
        let core = core.clone();
        tokio::spawn(async move { sync(&core, account, addr).await })
    };
    pause.wait().await;
    // The rename lists the folders itself, unpaused.
    state.lock().unwrap().get_mut("INBOX").unwrap().list_pause = None;
    let mut session = session(addr).await;
    rename_mailbox_on(&core, account, &mut session, projects, "Clients").await.unwrap();
    session.logout().await.unwrap();
    pause.wait().await;
    let report = syncing.await.unwrap();

    assert_eq!((report.mailboxes_retired, report.deleted_messages), (0, 0), "{report:?}");
    assert_eq!(report.mailboxes, 3, "only the folders it still knows by the listed name: {report:?}");
    let names = stored_names(&core, account);
    assert_eq!(names, ["Clients", "Clients/2026", "Clients/2026/Q1", "INBOX", "Projects 2025", "Trash"]);
    assert_eq!(mailbox_named(&core, account, "Clients"), Some(projects));
    assert_eq!(found(&core, "kickoff"), ["Kickoff notes"]);
    assert_eq!(core.store().recount_counts().unwrap(), 0);
    // The next pass lists the new names and has nothing to do.
    assert_eq!(sync(&core, account, addr).await, quiet(6));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_sync_opening_a_folder_that_is_renamed_meanwhile_leaves_it_and_goes_on() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects 2025").unwrap();

    // The pass has the folder's row and asks to open it; the answer waits
    // until the folder is renamed, so the server no longer knows the name.
    let pause = Arc::new(tokio::sync::Barrier::new(2));
    state.lock().unwrap().get_mut("Projects 2025").unwrap().examine_pause = Some(pause.clone());
    let core = Arc::new(core);
    let syncing = {
        let core = core.clone();
        tokio::spawn(async move {
            let mut session = session(addr).await;
            let report = sync_account(&core, account, &mut session).await;
            session.logout().await.unwrap();
            report
        })
    };
    pause.wait().await;
    let mut session = session(addr).await;
    rename_mailbox_on(&core, account, &mut session, projects, "Archive 2025").await.unwrap();
    session.logout().await.unwrap();
    state.lock().unwrap().get_mut("Archive 2025").unwrap().examine_pause = None;
    pause.wait().await;
    let report = syncing.await.unwrap().expect("the pass goes on past the renamed folder");

    assert_eq!((report.mailboxes_retired, report.deleted_messages), (0, 0), "{report:?}");
    assert_eq!(mailbox_named(&core, account, "Archive 2025"), Some(projects));
    assert_eq!(mailbox_named(&core, account, "Projects 2025"), None);
    assert_eq!(core.store().mailbox_counts(projects).unwrap().0, 1);
    assert_eq!(sync(&core, account, addr).await, quiet(6));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_move_takes_the_subfolders_along_and_downloads_nothing_again() {
    for d in ['/', '.'] {
        let state = server(d);
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let year = mailbox_named(&core, account, &format!("Projects{d}2026")).unwrap();
        let quarter = mailbox_named(&core, account, &format!("Projects{d}2026{d}Q1")).unwrap();
        let target = mailbox_named(&core, account, "Projects 2025").unwrap();
        let rule = rule_into(&core, account, quarter);
        let mail = |core: &Core| -> Vec<(u64, u32, u32)> {
            let (total, unread) = core.store().mailbox_counts(year).unwrap();
            core.store().list_mailbox(year, 0, 10).unwrap().iter().map(|m| (m.doc_id, total, unread)).collect()
        };
        let before = mail(&core);
        assert_eq!(before.len(), 1);
        core.store().save_search("Year", &format!("in:Projects{d}2026"), SavedSearchSort::NewestFirst).unwrap();

        // Into another folder, then to the top level.
        let places =
            [(MoveParent::Mailbox(target), format!("Projects 2025{d}")), (MoveParent::TopLevel, String::new())];
        for (parent, place) in places {
            let mut session = session(addr).await;
            let moved = move_mailbox_on(&core, account, &mut session, year, &parent).await.unwrap();
            session.logout().await.unwrap();

            assert_eq!((moved.mailbox.id, moved.mailbox.name), (year, format!("{place}2026")));
            assert_eq!(moved.saved_searches, 1, "{place}");
            assert_eq!(mailbox_named(&core, account, &format!("{place}2026{d}Q1")), Some(quarter));
            let mut expected = ["INBOX", "Projects", "Projects 2025", "Trash"].map(String::from).to_vec();
            expected.extend([format!("{place}2026"), format!("{place}2026{d}Q1")]);
            expected.sort();
            assert_eq!(server_names(&state), expected);
            assert_eq!(stored_names(&core, account), expected);
            assert_eq!(mail(&core), before, "{place}");
            assert_eq!(core.store().recount_counts().unwrap(), 0);
            let rules = core.store().rules(Some(account)).unwrap();
            assert_eq!((rules[0].id, &rules[0].actions), (rule, &vec![RuleAction::MoveTo(Some(quarter))]));
            let query = core.store().saved_searches().unwrap()[0].query.clone();
            assert!(query.contains(&format!("{place}2026")), "{query}");
            assert_eq!(found(&core, &query), ["Yearly report"], "{query}");
            // The next pass finds everything where it is.
            assert_eq!(sync(&core, account, addr).await, quiet(6), "{place}");
            assert_eq!(mail(&core), before, "{place}");
        }
    }
}

/// Folders whose parent the server does not list go to the top level, which
/// leaves nothing of that parent, and back to it by its name.
#[tokio::test(flavor = "multi_thread")]
async fn a_folder_goes_back_under_a_parent_that_is_no_mailbox() {
    for d in ['/', '.'] {
        let state = server(d);
        let parent = format!("Счета{d}Old Services");
        let wire = |leaf: &str| format!("{}{d}Old Services{d}{leaf}", encode_mailbox_name("Счета"));
        {
            let mut boxes = state.lock().unwrap();
            boxes.insert(wire("Notion"), fake("", &[(1, "n1@x", "Alarm notice")]));
            boxes.insert(wire(&format!("Notion{d}2026")), fake("", &[]));
        }
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let notion = mailbox_named(&core, account, &wire("Notion")).unwrap();
        let below = mailbox_named(&core, account, &wire(&format!("Notion{d}2026"))).unwrap();
        let before = (stored_names(&core, account), server_names(&state));
        let query = format!("in:\"{parent}{d}Notion\"");
        core.store().save_search("Notion", &query, SavedSearchSort::NewestFirst).unwrap();
        let named = MoveParent::Named(parent.clone());

        let mut session = session(addr).await;
        let inside = MoveParent::Named(format!("{parent}{d}Notion{d}Gone"));
        let refused = move_mailbox_on(&core, account, &mut session, notion, &inside).await.unwrap_err();
        assert_eq!(refusal(&refused), Some(FolderRefusal::IntoItself), "{d}");
        let top = move_mailbox_on(&core, account, &mut session, notion, &MoveParent::TopLevel).await.unwrap();
        assert_eq!((top.mailbox.id, top.mailbox.name.as_str()), (notion, "Notion"));
        assert!(!server_names(&state).iter().any(|name| name.contains("Old Services")), "{d}");
        assert_eq!(sync(&core, account, addr).await, quiet(8), "{d}");

        let back = move_mailbox_on(&core, account, &mut session, notion, &named).await.unwrap();
        session.logout().await.unwrap();
        assert_eq!((back.mailbox.id, back.mailbox.name), (notion, wire("Notion")));
        assert_eq!(mailbox_named(&core, account, &wire(&format!("Notion{d}2026"))), Some(below));
        assert_eq!((stored_names(&core, account), server_names(&state)), before, "{d}");
        assert_eq!(core.store().saved_searches().unwrap()[0].query, query);
        assert_eq!(found(&core, &query), ["Alarm notice"], "{d}");
        assert_eq!(sync(&core, account, addr).await, quiet(8), "{d}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn moves_that_cannot_be_are_refused_before_anything_is_sent() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let named = |name: &str| mailbox_named(&core, account, name).unwrap();
    let (inbox, trash, projects) = (named("INBOX"), named("Trash"), named("Projects"));
    let (year, quarter, old) = (named("Projects/2026"), named("Projects/2026/Q1"), named("Projects 2025"));
    let mut session = session(addr).await;
    let taken = create_mailbox_in_on(&core, account, &mut session, Some(old), "2026").await.unwrap();
    // A RENAME that is sent all the same is answered with another error.
    state.lock().unwrap().get_mut("INBOX").unwrap().refuse_rename = Some("NO it was sent");

    let cases = [
        (trash, Some(projects), FolderRefusal::Protected),
        (inbox, Some(projects), FolderRefusal::Protected),
        (projects, Some(projects), FolderRefusal::IntoItself),
        (projects, Some(quarter), FolderRefusal::IntoItself),
        (year, Some(old), FolderRefusal::Exists),
        (taken.id, Some(projects), FolderRefusal::Exists),
    ];
    for (folder, parent, expected) in cases {
        let parent = parent.map_or(MoveParent::TopLevel, MoveParent::Mailbox);
        let refused = move_mailbox_on(&core, account, &mut session, folder, &parent).await.unwrap_err();
        assert_eq!(refusal(&refused), Some(expected), "{folder:?} into {parent:?}");
    }
    // Already there: nothing to do, and nothing is sent.
    for (folder, parent) in [(projects, MoveParent::TopLevel), (year, MoveParent::Mailbox(projects))] {
        let name = core.store().mailbox(folder).unwrap().name;
        let stayed = move_mailbox_on(&core, account, &mut session, folder, &parent).await.unwrap();
        assert_eq!((stayed.mailbox.id, stayed.mailbox.name, stayed.saved_searches), (folder, name, 0));
    }
    // A move of a message into a subfolder is still waiting.
    let lunch = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    core.store().enqueue_move(inbox, lunch.doc_id, quarter, i64::MAX / 4, 0).unwrap();
    let busy = move_mailbox_on(&core, account, &mut session, projects, &MoveParent::Mailbox(old)).await.unwrap_err();
    assert_eq!(refusal(&busy), Some(FolderRefusal::Busy));
    // Another account's folder is not a parent.
    let other = core.store().add_account("other@example.com", "Other").unwrap();
    let theirs = core.store().upsert_listed_mailbox(other, "Theirs", None, Some('/')).unwrap();
    let foreign = move_mailbox_on(&core, account, &mut session, old, &MoveParent::Mailbox(theirs)).await.unwrap_err();
    assert!(matches!(foreign, SyncError::Core(CoreError::Store(rimu_store::StoreError::NotFound(_)))), "{foreign:?}");
    assert!(!core.store().mailbox_admin_active(account), "every change let its guard go");
    session.logout().await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_tree_is_not_moved_to_a_hierarchy_with_another_delimiter() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let year = mailbox_named(&core, account, "Projects/2026").unwrap();
    // The fake server has one delimiter for all; the store has this one's.
    let shared = core.store().upsert_listed_mailbox(account, "Shared", None, Some('.')).unwrap();
    let (on_server, stored) = (server_names(&state), stored_names(&core, account));

    let mut session = session(addr).await;
    let refused = move_mailbox_on(&core, account, &mut session, year, &MoveParent::Mailbox(shared)).await.unwrap_err();
    session.logout().await.unwrap();
    assert_eq!(refusal(&refused), Some(FolderRefusal::Protected));
    assert_eq!(server_names(&state), on_server, "nothing reached the server");
    assert_eq!(stored_names(&core, account), stored);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_move_the_server_refuses_changes_nothing_here() {
    let state = server('.');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let year = mailbox_named(&core, account, "Projects.2026").unwrap();
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();
    core.store().save_search("Year", "in:Projects.2026", SavedSearchSort::NewestFirst).unwrap();
    let before = stored_names(&core, account);
    let mut session = session(addr).await;
    let answers = [
        ("NO Invalid mailbox name", None),
        ("NO [NOPERM] not allowed", Some(FolderRefusal::Protected)),
        ("NO [ALREADYEXISTS] exists", Some(FolderRefusal::Exists)),
    ];
    for (answer, expected) in answers {
        state.lock().unwrap().get_mut("INBOX").unwrap().refuse_rename = Some(answer);
        for parent in [MoveParent::Mailbox(old), MoveParent::TopLevel] {
            let refused = move_mailbox_on(&core, account, &mut session, year, &parent).await.unwrap_err();
            assert_eq!(refusal(&refused), expected, "{answer}: {refused:?}");
        }
    }
    assert_eq!(stored_names(&core, account), before);
    assert_eq!(core.store().saved_searches().unwrap()[0].query, "in:Projects.2026");
    assert!(!core.store().mailbox_admin_active(account));
    session.logout().await.unwrap();
    assert_eq!(sync(&core, account, addr).await, quiet(6));
}

#[tokio::test(flavor = "multi_thread")]
async fn on_gmail_a_label_moves_into_a_label_but_not_into_a_special_one() {
    let state = gmail_server();
    state.lock().unwrap().insert("Clients/projects".to_string(), fake("", &[]));
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let named = |name: &str| mailbox_named(&core, account, name).unwrap();
    let (inbox, projects, clients) = (named("INBOX"), named("Projects"), named("Clients"));
    let (alpha, bills) = (named("Projects/Alpha"), named(&encode_mailbox_name("Счета")));
    let before = server_names(&state);
    let mut session = session(addr).await;
    let special =
        move_mailbox_on(&core, account, &mut session, projects, &MoveParent::Mailbox(inbox)).await.unwrap_err();
    assert_eq!(refusal(&special), Some(FolderRefusal::Protected));
    let taken =
        move_mailbox_on(&core, account, &mut session, projects, &MoveParent::Mailbox(clients)).await.unwrap_err();
    assert_eq!(refusal(&taken), Some(FolderRefusal::Exists), "letter case does not count");
    assert_eq!(server_names(&state), before);

    let moved = move_mailbox_on(&core, account, &mut session, bills, &MoveParent::Mailbox(alpha)).await.unwrap();
    let wire = format!("Projects/Alpha/{}", encode_mailbox_name("Счета"));
    assert_eq!((moved.mailbox.id, moved.mailbox.name), (bills, wire.clone()));
    assert!(server_names(&state).contains(&wire));
    session.logout().await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn a_sync_that_listed_before_a_move_keeps_the_moved_folders() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let year = mailbox_named(&core, account, "Projects/2026").unwrap();
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();

    let pause = Arc::new(tokio::sync::Barrier::new(2));
    state.lock().unwrap().get_mut("INBOX").unwrap().list_pause = Some(pause.clone());
    let core = Arc::new(core);
    let syncing = {
        let core = core.clone();
        tokio::spawn(async move { sync(&core, account, addr).await })
    };
    // The pass has the server's names from before the move.
    pause.wait().await;
    // The move lists the folders itself, unpaused.
    state.lock().unwrap().get_mut("INBOX").unwrap().list_pause = None;
    let mut session = session(addr).await;
    move_mailbox_on(&core, account, &mut session, year, &MoveParent::Mailbox(old)).await.unwrap();
    session.logout().await.unwrap();
    pause.wait().await;
    let report = syncing.await.unwrap();

    assert_eq!((report.mailboxes_retired, report.deleted_messages), (0, 0), "{report:?}");
    let expected = ["INBOX", "Projects", "Projects 2025", "Projects 2025/2026", "Projects 2025/2026/Q1", "Trash"];
    assert_eq!(stored_names(&core, account), expected);
    assert_eq!(mailbox_named(&core, account, "Projects 2025/2026"), Some(year));
    assert_eq!(core.store().recount_counts().unwrap(), 0);
    assert_eq!(sync(&core, account, addr).await, quiet(6));
}

/// Hold back the server's answer to the next folder command.
///
/// Input: the server's mailboxes. Returns the barrier the server waits at
/// twice: once the command is carried out, and again before its answer.
fn hold_next_folder_command(state: &Mailboxes) -> Arc<tokio::sync::Barrier> {
    let pause = Arc::new(tokio::sync::Barrier::new(2));
    state.lock().unwrap().get_mut("INBOX").unwrap().folder_pause = Some(pause.clone());
    pause
}

/// Let a held command be answered, after a second change had time to
/// overtake it if nothing keeps it from doing so.
///
/// Inputs: the barrier of [`hold_next_folder_command`] and the second change.
/// Returns what the second change returned.
async fn answer_first<T>(pause: &tokio::sync::Barrier, second: tokio::task::JoinHandle<T>) -> T {
    for _ in 0..50 {
        if second.is_finished() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    pause.wait().await;
    second.await.unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_parent_renamed_while_a_folder_moves_into_it_keeps_ids_rules_and_searches() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let year = mailbox_named(&core, account, "Projects/2026").unwrap();
    let q1 = mailbox_named(&core, account, "Projects/2026/Q1").unwrap();
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();
    rule_into(&core, account, q1);
    core.store().save_search("Year", "in:Projects/2026", SavedSearchSort::NewestFirst).unwrap();

    let core = Arc::new(core);
    let pause = hold_next_folder_command(&state);
    let moving = tokio::spawn({
        let core = core.clone();
        async move {
            let mut session = session(addr).await;
            move_mailbox_on(&core, account, &mut session, year, &MoveParent::Mailbox(old)).await
        }
    });
    // The server has moved the folder; the store does not know it yet.
    pause.wait().await;
    let renaming = tokio::spawn({
        let core = core.clone();
        async move {
            let mut session = session(addr).await;
            rename_mailbox_on(&core, account, &mut session, old, "Clients").await
        }
    });
    answer_first(&pause, renaming).await.unwrap();
    assert_eq!(moving.await.unwrap().unwrap().mailbox.id, year);

    let expected = ["Clients", "Clients/2026", "Clients/2026/Q1", "INBOX", "Projects", "Trash"];
    assert_eq!(server_names(&state), expected);
    assert_eq!(stored_names(&core, account), expected);
    assert_eq!(sync(&core, account, addr).await, quiet(6));
    assert_eq!(mailbox_named(&core, account, "Clients/2026"), Some(year));
    assert_eq!(mailbox_named(&core, account, "Clients/2026/Q1"), Some(q1));
    let rules = core.store().rules(Some(account)).unwrap();
    assert_eq!(rules[0].actions, [RuleAction::MoveTo(Some(q1))]);
    let query = core.store().saved_searches().unwrap()[0].query.clone();
    assert_eq!(query, "in:\"Clients/2026\"");
    assert_eq!(found(&core, &query), ["Yearly report"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_created_while_its_parent_is_renamed_goes_into_the_renamed_one() {
    // Whichever of the two the server hears first.
    for creates_first in [true, false] {
        let state = server('/');
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let old = mailbox_named(&core, account, "Projects 2025").unwrap();

        let core = Arc::new(core);
        let change = |creates: bool| {
            let core = core.clone();
            tokio::spawn(async move {
                let mut session = session(addr).await;
                if creates {
                    create_mailbox_in_on(&core, account, &mut session, Some(old), "New").await.map(|_| ())
                } else {
                    rename_mailbox_on(&core, account, &mut session, old, "Clients").await.map(|_| ())
                }
            })
        };
        let pause = hold_next_folder_command(&state);
        let first = change(creates_first);
        pause.wait().await;
        let second = change(!creates_first);
        answer_first(&pause, second).await.unwrap();
        first.await.unwrap().unwrap();

        let expected = ["Clients", "Clients/New", "INBOX", "Projects", "Projects/2026", "Projects/2026/Q1", "Trash"];
        assert_eq!(server_names(&state), expected, "{creates_first}");
        assert_eq!(stored_names(&core, account), expected, "{creates_first}");
        assert_eq!(mailbox_named(&core, account, "Clients"), Some(old), "{creates_first}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_empty_folder_another_moves_into_is_not_deleted_before_that_is_approved() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let q1 = mailbox_named(&core, account, "Projects/2026/Q1").unwrap();
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();

    let core = Arc::new(core);
    let pause = hold_next_folder_command(&state);
    let moving = tokio::spawn({
        let core = core.clone();
        async move {
            let mut session = session(addr).await;
            move_mailbox_on(&core, account, &mut session, old, &MoveParent::Mailbox(q1)).await
        }
    });
    pause.wait().await;
    let approved = core.store().mailbox_delete_summary(q1).unwrap();
    assert_eq!((approved.conversations, approved.subfolders.len(), approved.rules), (0, 0, 0));
    let deleting = tokio::spawn({
        let core = core.clone();
        async move {
            let mut session = session(addr).await;
            delete_mailbox_on(&core, account, &mut session, q1, &approved).await
        }
    });
    let now = more_than_approved(answer_first(&pause, deleting).await.unwrap());
    moving.await.unwrap().unwrap();

    assert_eq!((folder_ids(&now), now.conversations), (vec![q1, old], 1));
    assert_eq!(now.subfolders, ["Projects 2025"]);
    let kept = ["INBOX", "Projects", "Projects/2026", "Projects/2026/Q1", "Projects/2026/Q1/Projects 2025", "Trash"];
    assert_eq!(server_names(&state), kept);
    assert_eq!(stored_names(&core, account), kept);
    assert_eq!(found(&core, "old plan"), ["Old plan"]);

    // Approved with what is in it now, both go.
    let mut session = session(addr).await;
    let deleted = delete_mailbox_on(&core, account, &mut session, q1, &now).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(vec![q1, old]));
    assert_eq!(server_names(&state), ["INBOX", "Projects", "Projects/2026", "Trash"]);
    assert_eq!(stored_names(&core, account), ["INBOX", "Projects", "Projects/2026", "Trash"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn mail_and_folders_only_the_server_knows_are_not_deleted_unasked() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let q1 = mailbox_named(&core, account, "Projects/2026/Q1").unwrap();
    let approved = core.store().mailbox_delete_summary(q1).unwrap();
    let mut session = session(addr).await;

    // Mail another device put into a folder shown as empty.
    state.lock().unwrap().insert("Projects/2026/Q1".into(), fake("", &[(1, "n1@x", "New"), (2, "n2@x", "Newer")]));
    let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, q1, &approved).await.unwrap());
    assert_eq!((folder_ids(&now), now.conversations), (vec![q1], 2));

    // A folder another device made there, inside a container.
    {
        let mut boxes = state.lock().unwrap();
        boxes.insert("Projects/2026/Q1".into(), fake("", &[]));
        boxes.insert("Projects/2026/Q1/Box".into(), fake("\\Noselect", &[]));
        boxes.insert("Projects/2026/Q1/Box/Bills".into(), fake("", &[(1, "b1@x", "Bill")]));
    }
    let on_server = server_names(&state);
    let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, q1, &approved).await.unwrap());
    let bills = mailbox_named(&core, account, "Projects/2026/Q1/Box/Bills").unwrap();
    assert_eq!((folder_ids(&now), now.conversations), (vec![q1, bills], 1));
    assert_eq!(now.subfolders, ["Box/Bills"]);
    assert_eq!(server_names(&state), on_server, "nothing was deleted");
    // The store names it for the next question; its mail comes with that answer again.
    let again = core.store().mailbox_delete_summary(q1).unwrap();
    let still = more_than_approved(delete_mailbox_on(&core, account, &mut session, q1, &again).await.unwrap());
    assert_eq!(still, now);

    let deleted = delete_mailbox_on(&core, account, &mut session, q1, &now).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(vec![q1, bills]));
    let left = ["INBOX", "Projects", "Projects 2025", "Projects/2026", "Trash"];
    assert_eq!(server_names(&state), left, "the container went too");
    assert_eq!(stored_names(&core, account), left);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_delete_goes_on_when_nothing_unapproved_is_in_the_way() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let q1 = mailbox_named(&core, account, "Projects/2026/Q1").unwrap();
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();
    let mut session = session(addr).await;

    // An empty container inside, and mail that is only waiting to be expunged.
    {
        let mut boxes = state.lock().unwrap();
        let mut expunging = fake("", &[(1, "x1@x", "Thrown away")]);
        expunging.messages.get_mut(&1).unwrap().flags = "\\Deleted".into();
        boxes.insert("Projects/2026/Q1".into(), expunging);
        boxes.insert("Projects/2026/Q1/Box".into(), fake("\\Noselect", &[]));
    }
    assert_eq!(delete_as_asked(&core, account, &mut session, q1).await.unwrap(), [q1]);
    assert!(!server_names(&state).iter().any(|name| name.contains("Q1")));

    // Mail arrives in a folder approved with mail.
    let approved = core.store().mailbox_delete_summary(old).unwrap();
    assert_eq!(approved.conversations, 1);
    state.lock().unwrap().insert("Projects 2025".into(), fake("", &[(1, "old@x", "Old plan"), (2, "late@x", "Late")]));
    let deleted = delete_mailbox_on(&core, account, &mut session, old, &approved).await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(vec![old]));

    // Less than was approved: a subfolder went meanwhile.
    let approved = core.store().mailbox_delete_summary(projects).unwrap();
    state.lock().unwrap().remove("Projects/2026");
    let deleted = delete_mailbox_on(&core, account, &mut session, projects, &approved).await.unwrap();
    session.logout().await.unwrap();
    assert!(matches!(&deleted, MailboxDeletion::Deleted(folders) if folders.contains(&projects)), "{deleted:?}");
    assert_eq!(server_names(&state), ["INBOX", "Trash"]);
    assert_eq!(stored_names(&core, account), ["INBOX", "Trash"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_rule_made_for_an_empty_folder_and_an_uncounted_one_stop_its_delete() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let q1 = mailbox_named(&core, account, "Projects/2026/Q1").unwrap();
    let approved = core.store().mailbox_delete_summary(q1).unwrap();
    let on_server = server_names(&state);
    let mut session = session(addr).await;

    // The server does not say what is in it.
    let refuse = |status: bool, examine: Option<&'static str>| {
        let mut boxes = state.lock().unwrap();
        let folder = boxes.get_mut("Projects/2026/Q1").unwrap();
        (folder.refuse_status, folder.refuse_examine) = (status, examine);
    };
    refuse(true, Some("NO [NOPERM] no access"));
    let refused = delete_mailbox_on(&core, account, &mut session, q1, &approved).await.unwrap_err();
    assert_eq!(refusal(&refused), Some(FolderRefusal::Protected));
    refuse(false, None);

    rule_into(&core, account, q1);
    let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, q1, &approved).await.unwrap());
    session.logout().await.unwrap();
    assert_eq!((now.conversations, now.rules), (0, 1));
    assert_eq!(server_names(&state), on_server);
    assert!(!core.store().mailbox_admin_active(account), "every change let its guard go");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_that_became_special_since_the_last_sync_is_not_deleted() {
    // The folder and its new attributes: the one to delete, one below it,
    // one new to the store, and one a sync takes for the spam folder by its
    // name, as the server marks none.
    for (name, attributes) in [
        ("Projects", "\\Sent"),
        ("Projects/2026/Q1", "\\Archive"),
        ("Projects/Letters", "\\Drafts"),
        ("Projects/Spam", ""),
        ("Projects/Box", "\\Noselect \\Junk"),
    ] {
        let state = server('/');
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let projects = mailbox_named(&core, account, "Projects").unwrap();
        let approved = core.store().mailbox_delete_summary(projects).unwrap();
        state.lock().unwrap().entry(name.into()).or_insert_with(|| fake("", &[])).attributes = attributes.into();
        let on_server = server_names(&state);

        let mut session = session(addr).await;
        let refused = delete_mailbox_on(&core, account, &mut session, projects, &approved).await.unwrap_err();
        session.logout().await.unwrap();
        assert_eq!(refusal(&refused), Some(FolderRefusal::Protected), "{name}");
        assert_eq!(server_names(&state), on_server, "{name}: nothing was deleted");
        assert_eq!(mailbox_named(&core, account, "Projects"), Some(projects), "{name}");
    }
}

/// A server whose folders are separated by `/`, synced, on which "Quiet"
/// holds one message; `inside` are the messages of a "Quiet/Child", if any.
///
/// Returns the server, its address, the core with its directory and
/// account, and the id of "Quiet".
async fn synced_quiet(
    inside: Option<&[(u32, &str, &str)]>,
) -> (Mailboxes, std::net::SocketAddr, (tempfile::TempDir, Core, AccountId), MailboxId) {
    let state = server('/');
    state.lock().unwrap().insert("Quiet".into(), fake("", &[(1, "q1@x", "Quiet note")]));
    if let Some(messages) = inside {
        state.lock().unwrap().insert("Quiet/Child".into(), fake("", messages));
    }
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (dir, core, account) = core();
    sync(&core, account, addr).await;
    let quiet = mailbox_named(&core, account, "Quiet").unwrap();
    (state, addr, (dir, core, account), quiet)
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_that_is_below_only_with_the_servers_new_separator_is_not_deleted_unasked() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(None).await;
    let approved = core.store().mailbox_delete_summary(quiet).unwrap();
    assert_eq!((folder_ids(&approved), approved.conversations), (vec![quiet], 1));
    {
        let mut boxes = state.lock().unwrap();
        boxes.get_mut("INBOX").unwrap().delimiter = Some('.');
        boxes.insert("Quiet.Child".into(), fake("", &[(1, "c1@x", "Child note")]));
    }
    let on_server = server_names(&state);

    let mut session = session(addr).await;
    let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, quiet, &approved).await.unwrap());
    let child = mailbox_named(&core, account, "Quiet.Child").unwrap();
    assert_eq!((folder_ids(&now), now.conversations), (vec![quiet, child], 2));
    assert_eq!(now.subfolders, ["Child"]);
    assert_eq!(server_names(&state), on_server, "nothing was deleted");
    // The store follows the server at once, for the sidebar and the next question.
    assert_eq!(core.store().account_delimiter(account).unwrap(), Some('.'));
    assert_eq!(core.store().mailbox_delete_summary(quiet).unwrap().subfolders, ["Child"]);

    let deleted = delete_mailbox_on(&core, account, &mut session, quiet, &now).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(vec![quiet, child]));
    assert!(!server_names(&state).iter().any(|name| name.starts_with("Quiet")));
    assert!(!stored_names(&core, account).iter().any(|name| name.starts_with("Quiet")));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_that_is_no_longer_below_with_the_servers_new_separator_stays() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(Some(&[(1, "c1@x", "Child note")])).await;
    let child = mailbox_named(&core, account, "Quiet/Child").unwrap();
    let approved = core.store().mailbox_delete_summary(quiet).unwrap();
    assert_eq!((folder_ids(&approved), approved.conversations), (vec![quiet, child], 2));
    state.lock().unwrap().get_mut("INBOX").unwrap().delimiter = Some('.');
    let on_server = server_names(&state);

    // The question named a subfolder that is none any more.
    let mut session = session(addr).await;
    let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, quiet, &approved).await.unwrap());
    assert_eq!((folder_ids(&now), now.conversations), (vec![quiet], 1));
    assert_eq!(server_names(&state), on_server, "nothing was deleted");

    let deleted = delete_mailbox_on(&core, account, &mut session, quiet, &now).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(vec![quiet]));
    assert!(server_names(&state).contains(&"Quiet/Child".to_string()));
    assert_eq!(mailbox_named(&core, account, "Quiet/Child"), Some(child));
    assert_eq!(found(&core, "child"), ["Child note"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_new_separator_alone_does_not_stop_a_delete() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(None).await;
    state.lock().unwrap().get_mut("INBOX").unwrap().delimiter = Some('.');
    let mut session = session(addr).await;
    assert_eq!(delete_as_asked(&core, account, &mut session, quiet).await.unwrap(), [quiet]);
    session.logout().await.unwrap();
    assert!(!server_names(&state).contains(&"Quiet".to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn what_changes_here_while_the_server_is_asked_stops_a_delete() {
    /// What the user does meanwhile.
    #[derive(Debug, Clone, Copy)]
    enum Meanwhile {
        /// Makes a rule that files into the folder.
        Rule,
        /// Moves a message into the folder.
        Move,
    }
    for meanwhile in [Meanwhile::Rule, Meanwhile::Move] {
        let state = server('/');
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let inbox = mailbox_named(&core, account, "INBOX").unwrap();
        let q1 = mailbox_named(&core, account, "Projects/2026/Q1").unwrap();
        let approved = core.store().mailbox_delete_summary(q1).unwrap();
        // A message that is only waiting to be expunged makes the delete open the folder.
        let pause = Arc::new(tokio::sync::Barrier::new(2));
        {
            let mut boxes = state.lock().unwrap();
            let q1 = boxes.get_mut("Projects/2026/Q1").unwrap();
            *q1 = fake("", &[(1, "x1@x", "Thrown away")]);
            q1.messages.get_mut(&1).unwrap().flags = "\\Deleted".into();
            q1.examine_pause = Some(pause.clone());
        }
        let on_server = server_names(&state);

        let core = Arc::new(core);
        let deleting = tokio::spawn({
            let core = core.clone();
            async move {
                let mut session = session(addr).await;
                delete_mailbox_on(&core, account, &mut session, q1, &approved).await
            }
        });
        pause.wait().await;
        match meanwhile {
            Meanwhile::Rule => {
                rule_into(&core, account, q1);
            }
            Meanwhile::Move => {
                let messages = core.store().list_mailbox(inbox, 0, 10).unwrap();
                let lunch = messages.into_iter().find(|m| m.subject == "Lunch").unwrap();
                core.store().enqueue_move(inbox, lunch.doc_id, q1, i64::MAX / 4, 0).unwrap();
            }
        }
        pause.wait().await;
        let deletion = deleting.await.unwrap();

        match meanwhile {
            Meanwhile::Rule => {
                let now = more_than_approved(deletion.unwrap());
                assert_eq!((now.conversations, now.rules), (0, 1));
                let rules = core.store().rules(Some(account)).unwrap();
                assert_eq!(rules[0].actions, [RuleAction::MoveTo(Some(q1))], "the rule keeps its folder");
            }
            Meanwhile::Move => assert_eq!(refusal(&deletion.unwrap_err()), Some(FolderRefusal::Busy)),
        }
        assert_eq!(server_names(&state), on_server, "{meanwhile:?}: nothing was deleted");
        assert_eq!(mailbox_named(&core, account, "Projects/2026/Q1"), Some(q1), "{meanwhile:?}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_that_became_special_since_the_last_sync_is_not_renamed_or_moved() {
    for (name, attributes) in [("Projects", "\\Sent"), ("Projects/2026/Q1", "\\Archive"), ("Projects/Spam", "")] {
        let state = server('/');
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let projects = mailbox_named(&core, account, "Projects").unwrap();
        let old = mailbox_named(&core, account, "Projects 2025").unwrap();
        state.lock().unwrap().entry(name.into()).or_insert_with(|| fake("", &[])).attributes = attributes.into();
        let on_server = server_names(&state);

        let mut session = session(addr).await;
        let renamed = rename_mailbox_on(&core, account, &mut session, projects, "Clients").await.unwrap_err();
        assert_eq!(refusal(&renamed), Some(FolderRefusal::Protected), "{name}");
        // The first refusal stored the role; this one finds it out by itself.
        core.store().upsert_listed_mailbox(account, name, None, Some('/')).unwrap();
        let into = MoveParent::Mailbox(old);
        let moved = move_mailbox_on(&core, account, &mut session, projects, &into).await.unwrap_err();
        session.logout().await.unwrap();
        assert_eq!(refusal(&moved), Some(FolderRefusal::Protected), "{name}");
        assert_eq!(server_names(&state), on_server, "{name}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_rename_takes_the_folders_along_that_are_below_with_the_servers_new_separator() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(None).await;
    {
        let mut boxes = state.lock().unwrap();
        boxes.get_mut("INBOX").unwrap().delimiter = Some('.');
        boxes.insert("Quiet.Child".into(), fake("", &[(1, "c1@x", "Child note")]));
    }
    let mut session = session(addr).await;
    // The new separator cannot be part of a name.
    let refused = rename_mailbox_on(&core, account, &mut session, quiet, "Loud.Er").await.unwrap_err();
    assert_eq!(refusal(&refused), Some(FolderRefusal::NameInvalid(MailboxNameProblem::ContainsDelimiter('.'))));
    let renamed = rename_mailbox_on(&core, account, &mut session, quiet, "Loud").await.unwrap();
    session.logout().await.unwrap();
    assert_eq!((renamed.mailbox.id, renamed.mailbox.name.as_str()), (quiet, "Loud"));
    assert_eq!(mailbox_named(&core, account, "Quiet"), None);
    assert!(mailbox_named(&core, account, "Loud.Child").is_some());
    assert!(server_names(&state).contains(&"Loud.Child".to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_gone_from_the_server_takes_none_that_is_no_longer_below_it() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(Some(&[(1, "c1@x", "Child note")])).await;
    let child = mailbox_named(&core, account, "Quiet/Child").unwrap();
    let approved = core.store().mailbox_delete_summary(quiet).unwrap();
    {
        let mut boxes = state.lock().unwrap();
        boxes.get_mut("INBOX").unwrap().delimiter = Some('.');
        boxes.remove("Quiet");
    }
    let on_server = server_names(&state);

    // "Quiet/Child" is a folder at the top level now, and the question named it as a subfolder.
    let mut session = session(addr).await;
    let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, quiet, &approved).await.unwrap());
    assert_eq!(now.subfolders, Vec::<String>::new());
    assert_eq!(server_names(&state), on_server, "nothing was deleted");

    let deleted = delete_mailbox_on(&core, account, &mut session, quiet, &now).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(vec![quiet]));
    assert_eq!(server_names(&state), on_server, "it was gone there already");
    assert_eq!(mailbox_named(&core, account, "Quiet"), None);
    assert_eq!(mailbox_named(&core, account, "Quiet/Child"), Some(child));
    assert_eq!(found(&core, "child"), ["Child note"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn folders_below_one_that_is_gone_from_the_server_are_deleted_with_it() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    state.lock().unwrap().remove("Projects");
    let mut session = session(addr).await;
    assert_eq!(delete_as_asked(&core, account, &mut session, projects).await.unwrap().len(), 3);
    session.logout().await.unwrap();
    assert_eq!(server_names(&state), ["INBOX", "Projects 2025", "Trash"]);
    assert_eq!(stored_names(&core, account), ["INBOX", "Projects 2025", "Trash"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_special_container_keeps_the_folder_around_it_where_it_is() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();
    {
        let mut boxes = state.lock().unwrap();
        boxes.insert("Projects/Box".into(), fake("\\Noselect \\Sent", &[]));
        boxes.insert("Projects/Box/Mail".into(), fake("", &[(1, "s1@x", "Sent note")]));
    }
    let on_server = server_names(&state);
    let mut session = session(addr).await;
    let renamed = rename_mailbox_on(&core, account, &mut session, projects, "Clients").await.unwrap_err();
    assert_eq!(refusal(&renamed), Some(FolderRefusal::Protected));
    let moved = move_mailbox_on(&core, account, &mut session, projects, &MoveParent::Mailbox(old)).await.unwrap_err();
    assert_eq!(refusal(&moved), Some(FolderRefusal::Protected));
    let deleted = delete_as_asked(&core, account, &mut session, projects).await.unwrap_err();
    assert_eq!(refusal(&deleted), Some(FolderRefusal::Protected));
    session.logout().await.unwrap();
    assert_eq!(server_names(&state), on_server);
    assert_eq!(mailbox_named(&core, account, "Projects"), Some(projects));
}

/// Whether an error says that a folder is not there.
fn is_not_found(error: &SyncError) -> bool {
    matches!(error, SyncError::Core(CoreError::Store(rimu_store::StoreError::NotFound(_))))
}

#[tokio::test(flavor = "multi_thread")]
async fn nothing_moves_into_a_folder_or_is_one_that_the_server_no_longer_has() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    let year = mailbox_named(&core, account, "Projects/2026").unwrap();
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();
    // Another device renames the destination.
    {
        let mut boxes = state.lock().unwrap();
        let plans = boxes.remove("Projects 2025").unwrap();
        boxes.insert("Clients".into(), plans);
    }
    let on_server = server_names(&state);
    let mut session = session(addr).await;
    let moved = move_mailbox_on(&core, account, &mut session, year, &MoveParent::Mailbox(old)).await.unwrap_err();
    assert!(is_not_found(&moved), "{moved:?}");
    assert_eq!(server_names(&state), on_server);
    assert_eq!(mailbox_named(&core, account, "Projects/2026"), Some(year));

    // The folder itself went, with others still below its name.
    state.lock().unwrap().remove("Projects");
    let on_server = server_names(&state);
    let renamed = rename_mailbox_on(&core, account, &mut session, projects, "Suppliers").await.unwrap_err();
    assert!(is_not_found(&renamed), "{renamed:?}");
    let moved = move_mailbox_on(&core, account, &mut session, projects, &MoveParent::Named("Clients".into())).await;
    assert!(is_not_found(&moved.unwrap_err()));
    assert_eq!(server_names(&state), on_server);

    // A place that is no folder is fine when it is meant as a path.
    let into = MoveParent::Named("Projects 2025".into());
    let moved = move_mailbox_on(&core, account, &mut session, year, &into).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!((moved.mailbox.id, moved.mailbox.name.as_str()), (year, "Projects 2025/2026"));
    assert!(server_names(&state).contains(&"Projects 2025/2026/Q1".to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_destination_that_is_only_a_container_by_now_is_used_with_its_new_separator() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();
    let trash = mailbox_named(&core, account, "Trash").unwrap();
    let quarter = mailbox_named(&core, account, "Projects/2026/Q1").unwrap();
    {
        let mut boxes = state.lock().unwrap();
        boxes.get_mut("INBOX").unwrap().delimiter = Some('.');
        boxes.insert("Projects 2025".into(), fake("\\Noselect", &[]));
        boxes.insert("Trash".into(), fake("\\Noselect", &[]));
        boxes.remove("Projects/2026/Q1");
        boxes.insert("Notes".into(), fake("", &[]));
    }
    let mut session = session(addr).await;
    let refused = move_mailbox_on(&core, account, &mut session, quarter, &MoveParent::Mailbox(trash)).await;
    assert!(is_not_found(&refused.unwrap_err()));
    let kept = core.store().mailbox(trash).unwrap();
    assert_eq!((kept.role, kept.delimiter), (Some(MailboxRole::Trash), Some('.')), "only its separator is new");
    let notes = mailbox_named(&core, account, "Notes").unwrap();
    let moved = move_mailbox_on(&core, account, &mut session, notes, &MoveParent::Mailbox(old)).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(moved.mailbox.name, "Projects 2025.Notes");
    assert!(server_names(&state).contains(&"Projects 2025.Notes".to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_is_created_inside_the_parent_the_server_has_now() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    let mut session = session(addr).await;

    state.lock().unwrap().remove("Projects 2025");
    let on_server = server_names(&state);
    let created = create_mailbox_in_on(&core, account, &mut session, Some(old), "Bills").await.unwrap_err();
    assert!(is_not_found(&created), "{created:?}");
    assert_eq!(server_names(&state), on_server);
    assert_eq!(mailbox_named(&core, account, "Projects 2025/Bills"), None);
    assert!(!core.store().mailbox_admin_active(account));

    // The server separates folders differently by now.
    state.lock().unwrap().get_mut("INBOX").unwrap().delimiter = Some('.');
    let refused = create_mailbox_in_on(&core, account, &mut session, Some(projects), "a.b").await.unwrap_err();
    assert_eq!(refusal(&refused), Some(FolderRefusal::NameInvalid(MailboxNameProblem::ContainsDelimiter('.'))));
    let bills = create_mailbox_in_on(&core, account, &mut session, Some(projects), "Bills").await.unwrap();
    session.logout().await.unwrap();
    assert_eq!((bills.name.as_str(), bills.delimiter), ("Projects.Bills", Some('.')));
    assert!(server_names(&state).contains(&"Projects.Bills".to_string()));
}

/// Put another mailbox in the place of one on the server: its own number,
/// and its own message.
fn replace(state: &Mailboxes, name: &str) {
    let mut other = fake("", &[(1, "z1@x", "Unrelated")]);
    other.uidvalidity = 99;
    state.lock().unwrap().insert(name.into(), other);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_mailbox_that_took_the_place_of_an_approved_one_is_not_deleted_unasked() {
    // Before a sync knows it, after one, on a server that does not answer
    // STATUS, and with only a subfolder replaced.
    for (synced, refuses_status, name) in
        [(false, false, "Quiet"), (true, false, "Quiet"), (false, true, "Quiet"), (false, false, "Quiet/Child")]
    {
        let case = format!("{synced} {refuses_status} {name}");
        let (state, addr, (_dir, core, account), quiet) = synced_quiet(Some(&[(1, "c1@x", "Child note")])).await;
        let approved = core.store().mailbox_delete_summary(quiet).unwrap();
        replace(&state, name);
        if synced {
            sync(&core, account, addr).await;
            assert_eq!(mailbox_named(&core, account, "Quiet"), Some(quiet), "the same local folder");
        }
        state.lock().unwrap().get_mut(name).unwrap().refuse_status = refuses_status;
        let on_server = server_names(&state);

        let mut session = session(addr).await;
        let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, quiet, &approved).await.unwrap());
        assert_eq!(server_names(&state), on_server, "{case}: nothing was deleted");
        assert_eq!((folder_ids(&now), now.conversations), (folder_ids(&approved), 2), "{case}");
        // Approved as it is now, it goes.
        let deleted = delete_mailbox_on(&core, account, &mut session, quiet, &now).await.unwrap();
        session.logout().await.unwrap();
        assert_eq!(deleted, MailboxDeletion::Deleted(folder_ids(&now)), "{case}");
        assert!(!server_names(&state).iter().any(|name| name.starts_with("Quiet")), "{case}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_mailbox_replaced_while_the_server_is_asked_is_not_deleted() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(Some(&[(1, "c1@x", "Child note")])).await;
    // Nothing in them but messages waiting to be expunged, so they are opened.
    let pause = Arc::new(tokio::sync::Barrier::new(2));
    for name in ["Quiet", "Quiet/Child"] {
        let mut boxes = state.lock().unwrap();
        boxes.get_mut(name).unwrap().messages.get_mut(&1).unwrap().flags = "\\Deleted".into();
    }
    sync(&core, account, addr).await;
    let approved = core.store().mailbox_delete_summary(quiet).unwrap();
    assert_eq!(approved.conversations, 0);
    state.lock().unwrap().get_mut("Quiet/Child").unwrap().examine_pause = Some(pause.clone());

    let core = Arc::new(core);
    let deleting = tokio::spawn({
        let core = core.clone();
        async move {
            let mut session = session(addr).await;
            delete_mailbox_on(&core, account, &mut session, quiet, &approved).await
        }
    });
    // The server has answered for "Quiet" and is asked about the one below it.
    pause.wait().await;
    let mut other = fake("", &[]);
    other.uidvalidity = 99;
    {
        let mut boxes = state.lock().unwrap();
        boxes.insert("Quiet".into(), other);
        boxes.get_mut("Quiet/Child").unwrap().examine_pause = None;
    }
    sync(&core, account, addr).await;
    pause.wait().await;
    more_than_approved(deleting.await.unwrap().unwrap());
    assert!(server_names(&state).contains(&"Quiet".to_string()));
}

#[tokio::test(flavor = "multi_thread")]
async fn mail_in_a_folder_never_synced_is_not_deleted_unasked() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(None).await;
    let mut session = session(addr).await;
    let inside = create_mailbox_in_on(&core, account, &mut session, Some(quiet), "New").await.unwrap();
    let approved = core.store().mailbox_delete_summary(quiet).unwrap();
    assert_eq!((folder_ids(&approved), approved.conversations), (vec![quiet, inside.id], 1));
    state.lock().unwrap().insert("Quiet/New".into(), fake("", &[(1, "n1@x", "Just in")]));

    let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, quiet, &approved).await.unwrap());
    assert_eq!((folder_ids(&now), now.conversations), (vec![quiet, inside.id], 2));
    let deleted = delete_mailbox_on(&core, account, &mut session, quiet, &now).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(vec![quiet, inside.id]));
}

/// Put a mailbox with some messages in the place of one on the server.
fn put(state: &Mailboxes, name: &str, uidvalidity: u32, messages: &[(u32, &str, &str)]) {
    let mut other = fake("", messages);
    other.uidvalidity = uidvalidity;
    state.lock().unwrap().insert(name.into(), other);
}

/// The UIDVALIDITY the store has for a folder.
fn stored_number(core: &Core, folder: MailboxId) -> Option<u32> {
    core.store().mailbox(folder).unwrap().uidvalidity
}

#[tokio::test(flavor = "multi_thread")]
async fn a_late_answer_to_a_sync_does_not_hide_a_newer_mailbox_from_a_delete() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(Some(&[])).await;
    let core = Arc::new(core);
    let first = core.store().mailbox_delete_summary(quiet).unwrap();
    put(&state, "Quiet", 99, &[(1, "z1@x", "Unrelated")]);
    let mut asking = session(addr).await;
    let approved = more_than_approved(delete_mailbox_on(&core, account, &mut asking, quiet, &first).await.unwrap());
    assert_eq!(approved.folders[0].uidvalidity, Some(99));

    // A sync's answer for 99 is on its way while 100 takes the place.
    let answer = Arc::new(tokio::sync::Barrier::new(2));
    state.lock().unwrap().get_mut("Quiet").unwrap().examine_answer_pause = Some(answer.clone());
    let syncing = tokio::spawn({
        let core = core.clone();
        async move { sync(&core, account, addr).await }
    });
    answer.wait().await;
    put(&state, "Quiet", 100, &[(1, "n1@x", "Newer")]);
    let pause = Arc::new(tokio::sync::Barrier::new(2));
    {
        let mut boxes = state.lock().unwrap();
        let child = boxes.get_mut("Quiet/Child").unwrap();
        (child.refuse_status, child.examine_pause) = (true, Some(pause.clone()));
    }
    let deleting = tokio::spawn({
        let core = core.clone();
        async move {
            let mut session = session(addr).await;
            delete_mailbox_on(&core, account, &mut session, quiet, &approved).await
        }
    });
    // The server has said 100, and the store gets 99 before the delete goes on.
    pause.wait().await;
    state.lock().unwrap().get_mut("Quiet/Child").unwrap().examine_pause = None;
    answer.wait().await;
    syncing.await.unwrap();
    assert_eq!(stored_number(&core, quiet), Some(99));
    let on_server = server_names(&state);
    pause.wait().await;

    let now = more_than_approved(deleting.await.unwrap().unwrap());
    assert_eq!(server_names(&state), on_server, "nothing was deleted");
    assert_eq!((now.folders[0].uidvalidity, now.conversations), (Some(100), 1));
    // The store stays behind, and what the server has now can be approved.
    let deleted = delete_mailbox_on(&core, account, &mut asking, quiet, &now).await.unwrap();
    asking.logout().await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(folder_ids(&now)));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_delete_during_which_the_store_never_settles_asks_and_can_be_approved_later() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(Some(&[])).await;
    let core = Arc::new(core);
    let approved = core.store().mailbox_delete_summary(quiet).unwrap();
    let pause = Arc::new(tokio::sync::Barrier::new(2));
    {
        let mut boxes = state.lock().unwrap();
        let child = boxes.get_mut("Quiet/Child").unwrap();
        (child.refuse_status, child.examine_pause) = (true, Some(pause.clone()));
    }
    let deleting = tokio::spawn({
        let core = core.clone();
        async move {
            let mut session = session(addr).await;
            delete_mailbox_on(&core, account, &mut session, quiet, &approved).await
        }
    });
    // Every time the server is asked, a sync records another mailbox.
    for number in [50, 51, 52] {
        pause.wait().await;
        let cursor = SyncCursor { uidvalidity: Some(number), uidnext: Some(2), highestmodseq: None };
        core.store().set_sync_cursor(quiet, cursor).unwrap();
        pause.wait().await;
    }
    let now = more_than_approved(deleting.await.unwrap().unwrap());
    assert_eq!(now.folders[0].uidvalidity, Some(1), "the server's");
    assert!(server_names(&state).contains(&"Quiet".to_string()));

    state.lock().unwrap().get_mut("Quiet/Child").unwrap().examine_pause = None;
    let mut session = session(addr).await;
    let deleted = delete_mailbox_on(&core, account, &mut session, quiet, &now).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(folder_ids(&now)));
}

/// A message that answers another one, so both are one conversation.
fn reply(id: &str, to: &str) -> FakeMessage {
    let raw =
        [format!("In-Reply-To: <{to}>\r\nReferences: <{to}>\r\n").into_bytes(), raw(id, "Re: Quiet note")].concat();
    FakeMessage { flags: String::new(), raw, gmail_id: None }
}

#[tokio::test(flavor = "multi_thread")]
async fn the_mail_of_a_mailbox_that_is_gone_does_not_count_for_the_one_in_its_place() {
    // One conversation of two messages; the one below holds part of it, or nothing.
    for (inside, expected) in [(None, 2), (Some(reply("q3@x", "q1@x")), 3)] {
        let state = server('/');
        let mut quiet = fake("", &[(1, "q1@x", "Quiet note")]);
        quiet.messages.insert(2, reply("q2@x", "q1@x"));
        let mut child = fake("", &[]);
        child.messages.extend(inside.map(|message| (1, message)));
        state.lock().unwrap().extend([("Quiet".to_string(), quiet), ("Quiet/Child".to_string(), child)]);
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let quiet = mailbox_named(&core, account, "Quiet").unwrap();
        let approved = core.store().mailbox_delete_summary(quiet).unwrap();
        assert_eq!(approved.conversations, 1);

        put(&state, "Quiet", 99, &[(1, "z1@x", "Unrelated"), (2, "z2@x", "Another")]);
        let mut session = session(addr).await;
        let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, quiet, &approved).await.unwrap());
        assert_eq!((now.folders[0].uidvalidity, now.conversations), (Some(99), expected));

        // The same count, when it asks again for another reason, before a sync and after one.
        rule_into(&core, account, quiet);
        let again = more_than_approved(delete_mailbox_on(&core, account, &mut session, quiet, &now).await.unwrap());
        assert_eq!((again.conversations, again.rules), (expected, 1));
        sync(&core, account, addr).await;
        assert_eq!(core.store().mailbox_delete_summary(quiet).unwrap(), again);

        // Mail that arrives in what was approved with mail asks nothing.
        put(&state, "Quiet", 99, &[(1, "z1@x", "Unrelated"), (2, "z2@x", "Another"), (3, "z3@x", "New")]);
        let deleted = delete_mailbox_on(&core, account, &mut session, quiet, &again).await.unwrap();
        session.logout().await.unwrap();
        assert_eq!(deleted, MailboxDeletion::Deleted(folder_ids(&now)));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_empty_mailbox_in_the_place_of_one_with_mail_counts_as_empty() {
    let (state, addr, (_dir, core, account), quiet) = synced_quiet(None).await;
    let approved = core.store().mailbox_delete_summary(quiet).unwrap();
    put(&state, "Quiet", 99, &[]);
    let mut session = session(addr).await;
    let now = more_than_approved(delete_mailbox_on(&core, account, &mut session, quiet, &approved).await.unwrap());
    assert_eq!(now.conversations, 0);
    // Mail that arrives in it asks, though the store has as much of the one before.
    put(&state, "Quiet", 99, &[(1, "z1@x", "Unrelated")]);
    let filled = more_than_approved(delete_mailbox_on(&core, account, &mut session, quiet, &now).await.unwrap());
    assert_eq!(filled.conversations, 1);
    let deleted = delete_mailbox_on(&core, account, &mut session, quiet, &filled).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(deleted, MailboxDeletion::Deleted(vec![quiet]));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_sync_passes_while_a_folder_change_waits_for_another() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let year = mailbox_named(&core, account, "Projects/2026").unwrap();
    let old = mailbox_named(&core, account, "Projects 2025").unwrap();

    let core = Arc::new(core);
    let pause = hold_next_folder_command(&state);
    let rename = |mailbox: MailboxId, name: &'static str| {
        let core = core.clone();
        tokio::spawn(async move {
            let mut session = session(addr).await;
            rename_mailbox_on(&core, account, &mut session, mailbox, name).await
        })
    };
    let first = rename(old, "Clients");
    pause.wait().await;
    let second = rename(year, "2027");
    let passed = tokio::time::timeout(std::time::Duration::from_secs(20), sync(&core, account, addr)).await;
    assert_eq!(passed.expect("the pass does not wait").mailboxes_retired, 0);
    assert!(!second.is_finished());
    answer_first(&pause, second).await.unwrap();
    first.await.unwrap().unwrap();
    assert_eq!(stored_names(&core, account), server_names(&state));
    assert_eq!(sync(&core, account, addr).await, quiet(6));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_delete_removes_the_subfolders_deepest_first_and_retires_them() {
    for delimiter in ['/', '.'] {
        let d = delimiter;
        let state = server(d);
        let addr = fake_imap::start(state.clone(), PASSWORD).await;
        let (_dir, core, account) = core();
        sync(&core, account, addr).await;
        let projects = mailbox_named(&core, account, "Projects").unwrap();
        let year = mailbox_named(&core, account, &format!("Projects{d}2026")).unwrap();
        rule_into(&core, account, year);
        let unrelated = mailbox_named(&core, account, "Projects 2025").unwrap();
        rule_into(&core, account, unrelated);

        let summary = core.store().mailbox_delete_summary(projects).unwrap();
        assert_eq!(summary.conversations, 2, "{d}");
        assert_eq!(summary.subfolders, ["2026".to_string(), format!("2026{d}Q1")], "{d}");
        assert_eq!(summary.rules, 1, "{d}");

        let mut session = session(addr).await;
        let retired = delete_as_asked(&core, account, &mut session, projects).await.unwrap();
        session.logout().await.unwrap();

        // The fake server refuses a folder with others below it, so this
        // also shows the order.
        assert_eq!(retired.len(), 3, "{d}");
        assert_eq!(server_names(&state), ["INBOX", "Projects 2025", "Trash"], "{d}");
        assert_eq!(stored_names(&core, account), ["INBOX", "Projects 2025", "Trash"], "{d}");
        assert_eq!(core.store().recount_counts().unwrap(), 0, "{d}");
        assert_eq!(core.store().role_counts(&[MailboxRole::Inbox]).unwrap(), (2, 2), "{d}");
        let rules = core.store().rules(Some(account)).unwrap();
        let targets: Vec<Vec<RuleAction>> = rules.into_iter().map(|rule| rule.actions).collect();
        assert_eq!(targets, [vec![RuleAction::MoveTo(None)], vec![RuleAction::MoveTo(Some(unrelated))]], "{d}");

        // The message only the deleted folder held goes with the next pass;
        // the one also in the Inbox stays. Nothing is downloaded.
        let report = sync(&core, account, addr).await;
        assert_eq!(report, SyncReport { mailboxes: 3, deleted_messages: 1, ..Default::default() }, "{d}");
        assert!(found(&core, "kickoff").is_empty());
        assert_eq!(found(&core, "yearly"), ["Yearly report"]);
        assert_eq!(sync(&core, account, addr).await, quiet(3), "{d}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_the_server_no_longer_has_is_deleted_locally_all_the_same() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    {
        let mut boxes = state.lock().unwrap();
        boxes.remove("Projects/2026/Q1");
        boxes.remove("Projects/2026");
        boxes.remove("Projects");
    }
    let mut session = session(addr).await;
    let retired = delete_as_asked(&core, account, &mut session, projects).await.unwrap();
    session.logout().await.unwrap();
    assert_eq!(retired.len(), 3);
    assert_eq!(stored_names(&core, account), ["INBOX", "Projects 2025", "Trash"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_sync_that_listed_before_a_delete_does_not_bring_the_folders_back() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();

    let pause = Arc::new(tokio::sync::Barrier::new(2));
    state.lock().unwrap().get_mut("INBOX").unwrap().list_pause = Some(pause.clone());
    let core = Arc::new(core);
    let syncing = {
        let core = core.clone();
        tokio::spawn(async move { sync(&core, account, addr).await })
    };
    pause.wait().await;
    // The pass has its names; the delete lists the folders itself, unpaused.
    state.lock().unwrap().get_mut("INBOX").unwrap().list_pause = None;
    let mut session = session(addr).await;
    delete_as_asked(&core, account, &mut session, projects).await.unwrap();
    session.logout().await.unwrap();
    pause.wait().await;
    let report = syncing.await.unwrap();

    assert_eq!(report.mailboxes, 3, "the deleted folders are neither added again nor opened: {report:?}");
    assert_eq!(stored_names(&core, account), ["INBOX", "Projects 2025", "Trash"]);
    assert_eq!(core.store().recount_counts().unwrap(), 0);
    let next = sync(&core, account, addr).await;
    assert_eq!((next.mailboxes, next.mailboxes_retired, next.downloaded), (3, 0, 0), "{next:?}");
    assert_eq!(sync(&core, account, addr).await, quiet(3));
}

/// The highest id among an account's stored mailboxes.
fn highest_id(core: &Core, account: AccountId) -> MailboxId {
    core.store().mailboxes(account).unwrap().into_iter().map(|m| m.id).max().unwrap()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_new_folder_never_gets_the_id_of_a_deleted_one() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let mut issued = highest_id(&core, account);
    let mut session = session(addr).await;

    // The newest folder goes, and the next one made gets a new id.
    let receipts = create_mailbox_in_on(&core, account, &mut session, None, "Receipts").await.unwrap();
    assert!(receipts.id > issued, "{:?} after {issued:?}", receipts.id);
    issued = receipts.id;
    delete_as_asked(&core, account, &mut session, receipts.id).await.unwrap();
    let invoices = create_mailbox_in_on(&core, account, &mut session, None, "Invoices").await.unwrap();
    assert!(invoices.id > issued, "{:?} after {issued:?}", invoices.id);
    issued = invoices.id;

    // Every folder of the user's own goes; only the special ones stay.
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    let lookalike = mailbox_named(&core, account, "Projects 2025").unwrap();
    for folder in [projects, lookalike, invoices.id] {
        delete_as_asked(&core, account, &mut session, folder).await.unwrap();
    }
    assert_eq!(stored_names(&core, account), ["INBOX", "Trash"]);
    let year = mailbox_named(&core, account, "INBOX").unwrap();
    let inside = create_mailbox_in_on(&core, account, &mut session, Some(year), "Kept").await.unwrap();
    assert!(inside.id > issued, "{:?} after {issued:?}", inside.id);
    issued = inside.id;
    delete_as_asked(&core, account, &mut session, inside.id).await.unwrap();
    session.logout().await.unwrap();

    // A folder made elsewhere comes in through the sync's listing.
    state.lock().unwrap().insert("Made elsewhere".to_string(), fake("", &[(1, "e1@x", "Elsewhere")]));
    sync(&core, account, addr).await;
    let listed = mailbox_named(&core, account, "Made elsewhere").unwrap();
    assert!(listed > issued, "{listed:?} after {issued:?}");
    assert_eq!(core.store().mailbox_counts(listed).unwrap(), (1, 1));
    assert_eq!(core.store().recount_counts().unwrap(), 0);
}

/// A Gmail-like server: the Inbox, Gmail's container with All Mail and the
/// labels "Projects", "Projects/Alpha", "Clients" and "Счета". It compares
/// names exactly until a test sets `case_insensitive_names`, so a name the
/// store fails to refuse is created and shows.
fn gmail_server() -> Mailboxes {
    let mut boxes = BTreeMap::new();
    boxes.insert("INBOX".to_string(), fake("", &[]));
    boxes.insert("[Gmail]".to_string(), fake("\\Noselect \\HasChildren", &[]));
    boxes.insert("[Gmail]/All Mail".to_string(), fake("\\All", &[]));
    boxes.insert("Projects".to_string(), fake("\\HasChildren", &[]));
    boxes.insert("Projects/Alpha".to_string(), fake("", &[]));
    boxes.insert("Clients".to_string(), fake("", &[]));
    boxes.insert(encode_mailbox_name("Счета"), fake("", &[]));
    Arc::new(Mutex::new(boxes))
}

#[tokio::test(flavor = "multi_thread")]
async fn on_gmail_a_name_in_another_letter_case_is_taken() {
    let state = gmail_server();
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    let clients = mailbox_named(&core, account, "Clients").unwrap();
    let before = server_names(&state);
    let mut session = session(addr).await;

    for name in ["projects", "PROJECTS", "сЧЕТА", "inbox", "Inbox"] {
        let created = create_mailbox_in_on(&core, account, &mut session, None, name).await.unwrap_err();
        assert_eq!(refusal(&created), Some(FolderRefusal::Exists), "{name}");
    }
    let created = create_mailbox_in_on(&core, account, &mut session, Some(projects), "ALPHA").await.unwrap_err();
    assert_eq!(refusal(&created), Some(FolderRefusal::Exists));
    let renamed = rename_mailbox_on(&core, account, &mut session, clients, "projects").await.unwrap_err();
    assert_eq!(refusal(&renamed), Some(FolderRefusal::Exists));
    assert_eq!(server_names(&state), before, "refused before anything was sent");

    // A label's own name in another case is not taken by itself or by the
    // labels inside it; the server decides.
    let recased = rename_mailbox_on(&core, account, &mut session, projects, "projects").await.unwrap();
    assert_eq!((recased.mailbox.id, recased.mailbox.name.as_str()), (projects, "projects"));
    assert!(server_names(&state).contains(&"projects/Alpha".to_string()), "{:?}", server_names(&state));
    assert!(mailbox_named(&core, account, "projects/Alpha").is_some());

    // A label the store does not know yet: the server's ALREADYEXISTS.
    {
        let mut boxes = state.lock().unwrap();
        boxes.get_mut("INBOX").unwrap().case_insensitive_names = true;
        boxes.insert("Hidden".to_string(), fake("", &[]));
    }
    let created = create_mailbox_in_on(&core, account, &mut session, None, "hidden").await.unwrap_err();
    assert_eq!(refusal(&created), Some(FolderRefusal::Exists));
    assert_eq!(mailbox_named(&core, account, "hidden"), None);
    session.logout().await.unwrap();
}

#[tokio::test(flavor = "multi_thread")]
async fn elsewhere_letter_case_makes_another_name_except_for_the_inbox() {
    let state = server('/');
    let addr = fake_imap::start(state.clone(), PASSWORD).await;
    let (_dir, core, account) = core();
    sync(&core, account, addr).await;
    let mut session = session(addr).await;

    for name in ["inbox", "Inbox", "INBOX"] {
        let created = create_mailbox_in_on(&core, account, &mut session, None, name).await.unwrap_err();
        assert_eq!(refusal(&created), Some(FolderRefusal::Exists), "{name}");
    }
    let lower = create_mailbox_in_on(&core, account, &mut session, None, "projects").await.unwrap();
    assert_eq!(lower.name, "projects");
    assert!(server_names(&state).contains(&"projects".to_string()));
    // "inbox" below another folder is an ordinary name.
    let projects = mailbox_named(&core, account, "Projects").unwrap();
    let inside = create_mailbox_in_on(&core, account, &mut session, Some(projects), "inbox").await.unwrap();
    assert_eq!(inside.name, "Projects/inbox");

    // A host that only ends in Gmail's letters is not Gmail: the exact
    // comparison stays, and a folder may go inside a role folder.
    core.store().set_imap_server(account, "imap.notgmail.com", 993).unwrap();
    let lower = create_mailbox_in_on(&core, account, &mut session, None, "projects 2025").await.unwrap();
    assert_eq!(lower.name, "projects 2025");
    let inbox = mailbox_named(&core, account, "INBOX").unwrap();
    let receipts = create_mailbox_in_on(&core, account, &mut session, Some(inbox), "Receipts").await.unwrap();
    assert_eq!(receipts.name, "INBOX/Receipts");

    // The same account read as Gmail by its server's host compares without case.
    core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
    let created = create_mailbox_in_on(&core, account, &mut session, None, "PROJECTS 2025").await.unwrap_err();
    assert_eq!(refusal(&created), Some(FolderRefusal::Exists));
    session.logout().await.unwrap();
}
