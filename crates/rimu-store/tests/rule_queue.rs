//! Integration tests for the marks that tell the rules step what to look at.

use rimu_model::{Address, ParsedAttachment, ParsedMessage};
use rimu_store::{AccountId, Arrival, Flags, Location, MailboxId, MailboxRole, Store};

/// Build a parsed message from Anna with the given id and subject.
fn parsed(message_id: &str, subject: &str) -> ParsedMessage {
    ParsedMessage {
        message_id: message_id.to_string(),
        date: Some(100),
        subject: subject.to_string(),
        from: vec![Address { name: Some("Anna".into()), email: Some("anna@example.com".into()) }],
        ..Default::default()
    }
}

/// Build a location with no flags.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::default(), modseq: None }
}

/// A store with one account, an inbox and an "All Mail".
fn fixture() -> (tempfile::TempDir, Store, AccountId, MailboxId, MailboxId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let all = store.upsert_mailbox(account, "All Mail", Some(MailboxRole::All)).unwrap();
    (dir, store, account, inbox, all)
}

/// Subjects of the messages waiting for the rules step.
fn pending(store: &Store, account: AccountId) -> Vec<String> {
    store.rules_pending(account).unwrap().into_iter().map(|m| m.subject).collect()
}

#[test]
fn only_new_mail_in_the_inbox_waits_for_the_rules() {
    for arrival in Arrival::ALL {
        let (_dir, store, account, inbox, all) = fixture();
        store.ingest_as(&at(inbox, 1), b"one", &parsed("1@x", "In the inbox"), arrival).unwrap();
        store.ingest_as(&at(all, 1), b"two", &parsed("2@x", "Elsewhere"), arrival).unwrap();
        let expected: Vec<&str> = match arrival {
            Arrival::Existing => vec![],
            Arrival::New => vec!["In the inbox"],
        };
        assert_eq!(pending(&store, account), expected, "{arrival:?}");
    }
}

#[test]
fn the_plain_ingest_never_queues_for_rules() {
    let (_dir, store, account, inbox, _) = fixture();
    store.ingest(&at(inbox, 1), b"one", &parsed("1@x", "Imported")).unwrap();
    store.link_copy(&at(inbox, 2), 1).unwrap();
    assert!(pending(&store, account).is_empty());
}

#[test]
fn a_pending_message_is_listed_with_its_inbox_copy_until_finished() {
    let (_dir, store, account, inbox, all) = fixture();
    let other = store.add_account("work@example.com", "Work").unwrap();
    let work_inbox = store.upsert_mailbox(other, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    store.ingest_as(&at(work_inbox, 1), b"work", &parsed("w@x", "Work mail"), Arrival::New).unwrap();
    let stored = store.ingest_as(&at(inbox, 7), b"one", &parsed("1@x", "Hello"), Arrival::New).unwrap();
    store.link_copy_as(&at(all, 3), stored.doc_id, Arrival::New).unwrap();

    let waiting = store.rules_pending(account).unwrap();
    assert_eq!(waiting.len(), 1, "another account's mail is not listed");
    let message = &waiting[0];
    assert_eq!((message.doc_id, message.thread, message.mailbox), (stored.doc_id, stored.thread, inbox));
    assert_eq!(
        (
            message.from_name.as_deref(),
            message.from_email.as_deref(),
            message.subject.as_str(),
            message.has_attachments
        ),
        (Some("Anna"), Some("anna@example.com"), "Hello", false)
    );

    store.finish_rules(&[stored.doc_id]).unwrap();
    assert!(pending(&store, account).is_empty());
    assert_eq!(pending(&store, other), ["Work mail"]);
    // The same message seen again in the Inbox (moved back by the user) is not queued again.
    store.remove_copy(inbox, 7).unwrap();
    store.ingest_as(&at(inbox, 8), b"one", &parsed("1@x", "Hello"), Arrival::New).unwrap();
    store.link_copy_as(&at(inbox, 9), stored.doc_id, Arrival::New).unwrap();
    assert!(pending(&store, account).is_empty());
}

#[test]
fn mail_downloaded_from_another_mailbox_first_is_queued_when_its_inbox_copy_follows() {
    // By a download of the same bytes, and by a proven copy (Gmail).
    for linked in [false, true] {
        let (_dir, store, account, inbox, all) = fixture();
        let stored = store.ingest_as(&at(all, 1), b"one", &parsed("1@x", "Raced"), Arrival::New).unwrap();
        assert!(pending(&store, account).is_empty());
        if linked {
            store.link_copy_as(&at(inbox, 1), stored.doc_id, Arrival::New).unwrap();
        } else {
            let again = store.ingest_as(&at(inbox, 1), b"one", &parsed("1@x", "Raced"), Arrival::New).unwrap();
            assert!(!again.is_new);
        }
        assert_eq!(pending(&store, account), ["Raced"], "linked: {linked}");
    }
}

#[test]
fn fresh_mail_the_inbox_did_not_show_is_settled_up_to_the_mark() {
    let (_dir, store, account, inbox, all) = fixture();
    let archived = store.ingest_as(&at(all, 1), b"one", &parsed("1@x", "Filed by the server"), Arrival::New).unwrap();
    let mark = store.latest_message_id().unwrap();
    let raced = store.ingest_as(&at(all, 2), b"two", &parsed("2@x", "Raced"), Arrival::New).unwrap();
    assert_eq!(store.settle_fresh_arrivals(account, mark).unwrap(), 1);
    // Moved into the Inbox by the user long after: left alone.
    store.link_copy_as(&at(inbox, 1), archived.doc_id, Arrival::New).unwrap();
    assert!(pending(&store, account).is_empty());
    // Stored after the mark: its Inbox copy still counts as new mail.
    store.link_copy_as(&at(inbox, 2), raced.doc_id, Arrival::New).unwrap();
    assert_eq!(pending(&store, account), ["Raced"]);
}

#[test]
fn pending_mail_that_left_the_inbox_is_dropped_from_the_queue() {
    let (_dir, store, account, inbox, all) = fixture();
    store.ingest_as(&at(inbox, 1), b"one", &parsed("1@x", "Stays"), Arrival::New).unwrap();
    let gone = store.ingest_as(&at(inbox, 2), b"two", &parsed("2@x", "Leaves"), Arrival::New).unwrap();
    store.enqueue_move(inbox, gone.doc_id, all, 0, 0).unwrap();
    assert_eq!(pending(&store, account), ["Stays"]);
    assert_eq!(store.drop_rules_pending_outside_inbox(account).unwrap(), 1);
    assert_eq!(store.drop_rules_pending_outside_inbox(account).unwrap(), 0);
    assert_eq!(pending(&store, account), ["Stays"]);
}

/// Mail that goes back into the Inbox was not seen there by a look that
/// began before: it goes on waiting for the rules until the next one.
#[test]
fn pending_mail_on_its_way_back_into_the_inbox_goes_on_waiting() {
    let (_dir, store, account, inbox, all) = fixture();
    let mail = store.ingest_as(&at(inbox, 1), b"one", &parsed("1@x", "Back"), Arrival::New).unwrap().doc_id;
    let away = store.enqueue_move(inbox, mail, all, 0, 0).unwrap();
    store.complete_action(away, Some(4)).unwrap();
    let back = store.reverse_action(away, 0).unwrap().unwrap();
    assert_eq!(store.drop_rules_pending_outside_inbox(account).unwrap(), 0, "on its way");
    let too_early = store.start_reading().unwrap();
    store.complete_action(back, None).unwrap();
    let uidvalidity = store.mailbox(inbox).unwrap().uidvalidity;
    store.mailbox_was_read(inbox, too_early, uidvalidity).unwrap();
    assert_eq!(store.drop_rules_pending_outside_inbox(account).unwrap(), 0, "not looked for since");
    store.mailbox_was_read(inbox, store.start_reading().unwrap(), uidvalidity).unwrap();
    assert_eq!(store.drop_rules_pending_outside_inbox(account).unwrap(), 1);
}

#[test]
fn inbox_messages_and_their_attachment_names_are_listed_once() {
    let (_dir, store, account, inbox, all) = fixture();
    let mut with_files = parsed("1@x", "Files");
    with_files.attachments = vec![
        ParsedAttachment {
            filename: Some("logo.png".into()),
            mime: "image/png".into(),
            inline: true,
            ..Default::default()
        },
        ParsedAttachment { filename: Some("Report.pdf".into()), mime: "application/pdf".into(), ..Default::default() },
        ParsedAttachment { filename: None, mime: "application/octet-stream".into(), ..Default::default() },
        ParsedAttachment { filename: Some("notes.txt".into()), mime: "text/plain".into(), ..Default::default() },
    ];
    let files = store.ingest(&at(inbox, 1), b"one", &with_files).unwrap();
    store.link_copy(&at(inbox, 2), files.doc_id).unwrap();
    store.link_copy(&at(all, 1), files.doc_id).unwrap();
    store.ingest(&at(inbox, 3), b"two", &parsed("2@x", "Plain")).unwrap();
    store.ingest(&at(all, 2), b"three", &parsed("3@x", "Archived")).unwrap();
    let moved_in = store.ingest(&at(all, 3), b"four", &parsed("4@x", "On its way in")).unwrap();
    store.enqueue_move(all, moved_in.doc_id, inbox, 0, 0).unwrap();

    let listed = store.inbox_messages(account).unwrap();
    assert_eq!(listed.iter().map(|m| m.subject.as_str()).collect::<Vec<_>>(), ["Files", "Plain"]);
    assert!(listed[0].has_attachments && !listed[1].has_attachments);
    let names = store.inbox_attachment_names(account).unwrap();
    assert_eq!(names.len(), 1);
    assert_eq!(names[&files.doc_id], ["Report.pdf", "notes.txt"]);
}

#[test]
fn quiet_messages_are_left_out_of_what_notifications_read() {
    let (_dir, store, account, inbox, _) = fixture();
    let mark = store.latest_message_id().unwrap();
    let loud = store.ingest_as(&at(inbox, 1), b"one", &parsed("1@x", "Loud"), Arrival::New).unwrap();
    let quiet = store.ingest_as(&at(inbox, 2), b"two", &parsed("2@x", "Quiet"), Arrival::New).unwrap();
    assert!(!store.is_quiet(quiet.doc_id).unwrap());
    assert!(store.set_quiet(quiet.doc_id).unwrap());
    assert!(!store.set_quiet(quiet.doc_id).unwrap(), "already quiet");
    assert!(!store.set_quiet(999).unwrap(), "unknown message");
    assert!(
        store.is_quiet(quiet.doc_id).unwrap() && !store.is_quiet(loud.doc_id).unwrap() && !store.is_quiet(999).unwrap()
    );
    let notified: Vec<String> =
        store.inbox_messages_after(account, mark, 10).unwrap().into_iter().map(|(m, _)| m.subject).collect();
    assert_eq!(notified, ["Loud"]);
}

#[test]
fn mail_sent_to_oneself_waits_for_the_rules_when_its_inbox_copy_arrives() {
    // The server's copy has the same bytes as the one filed after sending, or
    // other bytes under the same Message-ID (Gmail's own copy).
    for server_bytes in [&b"note"[..], &b"note as the server stores it"[..]] {
        let (_dir, store, account, inbox, _) = fixture();
        store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
        let note = parsed("note@x", "Note to self");
        store.file_sent_locally(account, rimu_store::OutboxId(1), b"note", &note).unwrap().unwrap();
        assert!(pending(&store, account).is_empty(), "filing it locally queues nothing");

        let stored = store.ingest_as(&at(inbox, 1), server_bytes, &note, Arrival::New).unwrap();
        assert!(!stored.is_new, "the server copy takes over the filed message");
        assert_eq!(pending(&store, account), vec!["Note to self"]);
    }
}

#[test]
fn sent_mail_whose_server_copy_is_only_in_sent_does_not_wait_for_the_rules() {
    let (_dir, store, account, inbox, _) = fixture();
    let sent = store.upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    let mail = parsed("out@x", "To someone else");
    store.file_sent_locally(account, rimu_store::OutboxId(1), b"out", &mail).unwrap().unwrap();
    store.ingest_as(&at(sent, 5), b"out", &mail, Arrival::New).unwrap();
    assert!(pending(&store, account).is_empty());

    // Old mail of one's own that later turns up in the Inbox is not new mail.
    store.settle_fresh_arrivals(account, 1_000).unwrap();
    store.link_copy_as(&at(inbox, 9), 1, Arrival::New).unwrap();
    assert!(pending(&store, account).is_empty());
}
