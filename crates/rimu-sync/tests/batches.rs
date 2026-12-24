//! Actions on many messages at once against the scripted fake IMAP server.

mod fake_imap;
mod synced_account;

use rimu_store::{BatchUndo, Flags, Scope};
use rimu_sync::FlushReport;
use synced_account::{mailbox, message, Fixture};

/// How many messages of a mailbox are unread here.
fn unread(f: &Fixture, name: &str) -> usize {
    let copies = f.core.store().mailbox_copies(f.id(name)).unwrap();
    copies.iter().filter(|(_, flags)| !flags.contains(Flags::SEEN)).count()
}

/// The UIDs that are unread on the server.
fn unread_on_server(f: &Fixture, name: &str) -> Vec<u32> {
    f.on_server(name, |m| {
        m.messages.iter().filter(|(_, msg)| !msg.flags.contains("\\Seen")).map(|(uid, _)| *uid).collect()
    })
}

#[tokio::test(flavor = "multi_thread")]
async fn mark_all_as_read_is_one_command_for_exactly_the_messages_that_were_there() {
    // UID 4 is one this app has not seen: the range around it must not cover it.
    let f = Fixture::new(vec![("INBOX", mailbox("", [1, 2, 3, 5, 6].map(|n| (n, message(n, "")))))]).await;
    let queued = f.core.store().enqueue_mark_all_read(Scope::Mailbox(f.id("INBOX")), 0, 0).unwrap();
    f.on_server("INBOX", |m| {
        m.messages.insert(4, message(4, ""));
        m.messages.insert(7, message(7, ""));
    });
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 5, rejected: 0 });
    assert_eq!(unread_on_server(&f, "INBOX"), vec![4, 7]);
    assert_eq!(f.on_server("INBOX", |m| m.changes.clone()), vec!["UID STORE 1:3,5:6 +FLAGS.SILENT (\\Seen)"]);
    let status = f.core.store().batch_status(queued.batch.unwrap()).unwrap().unwrap();
    assert_eq!((status.total, status.waiting, status.refused), (5, 0, 0));

    // Undone after it was sent: the same messages are unread again.
    let undone = f.core.undo_batch(queued.batch.unwrap()).unwrap();
    assert_eq!(undone, BatchUndo { undone: 5, too_late: 0 });
    assert_eq!(unread(&f, "INBOX"), 5);
    assert_eq!(f.flush().await.unwrap().applied, 5);
    assert_eq!(unread_on_server(&f, "INBOX"), vec![1, 2, 3, 4, 5, 6, 7]);
}

/// The connection breaks between two commands: what was sent stays sent, and
/// the next connection sends only the rest.
#[tokio::test(flavor = "multi_thread")]
async fn a_broken_connection_in_the_middle_is_picked_up_where_it_stopped() {
    let f = Fixture::new(vec![("INBOX", mailbox("", (1..=1_100).map(|n| (n, message(n, "")))))]).await;
    let queued = f.core.store().enqueue_mark_all_read(Scope::Mailbox(f.id("INBOX")), 0, 0).unwrap();
    f.on_server("INBOX", |m| m.drop_after_stores = Some(1));
    f.flush().await.unwrap_err();
    let status = f.core.store().batch_status(queued.batch.unwrap()).unwrap().unwrap();
    assert_eq!((status.total, status.waiting), (1_100, 600));
    assert!(status.last_error.is_some());
    assert_eq!(unread(&f, "INBOX"), 0, "still shown as read");

    f.on_server("INBOX", |m| {
        m.drop_after_stores = None;
        m.changes.clear();
    });
    assert_eq!(f.flush().await.unwrap().applied, 600);
    assert!(unread_on_server(&f, "INBOX").is_empty());
    let sent = ["501:1000", "1001:1100"].map(|set| format!("UID STORE {set} +FLAGS.SILENT (\\Seen)"));
    assert_eq!(f.on_server("INBOX", |m| m.changes.clone()), sent);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refused_batch_is_rolled_back_with_the_servers_reason() {
    let f = Fixture::new(vec![
        ("INBOX", mailbox("", [1, 2].map(|n| (n, message(n, ""))))),
        ("Read only", mailbox("", [3, 4].map(|n| (n, message(n, ""))))),
    ])
    .await;
    f.on_server("Read only", |m| m.refuse_store = true);
    let scope = [f.id("INBOX"), f.id("Read only")];
    let queued = f.core.store().enqueue_mark_all_read(Scope::Mailboxes(&scope), 0, 0).unwrap();
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 2, rejected: 2 });
    assert_eq!((unread(&f, "INBOX"), unread(&f, "Read only")), (0, 2));
    let status = f.core.store().batch_status(queued.batch.unwrap()).unwrap().unwrap();
    assert_eq!((status.waiting, status.refused), (0, 2));
    assert!(status.last_error.unwrap().contains("flags cannot be changed"));
}

/// UIDs of the old numbering name other messages: nothing is sent.
#[tokio::test(flavor = "multi_thread")]
async fn a_batch_is_not_sent_to_a_renumbered_mailbox() {
    let f = Fixture::new(vec![("INBOX", mailbox("", [1, 2].map(|n| (n, message(n, "")))))]).await;
    let queued = f.core.store().enqueue_mark_all_read(Scope::Mailbox(f.id("INBOX")), 0, 0).unwrap();
    f.on_server("INBOX", |m| m.uidvalidity = 2);
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 0, rejected: 2 });
    assert!(f.on_server("INBOX", |m| m.changes.is_empty()));
    assert_eq!(unread(&f, "INBOX"), 2);
    assert_eq!(f.core.store().batch_status(queued.batch.unwrap()).unwrap().unwrap().refused, 2);
}

/// Sync before the batch is sent keeps the local read marks.
#[tokio::test(flavor = "multi_thread")]
async fn sync_inside_the_undo_window_leaves_the_batch_alone() {
    let f = Fixture::new(vec![("INBOX", mailbox("", [1, 2].map(|n| (n, message(n, "")))))]).await;
    let queued = f
        .core
        .mark_all_read(Scope::Mailbox(f.id("INBOX")), std::time::Duration::from_secs(3_600))
        .unwrap();
    assert_eq!(f.sync().await.flag_changes, 0);
    assert_eq!((unread(&f, "INBOX"), unread_on_server(&f, "INBOX").len()), (0, 2));
    f.core.undo_batch(queued.batch.unwrap()).unwrap();
    f.sync().await;
    assert_eq!((unread(&f, "INBOX"), unread_on_server(&f, "INBOX").len()), (2, 2));
}
