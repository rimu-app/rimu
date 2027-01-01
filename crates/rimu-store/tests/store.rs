//! Integration tests for [`rimu_store::Store`].

use rimu_model::{Address, ParsedAttachment, ParsedMessage};
use rimu_store::{
    DraftAttachment, DraftContent, Fenced, Flags, ImapSecurity, Location, MailboxId, MailboxRole, NewOutgoing, Scope,
    Store, StoreError, Superseded, SyncCursor,
};

/// Build a parsed message with the given ids, subject and date.
fn parsed(message_id: &str, references: &[&str], subject: &str, date: i64) -> ParsedMessage {
    ParsedMessage {
        message_id: message_id.to_string(),
        references: references.iter().map(|s| s.to_string()).collect(),
        date: Some(date),
        subject: subject.to_string(),
        from: vec![Address { name: Some("Anna".into()), email: Some("anna@example.com".into()) }],
        preview: format!("preview of {subject}"),
        ..Default::default()
    }
}

/// Build a location with no flags.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::default(), modseq: None }
}

/// Open a store with one account and an inbox and archive mailbox.
fn fixture() -> (tempfile::TempDir, Store, MailboxId, MailboxId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let archive = store.upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    (dir, store, inbox, archive)
}

/// An account id is never issued twice (migration 0036): removing the
/// account with the highest id does not free it, neither across reopening
/// nor after every account is gone, and adding an address that is already
/// there keeps its id.
#[test]
fn an_account_id_is_never_issued_twice() {
    let dir = tempfile::tempdir().unwrap();
    let issued = {
        let store = Store::open(dir.path()).unwrap();
        let first = store.add_account("a@example.com", "A").unwrap();
        let second = store.add_account("b@example.com", "B").unwrap();
        assert!(first < second);
        assert_eq!(store.add_account("b@example.com", "B again").unwrap(), second, "an update keeps its id");

        store.remove_account(second).unwrap();
        let third = store.add_account("c@example.com", "C").unwrap();
        assert!(third > second, "{third:?} after {second:?}");
        store.remove_account(third).unwrap();
        // The same address as a removed account is a new account too.
        let again = store.add_account("b@example.com", "B").unwrap();
        assert!(again > third, "{again:?} after {third:?}");
        again
    };

    let store = Store::open(dir.path()).unwrap();
    for account in store.accounts().unwrap() {
        store.remove_account(account.id).unwrap();
    }
    assert!(store.accounts().unwrap().is_empty());
    let next = store.add_account("d@example.com", "D").unwrap();
    assert!(next > issued, "{next:?} after {issued:?}");
    assert_eq!(store.sender_addresses(next).unwrap().len(), 1, "the new account starts with its own address only");
}

/// An account's label is kept apart from its display name: setting one leaves
/// the other alone, and the shown name is the label, else the display name,
/// else the address.
#[test]
fn account_label_is_separate_from_the_display_name() {
    let (_dir, store, _, _) = fixture();
    let id = store.accounts().unwrap()[0].id;
    assert_eq!(store.account(id).unwrap().shown_name(), "Me");

    store.set_label(id, "Work").unwrap();
    let account = store.account(id).unwrap();
    assert_eq!((account.label.as_str(), account.display_name.as_str(), account.shown_name()), ("Work", "Me", "Work"));
    assert_eq!(store.sender_addresses(id).unwrap()[0].display_name, "Me", "the From name is not the label");

    store.set_display_name(id, "").unwrap();
    assert_eq!(store.account(id).unwrap().shown_name(), "Work");
    store.set_label(id, "").unwrap();
    assert_eq!(store.account(id).unwrap().shown_name(), "me@example.com");

    store.add_account("me@example.com", "Again").unwrap();
    store.set_label(id, "Work").unwrap();
    store.add_account("me@example.com", "Once more").unwrap();
    assert_eq!(store.account(id).unwrap().label, "Work", "adding the account again keeps its label");

    assert!(matches!(store.set_label(rimu_store::AccountId(999), "x"), Err(StoreError::NotFound("account"))));
}

#[test]
fn an_imap_server_keeps_how_it_is_encrypted() {
    let (_dir, store, _, _) = fixture();
    let id = store.accounts().unwrap()[0].id;
    let stored = || {
        let account = store.account(id).unwrap();
        (account.imap.unwrap().1, account.imap_security)
    };
    store.set_imap_server(id, "imap.example.com", 993).unwrap();
    assert_eq!(stored(), (993, ImapSecurity::Tls));
    store.set_imap_server(id, "imap.example.com", 143).unwrap();
    assert_eq!(stored(), (143, ImapSecurity::StartTls), "the port decides when nothing else does");
    store.set_secured_imap_server(id, "imap.example.com", 1143, ImapSecurity::StartTls).unwrap();
    assert_eq!(stored(), (1143, ImapSecurity::StartTls));
    store.set_secured_imap_server(id, "imap.example.com", 143, ImapSecurity::Tls).unwrap();
    assert_eq!(stored(), (143, ImapSecurity::Tls));
    let missing = store.set_secured_imap_server(rimu_store::AccountId(999), "x.example", 993, ImapSecurity::Tls);
    assert!(matches!(missing, Err(StoreError::NotFound("account"))));
}

#[test]
fn accounts_and_mailboxes_upsert() {
    let (_dir, store, inbox, _) = fixture();
    let again = store.add_account("me@example.com", "Renamed").unwrap();
    let accounts = store.accounts().unwrap();
    assert_eq!(accounts.len(), 1);
    assert_eq!((accounts[0].id, accounts[0].display_name.as_str()), (again, "Renamed"));
    assert_eq!(store.account(again).unwrap().email, "me@example.com");
    assert_eq!(store.account(again).unwrap().imap, None);
    store.set_imap_server(again, "imap.example.com", 993).unwrap();
    assert_eq!(store.account(again).unwrap().imap, Some(("imap.example.com".to_string(), 993)));

    assert_eq!(store.upsert_mailbox(again, "INBOX", Some(MailboxRole::Inbox)).unwrap(), inbox);
    let boxes = store.mailboxes(again).unwrap();
    assert_eq!(boxes.iter().map(|m| m.name.as_str()).collect::<Vec<_>>(), vec!["Archive", "INBOX"]);
    assert_eq!(boxes[1].role, Some(MailboxRole::Inbox));

    let cursor = SyncCursor { uidvalidity: Some(7), uidnext: Some(100), highestmodseq: Some(u64::from(u32::MAX) + 5) };
    store.set_sync_cursor(inbox, cursor).unwrap();
    let mailbox = store.mailbox(inbox).unwrap();
    assert_eq!(
        (mailbox.uidvalidity, mailbox.uidnext, mailbox.highestmodseq),
        (Some(7), Some(100), cursor.highestmodseq)
    );
    assert!(matches!(store.set_sync_cursor(MailboxId(999), cursor), Err(StoreError::NotFound(_))));
}

#[test]
fn ingest_stores_raw_bytes_and_lists_newest_first() {
    let (_dir, store, inbox, _) = fixture();
    let a = store.ingest(&at(inbox, 1), b"raw a", &parsed("a@x", &[], "First", 100)).unwrap();
    let b = store.ingest(&at(inbox, 2), b"raw b", &parsed("b@x", &[], "Second", 200)).unwrap();
    assert!(a.is_new && b.is_new);
    assert_eq!((a.doc_id, b.doc_id), (1, 2), "ids are dense");
    assert_eq!(store.raw_message(a.doc_id).unwrap(), b"raw a");
    assert!(matches!(store.raw_message(99), Err(StoreError::NotFound(_))));

    let list = store.list_mailbox(inbox, 0, 10).unwrap();
    assert_eq!(list.iter().map(|m| m.subject.as_str()).collect::<Vec<_>>(), vec!["Second", "First"]);
    assert_eq!(list[0].from_email.as_deref(), Some("anna@example.com"));
    assert_eq!(list[0].preview, "preview of Second");
    assert_eq!(store.list_mailbox(inbox, 1, 10).unwrap().len(), 1);
    assert_eq!(store.summaries(&[b.doc_id, 99, a.doc_id]).unwrap().len(), 2);
}

#[test]
fn same_bytes_in_two_mailboxes_are_one_message() {
    let (_dir, store, inbox, archive) = fixture();
    let p = parsed("a@x", &[], "Hi", 100);
    let first = store.ingest(&at(inbox, 1), b"raw", &p).unwrap();
    let second = store.ingest(&at(archive, 9), b"raw", &p).unwrap();
    assert_eq!(first.doc_id, second.doc_id);
    assert!(!second.is_new);
    assert_eq!(store.mailbox_docs(inbox).unwrap(), store.mailbox_docs(archive).unwrap());
    assert_eq!(store.all_docs().unwrap().len(), 1);
}

#[test]
fn ingest_into_unknown_mailbox_fails() {
    let (_dir, store, _, _) = fixture();
    let err = store.ingest(&at(MailboxId(999), 1), b"raw", &parsed("a@x", &[], "Hi", 1));
    assert!(matches!(err, Err(StoreError::NotFound("mailbox"))));
}

#[test]
fn replies_join_threads_and_late_links_merge_them() {
    let (_dir, store, inbox, _) = fixture();
    let root = store.ingest(&at(inbox, 1), b"1", &parsed("root@x", &[], "Topic", 1)).unwrap();
    let reply = store.ingest(&at(inbox, 2), b"2", &parsed("reply@x", &["root@x"], "Re: Topic", 2)).unwrap();
    assert_eq!(root.thread, reply.thread);

    // A reply whose parent has not arrived yet starts its own thread...
    let orphan = store.ingest(&at(inbox, 3), b"3", &parsed("late@x", &["missing@x"], "Re: Topic", 4)).unwrap();
    assert_ne!(orphan.thread, root.thread);
    // ...until the parent arrives and links both.
    let link = store.ingest(&at(inbox, 4), b"4", &parsed("missing@x", &["root@x"], "Re: Topic", 3)).unwrap();
    assert_eq!(link.thread, root.thread);

    let thread = store.thread_messages(root.thread, None, None).unwrap();
    assert_eq!(thread.iter().map(|m| m.doc_id).collect::<Vec<_>>(), vec![1, 2, 4, 3], "oldest first, merged");

    let unrelated = store.ingest(&at(inbox, 5), b"5", &parsed("other@x", &[], "Other", 5)).unwrap();
    assert_ne!(unrelated.thread, root.thread);
}

#[test]
fn flags_update_and_feed_doc_sets() {
    let (_dir, store, inbox, _) = fixture();
    let a = store.ingest(&at(inbox, 1), b"1", &parsed("a@x", &[], "A", 1)).unwrap();
    let b = store.ingest(&at(inbox, 2), b"2", &parsed("b@x", &[], "B", 2)).unwrap();
    let seen_starred = Flags::SEEN.with(Flags::FLAGGED);
    assert_eq!(store.set_flags(inbox, 1, seen_starred, Some(11)).unwrap(), Some(a.doc_id));
    assert_eq!(store.set_flags(inbox, 77, Flags::SEEN, None).unwrap(), None);

    assert_eq!(store.flagged_docs(Flags::FLAGGED).unwrap().iter().collect::<Vec<_>>(), vec![a.doc_id]);
    assert_eq!(store.mailbox_counts(inbox).unwrap(), (2, 1));
    let mut unread = store.all_docs().unwrap();
    unread.subtract(&store.flagged_docs(Flags::SEEN).unwrap());
    assert_eq!(unread.iter().collect::<Vec<_>>(), vec![b.doc_id]);
    assert_eq!(store.list_mailbox(inbox, 0, 10).unwrap()[1].flags, seen_starred);
}

#[test]
fn a_move_keeps_the_message_and_an_expunge_purges_it() {
    let (dir, store, inbox, archive) = fixture();
    let p = parsed("a@x", &[], "Hi", 100);
    let msg = store.ingest(&at(inbox, 1), b"moved", &p).unwrap();
    let gone = store.ingest(&at(inbox, 2), b"deleted", &parsed("b@x", &[], "Bye", 50)).unwrap();

    // Move: expunged from the inbox, then seen in the archive.
    assert_eq!(store.remove_copy(inbox, 1).unwrap(), Some(msg.doc_id));
    assert_eq!(store.remove_copy(inbox, 1).unwrap(), None);
    let moved = store.ingest(&at(archive, 5), b"moved", &p).unwrap();
    assert_eq!((moved.doc_id, moved.is_new), (msg.doc_id, false));
    // Delete: expunged and never seen again.
    store.remove_copy(inbox, 2).unwrap();

    assert_eq!(store.purge_orphans(store.mailbox(inbox).unwrap().account).unwrap(), vec![gone.doc_id]);
    assert!(store.purge_orphans(store.mailbox(inbox).unwrap().account).unwrap().is_empty());
    assert_eq!(store.raw_message(msg.doc_id).unwrap(), b"moved");
    assert!(matches!(store.raw_message(gone.doc_id), Err(StoreError::NotFound(_))));
    assert!(store.thread_messages(gone.thread, None, None).unwrap().is_empty());

    // The deleted message's file is gone; ids are never reused.
    let files = walk(dir.path().join("messages").as_path());
    assert_eq!(files, 1);
    let next = store.ingest(&at(inbox, 3), b"new", &parsed("c@x", &[], "New", 1)).unwrap();
    assert_eq!(next.doc_id, 3);
}

/// Count regular files under `dir`, recursively.
fn walk(dir: &std::path::Path) -> usize {
    std::fs::read_dir(dir)
        .unwrap()
        .map(|entry| {
            let path = entry.unwrap().path();
            if path.is_dir() {
                walk(&path)
            } else {
                1
            }
        })
        .sum()
}

#[test]
fn reset_mailbox_clears_copies_and_cursor() {
    let (_dir, store, inbox, _) = fixture();
    store.ingest(&at(inbox, 1), b"1", &parsed("a@x", &[], "A", 1)).unwrap();
    store.set_sync_cursor(inbox, SyncCursor { uidvalidity: Some(1), uidnext: Some(2), highestmodseq: None }).unwrap();
    assert_eq!(store.reset_mailbox(inbox).unwrap(), 1);
    assert_eq!(store.mailbox(inbox).unwrap().uidvalidity, None);
    assert!(store.list_mailbox(inbox, 0, 10).unwrap().is_empty());
}

#[test]
fn a_mailbox_generation_is_stored_before_its_copies_and_finished_by_the_cursor() {
    let (_dir, store, inbox, archive) = fixture();
    assert!(!store.mailbox(inbox).unwrap().download_finished());

    // Nothing stored yet: recorded, and the download is unfinished until the cursor is written.
    assert!(store.begin_mailbox_generation(inbox, 7, false).unwrap());
    let started = store.mailbox(inbox).unwrap();
    assert_eq!((started.uidvalidity, started.download_finished()), (Some(7), false));
    assert!(store.begin_mailbox_generation(inbox, 7, false).unwrap(), "already this one");
    assert!(!store.begin_mailbox_generation(inbox, 8, true).unwrap(), "another one is never written over");
    store.ingest(&at(inbox, 1), b"1", &parsed("a@x", &[], "A", 1)).unwrap();
    store.set_sync_cursor(inbox, SyncCursor { uidvalidity: Some(7), uidnext: Some(2), highestmodseq: None }).unwrap();
    assert!(store.mailbox(inbox).unwrap().download_finished());
    let no_uidnext = SyncCursor { uidvalidity: Some(7), uidnext: None, highestmodseq: None };
    store.set_sync_cursor(inbox, no_uidnext).unwrap();
    assert!(store.mailbox(inbox).unwrap().download_finished(), "a server without UIDNEXT still finishes");

    // Copies stored without one (an earlier version's unfinished download): only adopted on purpose.
    store.ingest(&at(archive, 5), b"2", &parsed("b@x", &[], "B", 2)).unwrap();
    assert!(!store.begin_mailbox_generation(archive, 3, false).unwrap());
    assert_eq!(store.mailbox(archive).unwrap().uidvalidity, None);
    assert!(store.begin_mailbox_generation(archive, 3, true).unwrap());
    assert_eq!(store.mailbox(archive).unwrap().uidvalidity, Some(3));
    assert!(!store.begin_mailbox_generation(MailboxId(999), 3, true).unwrap(), "no such mailbox");
}

#[test]
fn retiring_mailboxes_drops_their_copies_and_keeps_those_with_local_work() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.mailbox(inbox).unwrap().account;
    let old = store.upsert_mailbox(account, "Old", None).unwrap();
    let waiting = store.upsert_mailbox(account, "Waiting", None).unwrap();
    let flagged = store.upsert_mailbox(account, "Flagged", None).unwrap();
    // "only" lives only in Old; "both" also in the archive.
    let only = store.ingest(&at(old, 1), b"1", &parsed("only@x", &[], "Only", 1)).unwrap().doc_id;
    let both = store.ingest(&at(old, 2), b"2", &parsed("both@x", &[], "Both", 2)).unwrap().doc_id;
    store.link_copy(&at(archive, 9), both).unwrap();
    // A queued move into Waiting (a placeholder there) and a queued flag change in Flagged.
    let moved = store.ingest(&at(inbox, 3), b"3", &parsed("move@x", &[], "Move", 3)).unwrap().doc_id;
    let move_action = store.enqueue_move(inbox, moved, waiting, 1_000, 0).unwrap();
    let read = store.ingest(&at(flagged, 4), b"4", &parsed("read@x", &[], "Read", 4)).unwrap().doc_id;
    let flag_action = store.enqueue_set_flags(flagged, read, Flags::SEEN, Flags::default(), 1_000, 0).unwrap().unwrap();

    let retired = store.retire_mailboxes(&[old, waiting, flagged, MailboxId(999)]).unwrap();
    assert_eq!(retired, vec![old], "work waiting on Waiting and Flagged keeps them; an unknown id is passed over");
    assert!(matches!(store.mailbox(old), Err(StoreError::NotFound(_))));
    assert_eq!(store.mailbox_counts(old).unwrap(), (0, 0));
    assert_eq!(store.recount_counts().unwrap(), 0, "the sidebar counts follow");
    // The messages stay until the orphan purge, which takes only the one with no copy left.
    assert_eq!(store.purge_orphans(account).unwrap(), vec![only]);
    assert_eq!(store.list_mailbox(archive, 0, 10).unwrap()[0].doc_id, both);

    // Once the queued work is gone, they go too.
    assert!(store.undo_action(move_action).unwrap());
    assert!(store.undo_action(flag_action).unwrap());
    assert_eq!(store.retire_mailboxes(&[waiting, flagged]).unwrap(), vec![waiting, flagged]);
    assert_eq!(store.mailboxes(account).unwrap().len(), 2, "INBOX and Archive are left");
    assert_eq!(store.list_mailbox(inbox, 0, 10).unwrap()[0].doc_id, moved, "the undone move put it back");
}

#[test]
fn index_queues_drain_as_messages_are_marked() {
    let (_dir, store, inbox, _) = fixture();
    let old = store.ingest(&at(inbox, 1), b"1", &parsed("a@x", &[], "Old", 10)).unwrap();
    let new = store.ingest(&at(inbox, 2), b"2", &parsed("b@x", &[], "New", 20)).unwrap();
    assert_eq!(store.unindexed(10).unwrap(), vec![new.doc_id, old.doc_id], "the last stored first");
    assert_eq!(store.unembedded(10).unwrap(), vec![new.doc_id, old.doc_id], "newest first");
    assert_eq!(store.unindexed(1).unwrap().len(), 1);

    store.mark_indexed(&[old.doc_id]).unwrap();
    store.mark_embedded(&[new.doc_id]).unwrap();
    assert_eq!(store.unindexed(10).unwrap(), vec![new.doc_id]);
    assert_eq!(store.unembedded(10).unwrap(), vec![old.doc_id]);
}

#[test]
fn attachments_set_the_summary_flag_unless_inline() {
    let (_dir, store, inbox, _) = fixture();
    let mut with_file = parsed("a@x", &[], "File", 2);
    with_file.attachments = vec![ParsedAttachment {
        filename: Some("a.pdf".into()),
        mime: "application/pdf".into(),
        size: 3,
        ..Default::default()
    }];
    let mut with_logo = parsed("b@x", &[], "Logo", 1);
    with_logo.attachments = vec![ParsedAttachment {
        mime: "image/png".into(),
        content_id: Some("l@x".into()),
        inline: true,
        ..Default::default()
    }];
    store.ingest(&at(inbox, 1), b"1", &with_file).unwrap();
    store.ingest(&at(inbox, 2), b"2", &with_logo).unwrap();
    let list = store.list_mailbox(inbox, 0, 10).unwrap();
    assert_eq!(list.iter().map(|m| m.has_attachments).collect::<Vec<_>>(), vec![true, false]);
}

#[test]
fn data_survives_reopen() {
    let dir = tempfile::tempdir().unwrap();
    let inbox = {
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let inbox = store.upsert_mailbox(account, "INBOX", None).unwrap();
        store.ingest(&at(inbox, 1), b"raw", &parsed("a@x", &[], "Kept", 1)).unwrap();
        inbox
    };
    let store = Store::open(dir.path()).unwrap();
    assert_eq!(store.list_mailbox(inbox, 0, 10).unwrap()[0].subject, "Kept");
    assert_eq!(store.raw_message(1).unwrap(), b"raw");
    assert_eq!(store.message_account(1).unwrap(), store.accounts().unwrap()[0].id);
}

#[test]
fn role_and_flag_lists_span_accounts_and_list_each_message_once() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let first = store.add_account("a@example.com", "A").unwrap();
    let second = store.add_account("b@example.com", "B").unwrap();
    let inbox_a = store.upsert_mailbox(first, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let all_a = store.upsert_mailbox(first, "All Mail", Some(MailboxRole::All)).unwrap();
    let inbox_b = store.upsert_mailbox(second, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let trash_b = store.upsert_mailbox(second, "Trash", Some(MailboxRole::Trash)).unwrap();
    let starred = Flags::FLAGGED.with(Flags::SEEN);
    let put = |mailbox, uid, flags, id: &str, subject: &str, date| {
        let location = Location { mailbox, uid, flags, modseq: None };
        store.ingest(&location, id.as_bytes(), &parsed(id, &[], subject, date)).unwrap()
    };
    put(inbox_a, 1, Flags::default(), "1@x", "Old in A", 10);
    put(all_a, 1, Flags::default(), "1@x", "Old in A", 10);
    put(inbox_b, 1, starred, "2@x", "New in B", 20);
    put(trash_b, 1, Flags::FLAGGED, "3@x", "Starred but trashed", 30);

    let inboxes = store.list_roles(&[MailboxRole::Inbox], 0, 10).unwrap();
    assert_eq!(
        inboxes.iter().map(|(m, b)| (m.subject.as_str(), *b)).collect::<Vec<_>>(),
        vec![("New in B", inbox_b), ("Old in A", inbox_a)]
    );
    assert_eq!(store.role_counts(&[MailboxRole::Inbox]).unwrap(), (2, 1));
    assert_eq!(store.list_roles(&[MailboxRole::Inbox], 1, 10).unwrap().len(), 1);

    // Inbox plus All Mail still lists the shared message once.
    assert_eq!(store.list_roles(&[MailboxRole::Inbox, MailboxRole::All], 0, 10).unwrap().len(), 2);
    assert_eq!(store.role_counts(&[MailboxRole::Inbox, MailboxRole::All]).unwrap(), (2, 1));

    let flagged = store.list_flagged(Flags::FLAGGED, 0, 10).unwrap();
    assert_eq!(
        flagged.iter().map(|(m, _)| m.subject.as_str()).collect::<Vec<_>>(),
        vec!["New in B"],
        "trash is left out"
    );
    assert_eq!(store.flagged_counts(Flags::FLAGGED).unwrap(), (1, 0));
}

#[test]
fn gmail_ids_let_a_second_label_link_without_the_bytes() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let first = store.ingest(&at(inbox, 1), b"raw", &parsed("a@x", &[], "Hi", 100)).unwrap();
    assert_eq!(store.find_by_gmail_id(account, 777).unwrap(), None);
    store.set_gmail_id(first.doc_id, 777).unwrap();
    assert_eq!(store.find_by_gmail_id(account, 777).unwrap(), Some(first.doc_id));

    let copy = Location { mailbox: archive, uid: 9, flags: Flags::SEEN, modseq: Some(4) };
    store.link_copy(&copy, first.doc_id).unwrap();
    let listed = store.list_mailbox(archive, 0, 10).unwrap();
    assert_eq!((listed[0].doc_id, listed[0].date, listed[0].flags), (first.doc_id, Some(100), Flags::SEEN));
    assert!(matches!(store.link_copy(&copy, 999), Err(StoreError::NotFound(_))));
}

#[test]
fn conversations_collapse_threads_to_their_newest_message() {
    let (_dir, store, inbox, archive) = fixture();
    let seen = Location { mailbox: inbox, uid: 1, flags: Flags::SEEN, modseq: None };
    store.ingest(&seen, b"1", &parsed("root@x", &[], "Plan", 10)).unwrap();
    let starred = Location { mailbox: inbox, uid: 2, flags: Flags::SEEN.with(Flags::FLAGGED), modseq: None };
    store.ingest(&starred, b"2", &parsed("r1@x", &["root@x"], "Re: Plan", 20)).unwrap();
    store.ingest(&at(inbox, 3), b"3", &parsed("r2@x", &["root@x", "r1@x"], "Re: Plan (latest)", 30)).unwrap();
    store.ingest(&at(inbox, 4), b"4", &parsed("solo@x", &[], "Solo", 25)).unwrap();
    // An older message of the same thread that lives only in the archive.
    store.ingest(&at(archive, 1), b"0", &parsed("r0@x", &["root@x"], "Re: Plan (archived)", 5)).unwrap();

    let rows = store.list_conversations(Scope::Mailbox(inbox), 0, 10).unwrap();
    assert_eq!(
        rows.iter().map(|c| (c.newest.subject.as_str(), c.count)).collect::<Vec<_>>(),
        vec![("Re: Plan (latest)", 4), ("Solo", 1)],
        "the count is the whole thread, including the message that lives only in the archive"
    );
    assert_eq!(rows[0].newest.flags, Flags::FLAGGED, "unread because one message is; starred because one is");
    assert_eq!(rows[0].mailbox, inbox);
    assert_eq!(store.list_conversations(Scope::Mailbox(inbox), 1, 10).unwrap().len(), 1);

    let roles = [MailboxRole::Inbox, MailboxRole::Archive];
    let both = store.list_conversations(Scope::Roles(&roles), 0, 10).unwrap();
    assert_eq!(both[0].count, 4);
    let flagged = store.list_conversations(Scope::Flagged(Flags::FLAGGED), 0, 10).unwrap();
    assert_eq!(
        flagged.iter().map(|c| (c.newest.subject.as_str(), c.count)).collect::<Vec<_>>(),
        vec![("Re: Plan", 4)],
        "the row shows the starred message, the count is still the whole thread"
    );
}

#[test]
fn messages_stored_later_have_higher_ids_whatever_their_date() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    assert_eq!(store.latest_message_id().unwrap(), 0);
    // A newest-first import: the newer message is stored first.
    store.ingest(&at(inbox, 2), b"new", &parsed("new@x", &[], "Newer", 200)).unwrap();
    store.ingest(&at(inbox, 1), b"old", &parsed("old@x", &[], "Older", 100)).unwrap();
    let mark = store.latest_message_id().unwrap();
    assert_eq!(mark, 2);
    assert!(store.inbox_messages_after(account, mark, 10).unwrap().is_empty());

    store.ingest(&at(archive, 1), b"elsewhere", &parsed("arch@x", &[], "Not inbox", 300)).unwrap();
    store.ingest(&at(inbox, 3), b"arrived", &parsed("arrived@x", &[], "Just arrived", 50)).unwrap();
    let fresh = store.inbox_messages_after(account, mark, 10).unwrap();
    assert_eq!(fresh.iter().map(|(m, b)| (m.subject.as_str(), *b)).collect::<Vec<_>>(), vec![("Just arrived", inbox)]);
}

#[test]
fn remote_sender_rules_are_kept_by_address() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    assert!(!store.is_remote_sender("anna@example.com").unwrap());
    store.allow_remote_sender(" Anna@Example.com ", 100).unwrap();
    store.allow_remote_sender("anna@example.com", 200).unwrap();
    assert!(store.is_remote_sender("ANNA@example.com").unwrap());
    store.allow_remote_sender("bob@example.com", 300).unwrap();
    assert_eq!(store.remote_senders().unwrap(), ["anna@example.com", "bob@example.com"]);
    assert!(store.forget_remote_sender("bob@example.com").unwrap());
    assert!(!store.is_remote_sender("bob@example.com").unwrap());
    assert!(store.forget_remote_sender("Anna@example.com").unwrap());
    assert!(!store.forget_remote_sender("anna@example.com").unwrap());
    assert!(!store.is_remote_sender("anna@example.com").unwrap());
}

#[test]
fn message_counts_report_stored_and_unindexed() {
    let (_dir, store, inbox, _) = fixture();
    assert_eq!(store.message_counts().unwrap(), (0, 0));
    store.ingest(&at(inbox, 1), b"raw a", &parsed("a@x", &[], "First", 100)).unwrap();
    store.ingest(&at(inbox, 2), b"raw b", &parsed("b@x", &[], "Second", 200)).unwrap();
    assert_eq!(store.message_counts().unwrap(), (2, 2));
    let ids = store.unindexed(1).unwrap();
    store.mark_indexed(&ids).unwrap();
    assert_eq!(store.message_counts().unwrap(), (2, 1));
}

#[test]
fn conversations_of_several_mailboxes_are_listed_together() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.mailbox(inbox).unwrap().account;
    let other = store.upsert_mailbox(account, "Clients/Acme", None).unwrap();
    store.ingest(&at(inbox, 1), b"raw a", &parsed("a@x", &[], "In inbox", 100)).unwrap();
    store.ingest(&at(archive, 1), b"raw b", &parsed("b@x", &[], "In archive", 200)).unwrap();
    store.ingest(&at(other, 1), b"raw c", &parsed("c@x", &[], "In Acme", 300)).unwrap();
    store.ingest(&at(other, 2), b"raw d", &parsed("d@x", &["b@x"], "Re: In archive", 400)).unwrap();

    let subjects = |ids: &[MailboxId]| -> Vec<(String, u32)> {
        store
            .list_conversations(Scope::Mailboxes(ids), 0, 10)
            .unwrap()
            .into_iter()
            .map(|c| (c.newest.subject, c.count))
            .collect()
    };
    assert_eq!(
        subjects(&[archive, other]),
        [("Re: In archive".to_string(), 2), ("In Acme".to_string(), 1)],
        "newest first, one row per thread across the mailboxes"
    );
    assert_eq!(subjects(&[other]), [("Re: In archive".to_string(), 2), ("In Acme".to_string(), 1)]);
    assert!(subjects(&[]).is_empty());
}

#[test]
fn an_account_signs_in_with_its_address_unless_a_user_name_is_set() {
    let (_dir, store, inbox, _) = fixture();
    let account = store.mailbox(inbox).unwrap().account;
    assert_eq!(store.account(account).unwrap().login_name(), "me@example.com");
    store.set_username(account, Some(" gleb ")).unwrap();
    assert_eq!(store.account(account).unwrap().login_name(), "gleb");
    assert_eq!(store.accounts().unwrap()[0].username.as_deref(), Some("gleb"));
    for same_as_address in [Some("me@example.com"), Some("  "), None] {
        store.set_username(account, same_as_address).unwrap();
        let stored = store.account(account).unwrap();
        assert_eq!((stored.username.as_deref(), stored.login_name()), (None, "me@example.com"));
    }
}

#[test]
fn an_account_sends_from_its_address_and_its_aliases() {
    let (_dir, store, inbox, _) = fixture();
    let account = store.mailbox(inbox).unwrap().account;
    let emails = |store: &Store| -> Vec<(String, bool, bool)> {
        store.sender_addresses(account).unwrap().into_iter().map(|a| (a.email, a.is_main, a.is_default)).collect()
    };
    assert_eq!(emails(&store), [("me@example.com".to_string(), true, true)]);

    assert!(store.add_sender_address(account, " Sales@Example.com ", " Sales team ").unwrap());
    assert!(store.add_sender_address(account, "alias@example.com", "Me").unwrap());
    assert!(!store.add_sender_address(account, "ME@example.com", "Me").unwrap(), "the main address is not an alias");
    assert_eq!(
        emails(&store),
        [
            ("me@example.com".to_string(), true, true),
            ("alias@example.com".to_string(), false, false),
            ("sales@example.com".to_string(), false, false)
        ]
    );
    assert_eq!(store.sender_addresses(account).unwrap()[2].display_name, "Sales team");

    store.set_default_sender(account, "SALES@example.com").unwrap();
    assert_eq!(store.sender_for(account, None).unwrap().email, "sales@example.com");
    assert_eq!(store.sender_for(account, Some("Alias@example.com")).unwrap().email, "alias@example.com");
    assert_eq!(store.sender_for(account, Some("stranger@example.com")).unwrap().email, "sales@example.com");
    assert!(matches!(store.set_default_sender(account, "stranger@example.com"), Err(StoreError::NotFound(_))));

    assert_eq!(store.remove_sender_address(account, "me@example.com").unwrap(), None, "the main address stays");
    assert!(store.remove_sender_address(account, "sales@example.com").unwrap().is_some());
    assert_eq!(store.sender_for(account, None).unwrap().email, "me@example.com", "the default falls back");
    store.set_default_sender(account, "alias@example.com").unwrap();
    store.set_default_sender(account, "me@example.com").unwrap();
    assert!(emails(&store)[0].2);
}

#[test]
fn a_removed_sender_address_comes_back_as_it_was_or_not_at_all() {
    let (dir, store, inbox, _) = fixture();
    let account = store.mailbox(inbox).unwrap().account;
    store.add_sender_address(account, "Rémi@bücher.example", "Rémi").unwrap();
    store.add_sender_address(account, "alias@example.com", "Me").unwrap();
    store.set_default_sender(account, "Rémi@bücher.example").unwrap();
    let addresses = || store.sender_addresses(account).unwrap();
    let before = addresses();
    let stored = before.iter().find(|address| address.is_default).unwrap();

    // Removed under another spelling, it is what was stored.
    let removed = store.remove_sender_address(account, "Rémi@xn--bcher-kva.example").unwrap().unwrap();
    assert_eq!(&removed, stored);
    assert_eq!(store.remove_sender_address(account, &removed.email).unwrap(), None);
    let without = addresses();

    // The default cannot be written: the address is not there either.
    let db = rusqlite::Connection::open(dir.path().join("rimu.db")).unwrap();
    db.execute_batch(
        "CREATE TRIGGER refuse BEFORE UPDATE OF default_from ON account BEGIN SELECT raise(ABORT, 'no'); END;",
    )
    .unwrap();
    assert!(store.restore_sender_address(account, &removed).is_err());
    assert_eq!(addresses(), without);
    db.execute_batch("DROP TRIGGER refuse;").unwrap();
    // The second time it is there already.
    for _ in 0..2 {
        store.restore_sender_address(account, &removed).unwrap();
        assert_eq!(addresses(), before);
    }

    // Another alias was made the default since: that is newer.
    let removed = store.remove_sender_address(account, &removed.email).unwrap().unwrap();
    store.set_default_sender(account, "alias@example.com").unwrap();
    store.restore_sender_address(account, &removed).unwrap();
    assert_eq!(addresses().len(), before.len());
    assert_eq!(store.sender_for(account, None).unwrap().email, "alias@example.com");

    // It was added again since, under another name: that is newer, too.
    let removed = store.remove_sender_address(account, &removed.email).unwrap().unwrap();
    store.add_sender_address(account, "Rémi@xn--bcher-kva.example", "New").unwrap();
    let again = addresses();
    store.restore_sender_address(account, &removed).unwrap();
    assert_eq!(addresses(), again);

    store.remove_account(account).unwrap();
    assert!(matches!(store.restore_sender_address(account, &removed), Err(StoreError::NotFound(_))));
}

/// Count regular files under `dir`, recursively.
fn files_under(dir: &std::path::Path) -> usize {
    std::fs::read_dir(dir).map_or(0, |entries| {
        entries.map(|e| e.unwrap().path()).map(|p| if p.is_dir() { files_under(&p) } else { 1 }).sum()
    })
}

#[test]
fn removing_an_account_deletes_its_outgoing_and_draft_files_but_keeps_shared_ones() {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let blobs = dir.path().join("messages");
    let me = store.add_account("me@example.com", "Me").unwrap();
    let other = store.add_account("other@example.com", "Other").unwrap();
    let rcpt = vec!["anna@example.com".to_string()];
    let outgoing = |account, raw| NewOutgoing {
        account,
        raw,
        mail_from: "me@example.com",
        rcpt_to: &rcpt,
        subject: "Hi",
        thread_anchor: None,
        preview: "",
        encrypt: None,
        sign: None,
        footer: None,
        marks: None,
        files: &[],
    };
    store.enqueue_outgoing(&outgoing(me, b"queued mail"), 0, 0).unwrap();
    // A synced message with the same bytes as the queued one (its copy in Sent) shares the file.
    let sent = store.upsert_mailbox(me, "Sent", Some(MailboxRole::Sent)).unwrap();
    store.ingest(&at(sent, 1), b"queued mail", &parsed("q@x", &[], "Hi", 100)).unwrap();
    let draft = DraftContent {
        account: me,
        from: None,
        to: vec!["anna@example.com".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Plans".into(),
        markdown: "See the file.".into(),
        in_reply_to: None,
        quoted: None,
        attachments: vec![DraftAttachment {
            filename: "plan.pdf".into(),
            mime: "application/pdf".into(),
            inline_cid: None,
            reduce_file_size: false,
            data: vec![1, 2, 3],
        }],
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    store.save_draft(None, &draft, 100).unwrap();
    // The same bytes queued by both accounts are one file.
    store.enqueue_outgoing(&outgoing(me, b"shared mail"), 0, 0).unwrap();
    let kept = store.enqueue_outgoing(&outgoing(other, b"shared mail"), 0, 0).unwrap();
    assert_eq!(files_under(&blobs), 3);

    store.remove_account(me).unwrap();
    assert_eq!(files_under(&blobs), 1, "only the file the other account still uses is left");
    assert_eq!(store.outgoing_raw(kept).unwrap(), b"shared mail");
}

#[cfg(unix)]
#[test]
fn a_new_store_directory_is_private_and_an_open_one_can_be_made_so() {
    use std::os::unix::fs::PermissionsExt;
    let mode = |dir: &std::path::Path| std::fs::metadata(dir).unwrap().permissions().mode() & 0o777;
    let parent = tempfile::tempdir().unwrap();
    let dir = parent.path().join("store");
    Store::open(&dir).unwrap();
    assert_eq!(mode(&dir), 0o700);

    std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755)).unwrap();
    assert!(rimu_store::restrict_to_owner(&dir).unwrap());
    assert_eq!(mode(&dir), 0o700);
    assert!(!rimu_store::restrict_to_owner(&dir).unwrap(), "already private");
}

/// The orphan purge at the end of one account's pass, and the removal of
/// an account, take only that account's messages: another account may be
/// in the middle of its own pass, with a moved message expunged from one
/// mailbox and not yet seen in the other.
#[test]
fn purging_and_removing_an_account_leave_other_accounts_mid_pass_messages_alone() {
    let (_dir, store, inbox, _) = fixture();
    let me = store.mailbox(inbox).unwrap().account;
    let other = store.add_account("other@example.com", "Other").unwrap();
    let other_inbox = store.upsert_mailbox(other, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let other_archive = store.upsert_mailbox(other, "Archive", Some(MailboxRole::Archive)).unwrap();
    let mine = store.ingest(&at(inbox, 1), b"mine", &parsed("mine@x", &[], "Mine", 1)).unwrap().doc_id;
    let p = parsed("moving@x", &[], "Moving", 2);
    let moving = store.ingest(&at(other_inbox, 1), b"moving", &p).unwrap().doc_id;

    // The other account's pass sees the expunge in its inbox ...
    store.remove_copy(other_inbox, 1).unwrap();
    store.remove_copy(inbox, 1).unwrap();
    // ... while this account's pass ends, and this account is removed.
    assert_eq!(store.purge_orphans(me).unwrap(), vec![mine]);
    store.remove_account(me).unwrap();
    // ... then the other account's pass finds the message in its archive.
    let moved = store.ingest(&at(other_archive, 7), b"moving", &p).unwrap();
    assert_eq!((moved.doc_id, moved.is_new), (moving, false), "the message was kept, not downloaded again");
    assert_eq!(store.raw_message(moving).unwrap(), b"moving");
    assert!(store.purge_orphans(other).unwrap().is_empty());
}

/// A sync still running for an account that was removed cannot store
/// anything for it, and leaves no file behind.
#[test]
fn a_sync_of_a_removed_account_stores_nothing() {
    let (dir, store, inbox, _) = fixture();
    let me = store.mailbox(inbox).unwrap().account;
    store.ingest(&at(inbox, 1), b"before", &parsed("before@x", &[], "Before", 1)).unwrap();
    assert_eq!(store.remove_account(me).unwrap().len(), 1);
    assert_eq!(walk(dir.path().join("messages").as_path()), 0);

    let late = store.ingest(&at(inbox, 2), b"after the removal", &parsed("after@x", &[], "After", 2));
    assert!(matches!(late, Err(StoreError::NotFound(_))), "{late:?}");
    assert!(store.upsert_mailbox(me, "Archive", None).is_err());
    assert_eq!(walk(dir.path().join("messages").as_path()), 0, "the file written for it is gone again");
}

#[test]
fn a_fenced_write_stores_nothing_once_another_pass_changed_the_mailboxs_uidvalidity() {
    let (_dir, store, inbox, _) = fixture();
    let account = store.accounts().unwrap()[0].id;
    store.begin_mailbox_generation(inbox, 1, false).unwrap();
    let pass = store.fence_account(account, Some("me@example.com")).unwrap();
    let Fenced::Done((fence, row)) = store.fence_mailbox(&pass, inbox, "INBOX").unwrap() else { panic!("taken") };
    assert_eq!((fence.uidvalidity(), row.uidvalidity), (Some(1), Some(1)));
    let stored = store.fenced(&fence, || store.ingest(&at(inbox, 1), b"1", &parsed("a@x", &[], "A", 1))).unwrap();
    assert!(matches!(stored, Fenced::Done(_)));

    // Another pass resets the mailbox and stores UIDVALIDITY 2.
    store.reset_mailbox(inbox).unwrap();
    store.begin_mailbox_generation(inbox, 2, false).unwrap();
    let late = store.fenced(&fence, || store.ingest(&at(inbox, 2), b"2", &parsed("b@x", &[], "B", 2))).unwrap();
    assert_eq!(late, Fenced::Superseded(Superseded::MailboxChanged));
    let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(3), highestmodseq: None };
    let late = store.fenced(&fence, || store.set_sync_cursor(inbox, cursor)).unwrap();
    assert_eq!(late, Fenced::Superseded(Superseded::MailboxChanged));
    assert!(store.mailbox_copies(inbox).unwrap().is_empty());
    assert_eq!(store.mailbox(inbox).unwrap().uidvalidity, Some(2));

    // The pass that reset it goes on under its own fence; outside any fence nothing is checked.
    let current = fence.with_uidvalidity(Some(2));
    let renewed = SyncCursor { uidvalidity: Some(2), ..cursor };
    assert!(matches!(store.fenced(&current, || store.set_sync_cursor(inbox, renewed)), Ok(Fenced::Done(()))));
    assert_eq!(store.mailbox(inbox).unwrap().uidnext, Some(3));
    assert!(store.set_flags(inbox, 1, Flags::SEEN, None).is_ok());
}

#[test]
fn a_fence_taken_before_an_account_was_removed_holds_for_no_account_given_its_ids() {
    let (_dir, store, _, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let pass = store.fence_account(account, None).unwrap();
    let Fenced::Done((fence, _)) = store.fence_mailbox(&pass, archive, "Archive").unwrap() else { panic!("taken") };
    assert!(matches!(store.fence_account(account, Some("someone@example.com")), Err(StoreError::NotFound(_))));

    store.remove_account(account).unwrap();
    let newer = store.add_account("other@example.com", "Other").unwrap();
    assert!(newer > account, "account ids are never given out again");
    let new_inbox = store.upsert_mailbox(newer, "INBOX", None).unwrap();
    let new_archive = store.upsert_mailbox(newer, "Archive", None).unwrap();
    assert!(archive < new_inbox && new_inbox < new_archive, "mailbox ids are never given out again");

    assert_eq!(store.fence_broken(&pass), Some(Superseded::AccountRemoved));
    let late = store.fenced(&fence, || store.ingest(&at(archive, 1), b"1", &parsed("a@x", &[], "A", 1))).unwrap();
    assert_eq!(late, Fenced::Superseded(Superseded::AccountRemoved));
    let late = store.fenced(&pass, || store.upsert_mailbox(newer, "Old folder", None)).unwrap();
    assert_eq!(late, Fenced::Superseded(Superseded::AccountRemoved));
    assert!(store.mailbox_copies(archive).unwrap().is_empty());
    assert_eq!(store.mailboxes(newer).unwrap().len(), 2);
    assert!(matches!(
        store.fence_mailbox(&pass, archive, "Archive").unwrap(),
        Fenced::Superseded(Superseded::AccountRemoved)
    ));

    // A pass of the new account is not held back by the old removal.
    let fresh = store.fence_account(newer, Some("other@example.com")).unwrap();
    assert_eq!(store.fence_broken(&fresh), None);
    let Fenced::Done((fence, _)) = store.fence_mailbox(&fresh, new_archive, "Archive").unwrap() else {
        panic!("taken")
    };
    assert!(matches!(
        store.fenced(&fence, || store.ingest(&at(new_archive, 1), b"1", &parsed("a@x", &[], "A", 1))),
        Ok(Fenced::Done(_))
    ));
}

#[test]
fn a_fence_on_a_retired_mailbox_does_not_hold_for_a_new_one_of_its_name() {
    let (_dir, store, inbox, archive) = fixture();
    let account = store.accounts().unwrap()[0].id;
    let pass = store.fence_account(account, None).unwrap();
    let Fenced::Done((fence, _)) = store.fence_mailbox(&pass, archive, "Archive").unwrap() else { panic!("taken") };
    assert_eq!(store.retire_mailboxes(&[archive]).unwrap(), [archive]);
    let renamed = store.upsert_mailbox(account, "Archive", None).unwrap();
    assert!(renamed > archive, "a mailbox id is never given out again");
    let late = store.fenced(&fence, || store.ingest(&at(archive, 1), b"1", &parsed("a@x", &[], "A", 1))).unwrap();
    assert_eq!(late, Fenced::Superseded(Superseded::MailboxChanged));
    // The account itself is untouched: account-wide writes of the pass go on.
    assert!(matches!(store.fenced(&pass, || store.upsert_mailbox(account, "Other", None)), Ok(Fenced::Done(_))));
    assert!(matches!(store.fence_mailbox(&pass, inbox, "INBOX").unwrap(), Fenced::Done(_)));
}
