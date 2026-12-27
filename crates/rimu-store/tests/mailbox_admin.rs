//! Folder management in the store: delimiters, the listing guard, the
//! local half of a rename and what a delete would take.

use std::future::Future;

use rimu_model::ParsedMessage;
use rimu_store::{
    AccountId, Flags, FolderToDelete, ListedMailbox, Location, MailboxDeleteSummary, MailboxId, MailboxRole,
    RuleAction, RuleCondition, RuleDraft, RuleField, RuleTest, SavedSearchSort, Store,
};

/// A store with one account, its Inbox and the folders "Projects",
/// "Projects/2026", "Projects/2026/Q1" and "Projects 2025" (all with "/").
struct Fixture {
    /// Keeps the store's directory alive.
    _dir: tempfile::TempDir,
    /// The store.
    store: Store,
    /// The account.
    account: AccountId,
    /// Its Inbox.
    inbox: MailboxId,
    /// "Projects".
    projects: MailboxId,
    /// "Projects/2026".
    year: MailboxId,
    /// "Projects/2026/Q1".
    quarter: MailboxId,
    /// "Projects 2025", a sibling whose name only starts the same.
    lookalike: MailboxId,
}

/// Open the fixture's store.
fn fixture() -> Fixture {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let up =
        |name: &str, role: Option<MailboxRole>| store.upsert_listed_mailbox(account, name, role, Some('/')).unwrap();
    let inbox = up("INBOX", Some(MailboxRole::Inbox));
    let projects = up("Projects", None);
    let year = up("Projects/2026", None);
    let quarter = up("Projects/2026/Q1", None);
    let lookalike = up("Projects 2025", None);
    Fixture { _dir: dir, store, account, inbox, projects, year, quarter, lookalike }
}

/// Store a message in a mailbox.
fn put(store: &Store, mailbox: MailboxId, uid: u32, id: &str) -> u64 {
    let parsed = ParsedMessage { message_id: id.to_string(), date: Some(100), ..Default::default() };
    let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
    store.ingest(&location, id.as_bytes(), &parsed).unwrap().doc_id
}

/// The stored names of an account's mailboxes, by name.
fn names(store: &Store, account: AccountId) -> Vec<String> {
    store.mailboxes(account).unwrap().into_iter().map(|m| m.name).collect()
}

#[test]
fn the_delimiter_is_stored_from_the_listing_and_followed_when_it_changes() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    // A row from before the column (or made by a create) has none.
    let work = store.upsert_mailbox(account, "Work", None).unwrap();
    assert_eq!(store.mailbox(work).unwrap().delimiter, None);
    assert_eq!(store.account_delimiter(account).unwrap(), None);

    assert_eq!(store.upsert_listed_mailbox(account, "Work", None, Some('.')).unwrap(), work);
    assert_eq!(store.mailbox(work).unwrap().delimiter, Some('.'));
    assert_eq!(store.account_delimiter(account).unwrap(), Some('.'), "the most common one");
    // A plain upsert leaves it alone.
    store.upsert_mailbox(account, "Work", None).unwrap();
    assert_eq!(store.mailbox(work).unwrap().delimiter, Some('.'));

    // The Inbox's delimiter wins over the most common one.
    store.upsert_listed_mailbox(account, "A", None, Some('.')).unwrap();
    store.upsert_listed_mailbox(account, "INBOX", Some(MailboxRole::Inbox), Some('/')).unwrap();
    assert_eq!(store.account_delimiter(account).unwrap(), Some('/'));
    // The server changed it: the next listing says so.
    store.upsert_listed_mailbox(account, "Work", None, Some('/')).unwrap();
    assert_eq!(store.mailbox(work).unwrap().delimiter, Some('/'));
}

#[test]
fn a_listing_read_across_a_folder_change_retires_and_adds_nothing() {
    let f = fixture();
    let listed = |names: &[&'static str]| -> Vec<ListedMailbox<'static>> {
        names.iter().map(|name| ListedMailbox { name, role: None, delimiter: Some('.') }).collect()
    };

    // A pass that read its mailboxes before a change began, applied while it
    // is under way: nothing retired, nothing added, existing rows updated.
    let seen = f.store.mailbox_admin_epoch(f.account);
    let guard = f.store.begin_mailbox_admin(f.account);
    assert!(f.store.mailbox_admin_active(f.account));
    let applied = f.store.apply_listing(f.account, seen, &[f.lookalike], &listed(&["Projects", "Clients"])).unwrap();
    assert!(applied.stale);
    assert_eq!(applied.retired, []);
    assert_eq!(applied.mailboxes, [Some(f.projects), None], "the new name is not added");
    assert_eq!(f.store.mailbox(f.projects).unwrap().delimiter, Some('.'), "a known row is updated");
    assert_eq!(f.store.mailbox(f.lookalike).unwrap().id, f.lookalike, "not retired");

    // Read during the change, applied after it: still stale.
    let during = f.store.mailbox_admin_epoch(f.account);
    drop(guard);
    assert!(!f.store.mailbox_admin_active(f.account));
    assert!(f.store.apply_listing(f.account, during, &[f.lookalike], &listed(&["Clients"])).unwrap().stale);
    // Read before, applied after: stale.
    assert!(f.store.apply_listing(f.account, seen, &[f.lookalike], &listed(&["Clients"])).unwrap().stale);
    assert!(names(&f.store, f.account).contains(&"Projects 2025".to_string()));
    assert!(!names(&f.store, f.account).contains(&"Clients".to_string()));

    // A pass that read after the change is complete.
    let after = f.store.mailbox_admin_epoch(f.account);
    let applied = f.store.apply_listing(f.account, after, &[f.lookalike], &listed(&["Clients"])).unwrap();
    assert!(!applied.stale);
    assert_eq!(applied.retired, [f.lookalike]);
    assert!(applied.mailboxes[0].is_some());
    assert!(names(&f.store, f.account).contains(&"Clients".to_string()));
    // Another account's changes do not matter.
    let other = f.store.add_account("other@example.com", "Other").unwrap();
    let _elsewhere = f.store.begin_mailbox_admin(other);
    let now = f.store.mailbox_admin_epoch(f.account);
    assert!(!f.store.apply_listing(f.account, now, &[], &listed(&["Clients"])).unwrap().stale);
}

#[test]
fn a_rename_moves_the_folder_and_its_subfolders_and_keeps_their_mail_rules_and_counts() {
    let f = fixture();
    let a = put(&f.store, f.projects, 1, "a@x");
    put(&f.store, f.quarter, 1, "b@x");
    put(&f.store, f.lookalike, 1, "c@x");
    let rule = f
        .store
        .create_rule(&RuleDraft {
            account: f.account,
            name: "File".into(),
            enabled: true,
            mode: rimu_store::MatchMode::All,
            conditions: vec![RuleCondition { field: RuleField::Subject, test: RuleTest::Contains, text: "x".into() }],
            actions: vec![RuleAction::MoveTo(Some(f.year))],
        })
        .unwrap();
    let before: Vec<(u32, u32)> =
        [f.projects, f.year, f.quarter].iter().map(|m| f.store.mailbox_counts(*m).unwrap()).collect();
    f.store.save_search("P", "in:Projects", SavedSearchSort::Relevance).unwrap();
    f.store.save_search("Other", "lunch", SavedSearchSort::Relevance).unwrap();

    // The caller's rewrite: here any query naming Projects.
    let rewrite = |query: &str| query.contains("Projects").then(|| query.replace("Projects", "Clients"));
    assert!(matches!(
        f.store.rename_mailbox_tree(f.projects, "Stale", ("Clients", None), &rewrite),
        Err(rimu_store::StoreError::NotFound(_))
    ));
    let renamed = f.store.rename_mailbox_tree(f.projects, "Projects", ("Clients", None), &rewrite).unwrap();
    assert_eq!(renamed.mailboxes, [f.projects, f.year, f.quarter]);
    assert_eq!(renamed.saved_searches, 1);
    assert_eq!(
        names(&f.store, f.account),
        ["Clients", "Clients/2026", "Clients/2026/Q1", "INBOX", "Projects 2025"],
        "the lookalike sibling is left"
    );
    let after: Vec<(u32, u32)> =
        [f.projects, f.year, f.quarter].iter().map(|m| f.store.mailbox_counts(*m).unwrap()).collect();
    assert_eq!(after, before);
    assert_eq!(f.store.recount_counts().unwrap(), 0);
    assert_eq!(f.store.list_mailbox(f.projects, 0, 10).unwrap()[0].doc_id, a);
    let rules = f.store.rules(Some(f.account)).unwrap();
    assert_eq!((rules[0].id, &rules[0].actions), (rule, &vec![RuleAction::MoveTo(Some(f.year))]));
    let queries: Vec<String> = f.store.saved_searches().unwrap().into_iter().map(|s| s.query).collect();
    assert_eq!(queries, ["in:Clients", "lunch"]);
    let _ = f.inbox;
}

#[test]
fn a_folder_with_wildcards_in_its_name_takes_only_its_own_subfolders_to_another_parent() {
    let f = fixture();
    let up = |name: &str| f.store.upsert_listed_mailbox(f.account, name, None, Some('/')).unwrap();
    let folder = up("Projects/50%_a");
    let child = up("Projects/50%_a/50%_a");
    let deep = up("Projects/50%_a/50%_a/_%");
    // Names the wildcards would match, and one that only starts the same.
    let others = ["Projects/50%_a b", "Projects/50%_ab/x", "Projects/50xya/x", "Projects/50xya"];
    for name in others {
        up(name);
    }
    let renamed =
        f.store.rename_mailbox_tree(folder, "Projects/50%_a", ("Projects 2025/50%_a", None), &|_| None).unwrap();
    assert_eq!(renamed.mailboxes, [folder, child, deep]);
    let name = |id: MailboxId| f.store.mailbox(id).unwrap().name;
    assert_eq!(name(folder), "Projects 2025/50%_a");
    assert_eq!(name(child), "Projects 2025/50%_a/50%_a");
    assert_eq!(name(deep), "Projects 2025/50%_a/50%_a/_%");
    for name in others {
        assert!(names(&f.store, f.account).contains(&name.to_string()), "{name}");
    }
}

/// "A" is only a container on the server and not stored. Once "A/A" is at
/// the top level, "A/A/A/z" has the name "A/A/z" had before.
#[test]
fn a_folder_moved_up_can_take_names_its_own_subfolders_had() {
    let f = fixture();
    let before = ["A/A", "A/A/A", "A/A/A/z", "A/A/z"];
    let ids = before.map(|name| f.store.upsert_listed_mailbox(f.account, name, None, Some('/')).unwrap());
    let renamed = f.store.rename_mailbox_tree(ids[0], "A/A", ("A", None), &|_| None).unwrap();
    assert_eq!(renamed.mailboxes, ids, "in tree order");
    let after = ids.map(|id| f.store.mailbox(id).unwrap().name);
    assert_eq!(after, ["A", "A/A", "A/A/z", "A/z"]);
}

/// Ask for something once, without waiting for it.
///
/// Input: the future. Returns whether it was ready.
fn is_ready<F: Future>(future: std::pin::Pin<&mut F>) -> bool {
    future.poll(&mut std::task::Context::from_waker(std::task::Waker::noop())).is_ready()
}

#[test]
fn folder_changes_of_an_account_take_turns_and_other_accounts_do_not_wait() {
    let f = fixture();
    let other = f.store.add_account("other@example.com", "Other").unwrap();
    let mut context = std::task::Context::from_waker(std::task::Waker::noop());
    let std::task::Poll::Ready(first) = std::pin::pin!(f.store.mailbox_admin_turn(f.account)).poll(&mut context) else {
        panic!("nothing is under way")
    };
    let mut second = std::pin::pin!(f.store.mailbox_admin_turn(f.account));
    assert!(!is_ready(second.as_mut()));
    assert!(is_ready(std::pin::pin!(f.store.mailbox_admin_turn(other))));
    // Waiting for a turn is no change yet: sync passes go on as usual.
    assert!(!f.store.mailbox_admin_active(f.account));
    drop(first);
    assert!(is_ready(second.as_mut()));
}

#[test]
fn a_rewritten_saved_search_that_would_repeat_another_is_left_as_it_was() {
    let f = fixture();
    f.store.save_search("Old", "in:Projects", SavedSearchSort::Relevance).unwrap();
    f.store.save_search("New", "in:Clients", SavedSearchSort::Relevance).unwrap();
    let rewrite = |query: &str| Some(query.replace("Projects", "Clients"));
    let renamed = f.store.rename_mailbox_tree(f.projects, "Projects", ("Clients", None), &rewrite).unwrap();
    assert_eq!(renamed.saved_searches, 0);
    let queries: Vec<String> = f.store.saved_searches().unwrap().into_iter().map(|s| s.query).collect();
    assert_eq!(queries, ["in:Projects", "in:Clients"]);
}

#[test]
fn the_delete_summary_counts_conversations_subfolders_and_rules_below_the_folder() {
    let f = fixture();
    put(&f.store, f.projects, 1, "a@x");
    put(&f.store, f.quarter, 1, "b@x");
    put(&f.store, f.inbox, 1, "c@x");
    put(&f.store, f.lookalike, 1, "d@x");
    let rule = |mailbox: MailboxId| RuleDraft {
        account: f.account,
        name: "File".into(),
        enabled: true,
        mode: rimu_store::MatchMode::All,
        conditions: vec![RuleCondition { field: RuleField::Subject, test: RuleTest::Contains, text: "x".into() }],
        actions: vec![RuleAction::MoveTo(Some(mailbox))],
    };
    f.store.create_rule(&rule(f.quarter)).unwrap();
    f.store.create_rule(&rule(f.lookalike)).unwrap();

    let summary = f.store.mailbox_delete_summary(f.projects).unwrap();
    assert_eq!(summary.conversations, 2);
    assert_eq!(summary.subfolders, ["2026", "2026/Q1"]);
    let folders: Vec<MailboxId> = summary.folders.iter().map(|folder| folder.id).collect();
    assert_eq!(folders, [f.projects, f.year, f.quarter]);
    assert_eq!(summary.rules, 1);
    let leaf = f.store.mailbox_delete_summary(f.quarter).unwrap();
    assert_eq!((leaf.conversations, leaf.subfolders.len(), leaf.rules), (1, 0, 1));
    assert!(f.store.mailbox_delete_summary(MailboxId(999)).is_err());

    let count = |mailboxes: &[MailboxId]| f.store.conversations_in(mailboxes).unwrap();
    assert_eq!(count(&[f.projects, f.year, f.quarter]), 2);
    assert_eq!((count(&[f.quarter]), count(&[])), (1, 0));
}

#[test]
fn a_listing_recorded_for_a_folder_change_adds_and_updates_but_retires_nothing() {
    let f = fixture();
    let before = f.store.mailboxes(f.account).unwrap();
    let _guard = f.store.begin_mailbox_admin(f.account);
    let listed = [
        ListedMailbox { name: "Projects", role: Some(MailboxRole::Archive), delimiter: Some('.') },
        ListedMailbox { name: "Projects.New", role: None, delimiter: Some('.') },
    ];
    f.store.record_listing(f.account, &listed).unwrap();
    let after = f.store.mailboxes(f.account).unwrap();
    assert_eq!(after.len(), before.len() + 1);
    assert!(before.iter().all(|old| after.iter().any(|new| (new.id, &new.name) == (old.id, &old.name))));
    let projects = f.store.mailbox(f.projects).unwrap();
    assert_eq!((projects.role, projects.delimiter), (Some(MailboxRole::Archive), Some('.')));
    let tree: Vec<String> = f.store.mailbox_subtree(f.projects).unwrap().into_iter().map(|m| m.name).collect();
    assert_eq!(tree, ["Projects", "Projects.New"]);
}

#[test]
fn a_delete_exceeds_its_approval_by_a_folder_a_rule_or_mail_where_there_was_none() {
    let summary = |folders: &[i64], conversations: u64, rules: u64| MailboxDeleteSummary {
        folders: folders.iter().map(|&id| FolderToDelete { id: MailboxId(id), uidvalidity: Some(7) }).collect(),
        conversations,
        subfolders: folders.iter().skip(1).map(i64::to_string).collect(),
        rules,
    };
    let approved = summary(&[1, 2], 3, 1);
    for (now, exceeds) in [
        (approved.clone(), false),
        (summary(&[1], 0, 0), false),
        (summary(&[1, 2], 40, 1), false),
        (summary(&[1, 2], 3, 2), true),
        (summary(&[1, 2, 3], 3, 1), true),
        (summary(&[1, 3], 0, 0), true),
    ] {
        assert_eq!(now.exceeds(&approved), exceeds, "{now:?}");
    }
    let empty = summary(&[1], 0, 0);
    assert!(!empty.exceeds(&empty));
    assert!(summary(&[1], 1, 0).exceeds(&empty));
}

#[test]
fn a_delete_exceeds_its_approval_by_another_mailbox_in_a_folders_place() {
    let summary = |uidvalidity: Option<u32>| MailboxDeleteSummary {
        folders: vec![FolderToDelete { id: MailboxId(1), uidvalidity }],
        conversations: 3,
        subfolders: Vec::new(),
        rules: 0,
    };
    for (approved, now, exceeds) in [
        (Some(1), Some(1), false),
        (Some(1), Some(99), true),
        (Some(1), None, true),
        (None, None, false),
        // It was never opened when the user was asked.
        (None, Some(1), false),
    ] {
        assert_eq!(summary(now).exceeds(&summary(approved)), exceeds, "{approved:?} {now:?}");
    }
}

#[test]
fn queued_work_in_any_folder_of_a_subtree_is_found() {
    let f = fixture();
    let doc = put(&f.store, f.inbox, 1, "a@x");
    let subtree: Vec<MailboxId> = f.store.mailbox_subtree(f.projects).unwrap().into_iter().map(|m| m.id).collect();
    assert_eq!(subtree, [f.projects, f.year, f.quarter]);
    assert!(!f.store.mailboxes_have_local_work(&subtree).unwrap());
    let moved = f.store.enqueue_move(f.inbox, doc, f.quarter, i64::MAX / 4, 0).unwrap();
    assert!(f.store.mailboxes_have_local_work(&subtree).unwrap(), "a pending move into a subfolder");
    assert!(f.store.mailboxes_have_local_work(&[f.inbox]).unwrap(), "and out of the Inbox");
    f.store.undo_action(moved).unwrap();
    assert!(!f.store.mailboxes_have_local_work(&subtree).unwrap());
}

/// The highest mailbox id an account's store holds now.
fn highest_id(store: &Store, account: AccountId) -> MailboxId {
    store.mailboxes(account).unwrap().into_iter().map(|m| m.id).max().unwrap()
}

#[test]
fn a_mailbox_id_is_never_issued_twice() {
    let dir = tempfile::tempdir().unwrap();
    let issued_before = {
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_listed_mailbox(account, "INBOX", Some(MailboxRole::Inbox), Some('/')).unwrap();
        let a = store.upsert_listed_mailbox(account, "A", None, Some('/')).unwrap();
        let b = store.upsert_listed_mailbox(account, "B", None, Some('/')).unwrap();
        assert!(inbox < a && a < b);

        // The highest goes; every way of adding a row issues a new id.
        assert_eq!(store.retire_mailboxes(&[b]).unwrap(), [b]);
        let listed = store.upsert_listed_mailbox(account, "C", None, Some('/')).unwrap();
        assert!(listed > b, "{listed:?} after {b:?}");
        store.retire_mailboxes(&[listed]).unwrap();
        let plain = store.upsert_mailbox(account, "D", None).unwrap();
        assert!(plain > listed, "{plain:?} after {listed:?}");
        store.retire_mailboxes(&[plain]).unwrap();
        let seen = store.mailbox_admin_epoch(account);
        let applied = store
            .apply_listing(account, seen, &[], &[ListedMailbox { name: "E", role: None, delimiter: Some('/') }])
            .unwrap();
        let from_listing = applied.mailboxes[0].unwrap();
        assert!(from_listing > plain, "{from_listing:?} after {plain:?}");
        // A row that is only updated keeps its id.
        assert_eq!(store.upsert_mailbox(account, "A", None).unwrap(), a);
        assert_eq!(store.upsert_listed_mailbox(account, "A", None, Some('.')).unwrap(), a);
        store.retire_mailboxes(&[from_listing]).unwrap();
        from_listing
    };

    // Across reopening, and after every folder but the Inbox is gone.
    let store = Store::open(dir.path()).unwrap();
    let account = store.accounts().unwrap()[0].id;
    let all_but_inbox: Vec<MailboxId> =
        store.mailboxes(account).unwrap().into_iter().filter(|m| m.role.is_none()).map(|m| m.id).collect();
    store.retire_mailboxes(&all_but_inbox).unwrap();
    assert_eq!(names(&store, account), ["INBOX"]);
    let next = store.upsert_listed_mailbox(account, "F", None, Some('/')).unwrap();
    assert!(next > issued_before, "{next:?} after {issued_before:?}");

    // Removing the whole account does not free its ids either.
    store.remove_account(account).unwrap();
    let other = store.add_account("other@example.com", "Other").unwrap();
    let fresh = store.upsert_listed_mailbox(other, "INBOX", Some(MailboxRole::Inbox), Some('/')).unwrap();
    assert!(fresh > next, "{fresh:?} after {next:?}");
    assert_eq!(highest_id(&store, other), fresh);
    assert_eq!(store.recount_counts().unwrap(), 0, "every new row has its counter");
}
