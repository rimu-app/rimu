//! Deleting for good against the scripted fake IMAP server: only what was
//! confirmed is deleted, whatever happens on the way.

mod fake_imap;
mod synced_account;

use fake_imap::{FakeMailbox, FakeMessage};
use rimu_store::{BatchId, BatchStatus, BatchUndo, DeletionPart, DeletionScope};
use rimu_sync::FlushReport;
use synced_account::{mailbox, message, now, Fixture};

/// The UIDs in a mailbox here.
fn here(f: &Fixture, name: &str) -> Vec<u32> {
    f.core.store().mailbox_copies(f.id(name)).unwrap().into_iter().map(|(uid, _)| uid).collect()
}

/// The UIDs in a mailbox on the server.
fn on_server(f: &Fixture, name: &str) -> Vec<u32> {
    f.on_server(name, |m| m.messages.keys().copied().collect())
}

/// The commands that changed a mailbox on the server, forgetting them.
fn changes(f: &Fixture, name: &str) -> Vec<String> {
    f.on_server(name, |m| std::mem::take(&mut m.changes))
}

/// What emptying a mailbox would delete.
fn plan(f: &Fixture, name: &str) -> Vec<DeletionPart> {
    f.core.deletion_plan(DeletionScope::Mailboxes(&[f.id(name)])).unwrap().parts
}

/// Empty a mailbox with no undo window. Returns the batch.
fn empty(f: &Fixture, name: &str) -> BatchId {
    f.core.store().enqueue_deletion(&plan(f, name), now(), 0).unwrap().batch.unwrap()
}

/// How far a batch has come.
fn status(f: &Fixture, batch: BatchId) -> BatchStatus {
    f.core.batch_status(batch).unwrap().unwrap()
}

/// A mailbox with the messages `uids`, numbered like their UIDs.
fn filled(attributes: &str, uids: impl IntoIterator<Item = u32>) -> FakeMailbox {
    mailbox(attributes, uids.into_iter().map(|uid| (uid, message(uid, ""))))
}

/// A server with an inbox (message 1) and a Trash (messages 2, 3 and 5).
async fn fixture() -> Fixture {
    Fixture::new(vec![("INBOX", filled("", [1])), ("Trash", filled("\\Trash", [2, 3, 5]))]).await
}

#[tokio::test(flavor = "multi_thread")]
async fn exactly_the_confirmed_messages_are_expunged() {
    let f = fixture().await;
    let confirmed = plan(&f, "Trash");
    // Between the question and the answer, and between the answer and the
    // sending, more mail comes in; and another client marks one deleted.
    f.on_server("Trash", |m| {
        m.messages.insert(4, message(4, "\\Deleted"));
        m.messages.insert(6, message(6, ""));
    });
    f.sync().await;
    let batch = f.core.store().enqueue_deletion(&confirmed, now(), 0).unwrap().batch.unwrap();
    f.on_server("Trash", |m| m.messages.insert(7, message(7, "")));
    assert_eq!(here(&f, "Trash"), vec![6]);

    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 3, rejected: 0 });
    assert_eq!(on_server(&f, "Trash"), vec![4, 6, 7]);
    assert_eq!(changes(&f, "Trash"), ["UID STORE 2:3,5 +FLAGS.SILENT (\\Deleted)", "UID EXPUNGE 2:3,5"]);
    assert_eq!((status(&f, batch).waiting, status(&f, batch).refused), (0, 0));
    assert_eq!(f.core.undo_batch(batch).unwrap(), BatchUndo { undone: 0, too_late: 3 });

    // The rows and files go with the next pass; the rest is untouched.
    let report = f.sync().await;
    assert_eq!((report.deleted_messages, report.downloaded), (3, 1), "{report:?}");
    assert_eq!((here(&f, "INBOX"), here(&f, "Trash")), (vec![1], vec![6, 7]));
    assert!(f.core.store().docs_being_deleted().unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn an_undone_deletion_sends_nothing_and_sync_waits_for_the_answer() {
    let f = fixture().await;
    let parts = plan(&f, "Trash");
    let batch = f.core.delete_for_good(&parts, std::time::Duration::from_secs(3_600)).unwrap().batch.unwrap();
    let report = f.sync().await;
    assert_eq!((report.downloaded, report.deleted_messages), (0, 0), "neither back nor purged: {report:?}");
    assert!(here(&f, "Trash").is_empty());
    assert_eq!(f.core.undo_batch(batch).unwrap(), BatchUndo { undone: 3, too_late: 0 });
    f.sync().await;
    assert_eq!((here(&f, "Trash"), on_server(&f, "Trash")), (vec![2, 3, 5], vec![2, 3, 5]));
    assert!(changes(&f, "Trash").is_empty());
}

/// Without UIDPLUS a plain EXPUNGE would remove what others marked.
#[tokio::test(flavor = "multi_thread")]
async fn without_uidplus_messages_are_marked_and_nothing_is_expunged() {
    let f = fixture().await;
    f.on_server("Trash", |m| {
        m.no_uidplus = true;
        m.messages.insert(4, message(4, "\\Deleted"));
    });
    empty(&f, "Trash");
    assert_eq!(f.flush().await.unwrap().applied, 3);
    assert_eq!(changes(&f, "Trash"), ["UID STORE 2:3,5 +FLAGS.SILENT (\\Deleted)"]);
    assert_eq!(on_server(&f, "Trash"), vec![2, 3, 4, 5]);
    let report = f.sync().await;
    assert_eq!((report.downloaded, report.deleted_messages), (0, 3), "gone here all the same: {report:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_renumbered_mailbox_loses_nothing() {
    let f = fixture().await;
    let batch = empty(&f, "Trash");
    f.on_server("Trash", |m| m.uidvalidity = 2);
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 0, rejected: 3 });
    assert!(changes(&f, "Trash").is_empty());
    assert_eq!(status(&f, batch).last_error.as_deref(), Some("the mailbox was renumbered on the server"));
    f.sync().await;
    assert_eq!((here(&f, "Trash"), on_server(&f, "Trash")), (vec![2, 3, 5], vec![2, 3, 5]));

    // The same when a sync finds out first, inside the undo window.
    let batch = f.core.store().enqueue_deletion(&plan(&f, "Trash"), now(), 3_600).unwrap().batch.unwrap();
    f.on_server("Trash", |m| m.uidvalidity = 3);
    f.sync().await;
    assert_eq!((status(&f, batch).waiting, status(&f, batch).refused), (0, 3));
    assert_eq!((here(&f, "Trash"), on_server(&f, "Trash")), (vec![2, 3, 5], vec![2, 3, 5]));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_refusal_brings_the_messages_back_unmarked() {
    let f = fixture().await;
    f.on_server("Trash", |m| m.refuse_expunge = true);
    let batch = empty(&f, "Trash");
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 0, rejected: 3 });
    assert!(status(&f, batch).last_error.unwrap().contains("cannot be expunged"));
    assert_eq!(here(&f, "Trash"), vec![2, 3, 5]);
    assert!(f.on_server("Trash", |m| m.messages.values().all(|msg| !msg.flags.contains("\\Deleted"))));
    f.sync().await;
    assert_eq!(here(&f, "Trash"), vec![2, 3, 5], "and the next sync leaves them");

    f.on_server("Trash", |m| m.refuse_store = true);
    empty(&f, "Trash");
    assert_eq!(f.flush().await.unwrap().rejected, 3);
    assert_eq!(here(&f, "Trash"), vec![2, 3, 5]);
}

/// A server that is busy is asked again later; until then undo works.
#[tokio::test(flavor = "multi_thread")]
async fn a_deletion_the_server_puts_off_can_still_be_undone() {
    let f = fixture().await;
    f.on_server("Trash", |m| m.busy = true);
    let batch = empty(&f, "Trash");
    assert_eq!(f.flush().await.unwrap(), FlushReport::default());
    assert_eq!((status(&f, batch).waiting, status(&f, batch).unsent), (3, 3));
    assert_eq!(f.core.undo_batch(batch).unwrap().undone, 3);
}

/// The connection breaks in the middle of a large Trash: what was deleted
/// stays deleted, the rest cannot be undone where it may have been sent, and
/// the next connection finishes the job.
#[tokio::test(flavor = "multi_thread")]
async fn a_large_trash_is_deleted_in_parts_across_connections() {
    let f = Fixture::new(vec![("Trash", filled("\\Trash", 1..=1_200))]).await;
    let batch = empty(&f, "Trash");
    f.on_server("Trash", |m| m.drop_after_stores = Some(1));
    f.flush().await.unwrap_err();
    assert_eq!(on_server(&f, "Trash"), (501..=1_200).collect::<Vec<_>>());
    let state = status(&f, batch);
    assert_eq!((state.total, state.waiting, state.unsent), (1_200, 700, 200));
    assert!(state.last_error.is_some());

    // The last 200 were not sent: undo brings just those back.
    assert_eq!(f.core.undo_batch(batch).unwrap(), BatchUndo { undone: 200, too_late: 1_000 });
    f.on_server("Trash", |m| m.drop_after_stores = None);
    assert_eq!(f.flush().await.unwrap().applied, 500);
    assert_eq!(on_server(&f, "Trash"), (1_001..=1_200).collect::<Vec<_>>());
    assert_eq!(here(&f, "Trash"), (1_001..=1_200).collect::<Vec<_>>());
}

/// The server deleted the messages but its answer was lost.
#[tokio::test(flavor = "multi_thread")]
async fn a_lost_answer_is_settled_by_the_next_connection() {
    let f = fixture().await;
    let batch = empty(&f, "Trash");
    f.on_server("Trash", |m| m.drop_after_expunge = true);
    f.flush().await.unwrap_err();
    assert_eq!(f.core.undo_batch(batch).unwrap(), BatchUndo { undone: 0, too_late: 3 }, "not promised back");
    f.on_server("Trash", |m| m.drop_after_expunge = false);
    changes(&f, "Trash");
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 3, rejected: 0 });
    assert!(changes(&f, "Trash").is_empty(), "nothing left to do");
    assert_eq!(f.sync().await.deleted_messages, 3);
}

/// A message moved out of Trash elsewhere meanwhile is not there to delete.
#[tokio::test(flavor = "multi_thread")]
async fn a_message_restored_by_another_client_is_kept() {
    let f = fixture().await;
    empty(&f, "Trash");
    let restored = f.on_server("Trash", |m| m.messages.remove(&3).unwrap());
    f.on_server("INBOX", |m| m.messages.insert(2, restored));
    f.sync().await;
    assert_eq!((on_server(&f, "INBOX"), on_server(&f, "Trash")), (vec![1, 2], vec![]));
    assert_eq!((here(&f, "INBOX"), here(&f, "Trash")), (vec![1, 2], vec![]));
    assert!(f.core.store().docs_being_deleted().unwrap().is_empty());
}

/// Elsewhere than on Gmail a copy in another folder is a message of its own.
#[tokio::test(flavor = "multi_thread")]
async fn a_copy_in_another_folder_stays() {
    let f = Fixture::new(vec![("INBOX", filled("", [1])), ("Trash", mailbox("\\Trash", [(9, message(1, ""))]))]).await;
    empty(&f, "Trash");
    let report = f.sync().await;
    assert_eq!((report.actions_applied, report.deleted_messages), (1, 0), "{report:?}");
    assert_eq!((here(&f, "INBOX"), on_server(&f, "INBOX"), on_server(&f, "Trash")), (vec![1], vec![1], vec![]));
}

/// A mailbox that stopped being Trash after the user confirmed.
#[tokio::test(flavor = "multi_thread")]
async fn a_mailbox_that_is_no_longer_trash_is_not_deleted_from() {
    let f = fixture().await;
    let batch = empty(&f, "Trash");
    f.core.store().upsert_mailbox(f.account, "Trash", None).unwrap();
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 0, rejected: 3 });
    assert!(changes(&f, "Trash").is_empty());
    assert_eq!(status(&f, batch).last_error.as_deref(), Some("only mail in Trash or Spam can be deleted for good"));
    assert_eq!(here(&f, "Trash"), vec![2, 3, 5]);
}

/// Spam is emptied like Trash, and the two are independent.
#[tokio::test(flavor = "multi_thread")]
async fn spam_is_emptied_and_trash_stays() {
    let f = Fixture::new(vec![("Spam", filled("\\Junk", [1, 2])), ("Trash", filled("\\Trash", [3]))]).await;
    empty(&f, "Spam");
    assert_eq!(f.flush().await.unwrap().applied, 2);
    assert_eq!((on_server(&f, "Spam"), on_server(&f, "Trash")), (vec![], vec![3]));
}

/// A Gmail message; the same number is the same message in every mailbox.
fn gmail(number: u32) -> FakeMessage {
    FakeMessage { gmail_id: Some(1_000 + u64::from(number)), ..message(number, "") }
}

/// A Gmail server where message 1 is only in Trash, message 2 is in Trash
/// and still in All Mail as far as this device knows, and message 3 in
/// Trash and under the label Clients.
async fn gmail_fixture() -> Fixture {
    Fixture::new(vec![
        ("[Gmail]/All Mail", mailbox("\\All", [(20, gmail(2)), (90, gmail(9))])),
        ("Clients", mailbox("", [(30, gmail(3))])),
        ("[Gmail]/Trash", mailbox("\\Trash", [(1, gmail(1)), (2, gmail(2)), (3, gmail(3))])),
    ])
    .await
}

/// On Gmail deleting from Trash takes a message from everywhere, so the
/// server is asked whether it still is anywhere else.
#[tokio::test(flavor = "multi_thread")]
async fn a_gmail_message_with_another_label_is_not_deleted() {
    let f = gmail_fixture().await;
    f.on_server("[Gmail]/All Mail", |m| m.messages.remove(&20));
    let batch = empty(&f, "[Gmail]/Trash");
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 2, rejected: 1 });
    assert_eq!((on_server(&f, "[Gmail]/Trash"), on_server(&f, "Clients")), (vec![3], vec![30]));
    assert_eq!(on_server(&f, "[Gmail]/All Mail"), vec![90]);
    assert_eq!(here(&f, "[Gmail]/Trash"), vec![3]);
    let state = status(&f, batch);
    assert_eq!(state.refused, 1);
    assert!(state.last_error.unwrap().contains("also in another mailbox"));
    assert!(changes(&f, "Clients").is_empty() && changes(&f, "[Gmail]/All Mail").is_empty());
    f.sync().await;
    assert_eq!((here(&f, "[Gmail]/Trash"), here(&f, "Clients")), (vec![3], vec![30]));
}

/// While the server cannot say whether a message is elsewhere, it waits.
#[tokio::test(flavor = "multi_thread")]
async fn a_gmail_message_is_not_deleted_while_its_other_labels_are_unknown() {
    let f = gmail_fixture().await;
    f.on_server("[Gmail]/All Mail", |m| m.refuse_examine = Some("NO [NOPERM] no access"));
    f.on_server("Clients", |m| {
        m.messages.clear();
        m.uidvalidity = 7;
    });
    let batch = empty(&f, "[Gmail]/Trash");
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 1, rejected: 0 });
    assert_eq!(on_server(&f, "[Gmail]/Trash"), vec![2, 3]);
    let state = status(&f, batch);
    assert_eq!((state.waiting, state.unsent), (2, 2), "and can be undone");
    assert!(state.last_error.unwrap().contains("could not check"));
}
