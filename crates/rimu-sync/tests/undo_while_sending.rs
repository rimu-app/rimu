//! Undoing an action while its commands are under way, against the scripted
//! fake IMAP server: up to the claim nothing is sent, and from then on the
//! opposite follows, so the user gets what they asked for either way.

mod fake_imap;
mod move_outcomes;
mod synced_account;
mod undo_outcomes;

use std::future::Future;
use std::sync::Arc;
use std::time::Duration;

use rimu_core::Core;
use rimu_store::{ActionId, ActionKind, BatchUndo, Flags, MailboxId, Scope};
use rimu_sync::{FlushReport, SyncReport};
use synced_account::{mailbox, message, now, Fixture};
use tokio::sync::Barrier;

use fake_imap::{FakeMailbox, FakeMessage, Fault, FaultKind};

/// An account with message 1, flagged, in the Inbox and message 2 in Archive.
async fn account() -> Fixture {
    Fixture::new(vec![
        ("INBOX", mailbox("", [(1, message(1, "\\Flagged"))])),
        ("Archive", mailbox("\\Archive", [(2, message(2, ""))])),
    ])
    .await
}

/// A Gmail account: message 1 is in the Inbox and in All Mail, "Work" is empty.
async fn gmail() -> Fixture {
    let copy = || FakeMessage { gmail_id: Some(77), ..message(1, "") };
    Fixture::new(vec![
        ("INBOX", mailbox("", [(1, copy())])),
        ("Work", mailbox("", [])),
        ("All Mail", mailbox("\\All", [(5, copy())])),
    ])
    .await
}

/// Which answer of the server is held back while a test undoes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Held {
    /// To SELECT: no command of the action was sent yet.
    Select,
    /// To the first command that changes something, which was carried out.
    Change,
}

/// Send the due actions and undo while an answer from a mailbox is held.
///
/// Inputs: the account, the mailbox, the answer and what to do meanwhile.
/// Returns what the flush reported and what `meanwhile` returned.
async fn flush_and_meanwhile<T>(f: &Fixture, name: &str, held: Held, meanwhile: impl FnOnce(&Core) -> T) -> (FlushReport, T) {
    let pause = Arc::new(Barrier::new(2));
    f.on_server(name, |m| match held {
        Held::Select => m.select_pause = Some(pause.clone()),
        Held::Change => m.change_pause = Some(pause.clone()),
    });
    let acting = async {
        pause.wait().await;
        f.on_server(name, |m| (m.select_pause, m.change_pause) = (None, None));
        let done = meanwhile(&f.core);
        pause.wait().await;
        done
    };
    let (flushed, done) = tokio::join!(f.flush(), acting);
    (flushed.unwrap(), done)
}

/// Run a sync and do something else while it opens a mailbox.
///
/// Inputs: the account, the mailbox and what happens meanwhile. The sync has
/// read the mailboxes before that one by then. Returns its report.
async fn sync_and_meanwhile(f: &Fixture, name: &str, meanwhile: impl Future<Output = ()>) -> SyncReport {
    let pause = Arc::new(Barrier::new(2));
    f.on_server(name, |m| m.examine_pause = Some(pause.clone()));
    let acting = async {
        pause.wait().await;
        f.on_server(name, |m| m.examine_pause = None);
        meanwhile.await;
        pause.wait().await;
    };
    tokio::join!(f.sync(), acting).0
}

/// The numbers of the messages in a mailbox on the server, sorted.
fn on_server(f: &Fixture, name: &str) -> Vec<String> {
    let subject = |raw: &[u8]| {
        let text = String::from_utf8_lossy(raw).into_owned();
        text.lines().find_map(|line| line.strip_prefix("Subject: ").map(String::from)).unwrap()
    };
    let mut found = f.on_server(name, |m| {
        m.messages.values().filter(|m| !m.flags.contains("\\Deleted")).map(|m| subject(&m.raw)).collect::<Vec<_>>()
    });
    found.sort();
    found
}

/// The subjects of the messages listed in a mailbox here, sorted.
fn here(f: &Fixture, name: &str) -> Vec<String> {
    let mut found: Vec<String> =
        f.core.store().list_mailbox(f.id(name), 0, 10).unwrap().into_iter().map(|m| m.subject).collect();
    found.sort();
    found
}

/// The message in a mailbox here with this subject.
fn doc(f: &Fixture, mailbox: MailboxId, subject: &str) -> u64 {
    f.core.store().list_mailbox(mailbox, 0, 10).unwrap().into_iter().find(|m| m.subject == subject).unwrap().doc_id
}

/// Check that nothing is queued any more, not even an opposite that waits.
fn assert_nothing_queued(f: &Fixture, case: &str) {
    assert!(f.core.store().due_actions(f.account, i64::MAX).unwrap().is_empty(), "{case}");
    for mailbox in f.core.store().mailboxes(f.account).unwrap() {
        assert!(f.core.store().pending_uids(mailbox.id).unwrap().is_empty(), "{case}: {}", mailbox.name);
    }
}

/// Archive message 1. Returns the action.
fn archive(f: &Fixture) -> ActionId {
    let inbox = f.id("INBOX");
    f.core.move_to(inbox, doc(f, inbox, "Note 1"), f.id("Archive"), Duration::ZERO).unwrap()
}

/// Check that message 1 is in the Inbox and only there, on both sides.
fn assert_back_in_inbox(f: &Fixture, case: &str) {
    assert_eq!((on_server(f, "INBOX"), on_server(f, "Archive")), (vec!["Note 1".into()], vec!["Note 2".into()]), "{case}");
    assert_eq!((here(f, "INBOX"), here(f, "Archive")), (vec!["Note 1".into()], vec!["Note 2".into()]), "{case}");
    assert_nothing_queued(f, case);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_move_undone_before_its_command_is_not_sent() {
    let f = account().await;
    let archived = archive(&f);
    let (flushed, undone) = flush_and_meanwhile(&f, "INBOX", Held::Select, |core| core.undo(archived).unwrap()).await;
    assert!(undone);
    assert_eq!(flushed, FlushReport::default());
    assert_back_in_inbox(&f, "not sent");
    assert_eq!(f.on_server("INBOX", |m| m.messages.keys().copied().collect::<Vec<_>>()), [1], "never moved");
}

/// The server moved the message, but its answer has not come when the user
/// undoes: the message shows in the Inbox at once and is moved back, whether
/// or not the server names the new copy.
#[tokio::test(flavor = "multi_thread")]
async fn a_move_undone_while_the_server_answers_is_moved_back() {
    for no_copyuid in [false, true] {
        let case = format!("no COPYUID: {no_copyuid}");
        let f = account().await;
        f.on_server("INBOX", |m| m.no_copyuid = no_copyuid);
        let archived = archive(&f);
        let (flushed, undone) = flush_and_meanwhile(&f, "INBOX", Held::Change, |core| {
            let undone = core.undo(archived).unwrap();
            (undone, core.undo(archived).unwrap())
        })
        .await;
        assert_eq!(undone, (true, false), "{case}: once");
        assert_eq!(flushed.applied, 1, "{case}");
        assert_eq!((here(&f, "INBOX"), here(&f, "Archive")), (vec!["Note 1".into()], vec!["Note 2".into()]), "{case}");
        assert_eq!(on_server(&f, "Archive"), ["Note 1", "Note 2"], "{case}: the server did move it");

        f.sync().await;
        assert_back_in_inbox(&f, &case);
        f.sync().await;
        assert_back_in_inbox(&f, &case);
        assert!(!f.core.undo(archived).unwrap(), "{case}: nothing left to undo");
    }
}

/// A conversation, archived as one: undone while the server answers the
/// first of its moves, that message goes back and the other is not moved.
#[tokio::test(flavor = "multi_thread")]
async fn an_archived_conversation_undone_while_it_is_sent_comes_back_whole() {
    for no_copyuid in [false, true] {
        let case = format!("conversation, no COPYUID: {no_copyuid}");
        let mut answer = message(3, "");
        answer.raw = [b"In-Reply-To: <1@x>\r\nReferences: <1@x>\r\n".to_vec(), answer.raw].concat();
        let f = Fixture::new(vec![
            ("INBOX", mailbox("", [(1, message(1, "")), (3, answer)])),
            ("Archive", mailbox("\\Archive", [])),
        ])
        .await;
        f.on_server("INBOX", |m| m.no_copyuid = no_copyuid);
        let inbox = f.id("INBOX");
        let thread = f.core.store().list_mailbox(inbox, 0, 10).unwrap()[0].thread;
        let moved = f.core.move_thread_to(inbox, thread, f.id("Archive"), Duration::ZERO).unwrap();
        assert_eq!((moved.len(), here(&f, "INBOX").len()), (2, 0), "{case}");
        let (flushed, undone) = flush_and_meanwhile(&f, "INBOX", Held::Change, |core| {
            moved.iter().rev().map(|action| core.undo(*action).unwrap()).collect::<Vec<_>>()
        })
        .await;
        assert_eq!((undone, flushed.applied), (vec![true, true], 1), "{case}");
        assert_eq!(here(&f, "INBOX"), ["Note 1", "Note 3"], "{case}: back at once");
        f.sync().await;
        assert_eq!((on_server(&f, "INBOX"), on_server(&f, "Archive").len()), (here(&f, "INBOX"), 0), "{case}");
        assert_eq!((here(&f, "INBOX").len(), here(&f, "Archive").len()), (2, 0), "{case}");
        assert_nothing_queued(&f, &case);
    }
}

/// The connection breaks after the server carried out the move. The undo
/// then finds a claimed action whose fate is unknown; the message is back
/// after the next sync, although the server refuses the move sent again.
#[tokio::test(flavor = "multi_thread")]
async fn a_move_undone_after_its_answer_was_lost_is_moved_back() {
    let f = account().await;
    let archived = archive(&f);
    f.on_server("INBOX", |m| m.drop_after_change = true);
    f.flush().await.unwrap_err();
    f.on_server("INBOX", |m| m.drop_after_change = false);
    assert!(f.core.undo(archived).unwrap());
    assert_eq!(here(&f, "INBOX"), ["Note 1"]);
    f.sync().await;
    assert_back_in_inbox(&f, "after the sync");
}

/// The connection breaks at the copy that adds a label, and the server
/// refuses the attempt after the undo for good. Whether the first one was
/// carried out shows once the label's mailbox is synced: the label goes, the
/// copy in the Inbox stays, and nothing waits any longer.
#[tokio::test(flavor = "multi_thread")]
async fn a_label_undone_after_its_answer_was_lost_goes_although_the_retry_is_refused() {
    for carried_out in [true, false] {
        let case = format!("carried out: {carried_out}");
        let f = gmail().await;
        let (inbox, work) = (f.id("INBOX"), f.id("Work"));
        let added = f.core.store().enqueue_add_label(inbox, doc(&f, inbox, "Note 1"), work, 0, 0).unwrap().unwrap();
        f.on_server("INBOX", |m| m.drop_after_change = true);
        f.flush().await.unwrap_err();
        f.on_server("INBOX", |m| (m.drop_after_change, m.refuse_select) = (false, true));
        if !carried_out {
            f.on_server("Work", |m| m.messages.clear());
        }
        assert!(f.core.undo(added).unwrap(), "{case}");
        assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 0, rejected: 1 }, "{case}");
        assert!(here(&f, "Work").is_empty(), "{case}");
        f.on_server("INBOX", |m| m.refuse_select = false);
        f.sync().await;
        for name in ["Work", "INBOX"] {
            let expected: &[&str] = if name == "INBOX" { &["Note 1"] } else { &[] };
            assert_eq!((on_server(&f, name), here(&f, name)), (own(expected), own(expected)), "{case}: {name}");
        }
        assert_nothing_queued(&f, &case);
    }
}

/// A mailbox the server opens but does not list was not looked into: a label
/// and a move whose answers were lost are still undone once it is listed, and
/// nothing is given up before that, whichever of the two mailboxes it was.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_waits_until_its_mailboxes_were_listed() {
    for (label, not_listed) in [(true, "Work"), (false, "Archive"), (false, "INBOX")] {
        let case = format!("label: {label}, not listed: {not_listed}");
        let f = if label { gmail().await } else { account().await };
        let inbox = f.id("INBOX");
        let (dest, action) = if label {
            let note = doc(&f, inbox, "Note 1");
            ("Work", f.core.store().enqueue_add_label(inbox, note, f.id("Work"), 0, 0).unwrap().unwrap())
        } else {
            ("Archive", archive(&f))
        };
        f.on_server("INBOX", |m| m.drop_after_change = true);
        f.flush().await.unwrap_err();
        f.on_server("INBOX", |m| m.drop_after_change = false);
        assert_eq!(on_server(&f, dest)[0], "Note 1", "{case}: carried out");
        assert!(f.core.undo(action).unwrap(), "{case}");
        f.on_server("INBOX", |m| m.refuse_next_select = true);
        assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 0, rejected: 1 }, "{case}");

        f.on_server(not_listed, |m| m.refuse_search = true);
        f.sync().await;
        assert_eq!(on_server(&f, dest)[0], "Note 1", "{case}: not known yet");
        f.on_server(not_listed, |m| m.refuse_search = false);
        f.sync().await;
        f.sync().await;
        if label {
            assert_eq!((on_server(&f, "Work"), here(&f, "Work")), (own(&[]), own(&[])), "{case}");
            assert_eq!((on_server(&f, "INBOX"), here(&f, "INBOX")), (own(&["Note 1"]), own(&["Note 1"])), "{case}");
            assert_nothing_queued(&f, &case);
        } else {
            assert_back_in_inbox(&f, &case);
        }
    }
}

/// The same with every other action: its answer is lost, it is undone, and
/// the attempt after that is refused for good. The message is back as it was
/// on both sides after one sync, with nothing left to send.
#[tokio::test(flavor = "multi_thread")]
async fn what_was_undone_after_a_lost_answer_is_undone_although_the_retry_is_refused() {
    for kind in ["flags", "remove label", "move", "batch"] {
        let f = gmail().await;
        let store = f.core.store();
        let (inbox, work) = (f.id("INBOX"), f.id("Work"));
        let note = doc(&f, inbox, "Note 1");
        // A removed label is taken off through the copy in All Mail.
        let opened = if kind == "remove label" { "All Mail" } else { "INBOX" };
        let (single, batch) = match kind {
            "flags" => (store.enqueue_set_flags(inbox, note, Flags::SEEN, Flags::default(), 0, 0).unwrap(), None),
            "remove label" => (Some(store.enqueue_remove_label(inbox, note, 0, 0).unwrap()), None),
            "move" => (Some(store.enqueue_move(inbox, note, work, 0, 0).unwrap()), None),
            "batch" => (None, store.enqueue_mark_all_read(Scope::Mailbox(inbox), 0, 0).unwrap().batch),
            other => unreachable!("{other}"),
        };
        f.on_server(opened, |m| m.drop_after_change = true);
        f.flush().await.unwrap_err();
        f.on_server(opened, |m| (m.drop_after_change, m.refuse_next_select) = (false, true));
        assert!(single.is_none_or(|action| f.core.undo(action).unwrap()), "{kind}");
        assert!(batch.is_none_or(|batch| f.core.undo_batch(batch).unwrap().undone == 1), "{kind}");
        assert_eq!(f.flush().await.unwrap().rejected, 1, "{kind}");
        f.sync().await;
        assert_eq!((on_server(&f, "INBOX"), here(&f, "INBOX")), (own(&["Note 1"]), own(&["Note 1"])), "{kind}");
        assert!(on_server(&f, "Work").is_empty() && here(&f, "Work").is_empty(), "{kind}");
        let seen = f.on_server("INBOX", |m| m.messages.values().any(|m| m.flags.contains("\\Seen")));
        let read_here = store.mailbox_copies(inbox).unwrap().iter().any(|(_, flags)| flags.contains(Flags::SEEN));
        assert!(!seen && !read_here, "{kind}");
        assert_nothing_queued(&f, kind);
    }
}

/// The same, and then the device is offline for more than a day: the undo
/// waits for the first sync that can tell where the message is.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_that_waits_for_a_sync_does_not_expire_before_it() {
    for (kind, refused) in [("label", true), ("move", true), ("move", false)] {
        let case = format!("{kind}, refused: {refused}");
        let f = gmail().await;
        let store = f.core.store();
        let (inbox, work) = (f.id("INBOX"), f.id("Work"));
        let note = doc(&f, inbox, "Note 1");
        let action = if kind == "label" {
            store.enqueue_add_label(inbox, note, work, 0, 0).unwrap().unwrap()
        } else {
            store.enqueue_move(inbox, note, work, 0, 0).unwrap()
        };
        if refused {
            f.on_server("INBOX", |m| m.drop_after_change = true);
            f.flush().await.unwrap_err();
            f.on_server("INBOX", |m| (m.drop_after_change, m.refuse_next_select) = (false, true));
            assert!(f.core.undo(action).unwrap(), "{case}");
            assert_eq!(f.flush().await.unwrap().rejected, 1, "{case}");
        } else {
            // Moved, but the server did not say where the copy is.
            f.on_server("INBOX", |m| m.no_copyuid = true);
            let (flushed, undone) = flush_and_meanwhile(&f, "INBOX", Held::Change, |core| core.undo(action).unwrap()).await;
            assert_eq!((flushed.applied, undone), (1, true), "{case}");
        }
        f.flush_at(now() + 3 * 86_400).await.unwrap();
        assert_eq!(on_server(&f, "Work"), ["Note 1"], "{case}: nobody looked yet");
        assert_eq!((here(&f, "INBOX"), here(&f, "Work")), (own(&["Note 1"]), own(&[])), "{case}");
        f.sync().await;
        assert_eq!((on_server(&f, "INBOX"), on_server(&f, "Work")), (own(&["Note 1"]), own(&[])), "{case}");
        f.sync().await;
        assert_eq!((here(&f, "INBOX"), here(&f, "Work")), (own(&["Note 1"]), own(&[])), "{case}");
        assert_nothing_queued(&f, &case);
    }
}

/// [`account`] with an empty Junk, which a sync reads last.
async fn account_with_junk() -> Fixture {
    Fixture::new(vec![
        ("INBOX", mailbox("", [(1, message(1, "\\Flagged"))])),
        ("Archive", mailbox("\\Archive", [(2, message(2, ""))])),
        ("Junk", mailbox("\\Junk", [])),
    ])
    .await
}

/// A sync has read Inbox and Work when a move or a label is sent, its answer
/// is lost, it is undone and refused then. What that sync saw is older than
/// all of this, so the undo waits for the next one.
#[tokio::test(flavor = "multi_thread")]
async fn a_sync_that_read_too_early_does_not_end_an_undo() {
    for label in [true, false] {
        let f = gmail().await;
        let store = f.core.store();
        let (inbox, work) = (f.id("INBOX"), f.id("Work"));
        let note = doc(&f, inbox, "Note 1");
        sync_and_meanwhile(&f, "All Mail", async {
            let action = if label {
                store.enqueue_add_label(inbox, note, work, 0, 0).unwrap().unwrap()
            } else {
                store.enqueue_move(inbox, note, work, 0, 0).unwrap()
            };
            f.on_server("INBOX", |m| m.drop_after_change = true);
            f.flush().await.unwrap_err();
            f.on_server("INBOX", |m| (m.drop_after_change, m.refuse_next_select) = (false, true));
            assert!(f.core.undo(action).unwrap(), "label: {label}");
            assert_eq!(f.flush().await.unwrap().rejected, 1, "label: {label}");
        })
        .await;
        assert_eq!(on_server(&f, "Work"), ["Note 1"], "label: {label}: carried out");
        for _ in 0..2 {
            f.sync().await;
        }
        assert_eq!((on_server(&f, "INBOX"), here(&f, "INBOX")), (own(&["Note 1"]), own(&["Note 1"])), "label: {label}");
        assert_eq!((on_server(&f, "Work"), here(&f, "Work")), (own(&[]), own(&[])), "label: {label}");
        assert_nothing_queued(&f, "read too early");
    }
}

/// The same for a message moved without `COPYUID`, which has no copy here
/// until Archive is read again: it is not taken for deleted.
#[tokio::test(flavor = "multi_thread")]
async fn a_sync_that_read_too_early_does_not_drop_a_moved_message() {
    let f = account_with_junk().await;
    let note = doc(&f, f.id("INBOX"), "Note 1");
    sync_and_meanwhile(&f, "Junk", async {
        f.on_server("INBOX", |m| m.no_copyuid = true);
        archive(&f);
        assert_eq!(f.flush().await.unwrap().applied, 1);
    })
    .await;
    f.sync().await;
    assert_eq!(here(&f, "Archive"), ["Note 1", "Note 2"]);
    assert_eq!(doc(&f, f.id("Archive"), "Note 1"), note, "the same message, with what is kept about it here");
}

/// The same for a copy that nobody can tell to be the move's: it is told by
/// the sync that finds it.
#[tokio::test(flavor = "multi_thread")]
async fn a_copy_left_by_a_move_is_told_by_the_sync_that_finds_it() {
    let f = account_with_junk().await;
    let first = sync_and_meanwhile(&f, "Junk", async {
        archive_with_fault(&f, "UID COPY", FaultKind::NoAnswer).await;
        f.on_server("INBOX", |m| m.refuse_next_select = true);
        assert_eq!(f.flush().await.unwrap().rejected, 1);
    })
    .await;
    assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), (vec![1], vec![2, 3]));
    let later = [f.sync().await, f.sync().await].map(|report| report.copies_left);
    assert_eq!((first.copies_left, later), (vec![], [vec![f.id("Archive")], vec![]]));
}

/// The server does not name a copy to a connection that opened the mailbox
/// before the copy was made. One recorded here meanwhile stays all the same.
#[tokio::test(flavor = "multi_thread")]
async fn a_copy_recorded_while_its_mailbox_is_opened_stays() {
    let f = account().await;
    sync_and_meanwhile(&f, "Archive", async {
        archive(&f);
        assert_eq!(f.flush().await.unwrap().applied, 1);
        f.on_server("Archive", |m| m.not_yet_found = Some(3));
    })
    .await;
    assert_eq!(here(&f, "Archive"), ["Note 1", "Note 2"]);
}

/// The UIDs a mailbox has on the server, without those marked deleted.
fn uids(f: &Fixture, name: &str) -> Vec<u32> {
    f.on_server(name, |m| {
        m.messages.iter().filter(|(_, message)| !message.flags.contains("\\Deleted")).map(|(uid, _)| *uid).collect()
    })
}

/// Archive message 1 on a server without `MOVE`, where one command goes wrong.
///
/// Inputs: the account, how the command starts and what happens to it. Returns
/// the action, after a flush that failed.
async fn archive_with_fault(f: &Fixture, command: &'static str, kind: FaultKind) -> ActionId {
    f.on_server("INBOX", |m| (m.no_move, m.fault) = (true, Some(Fault { command, kind, pause: None })));
    let archived = archive(f);
    f.flush().await.unwrap_err();
    archived
}

/// [`account`] with message 7 in the Inbox too, so that a message coming back
/// gets another UID than it had.
async fn account_with_another() -> Fixture {
    Fixture::new(vec![
        ("INBOX", mailbox("", [(1, message(1, "\\Flagged")), (7, message(7, ""))])),
        ("Archive", mailbox("\\Archive", [(2, message(2, ""))])),
    ])
    .await
}

/// The flags of a message by its UID in a mailbox on the server.
fn flags_of(f: &Fixture, name: &str, uid: u32) -> String {
    f.on_server(name, |m| m.messages[&uid].flags.replace("\\Deleted", "").trim().to_string())
}

/// Another client puts a second copy into Archive, read, after the flagged
/// one the move made. An undo takes the move's own, which the server named:
/// after the move, by `MOVE` or by COPY, and after a move whose last answer
/// was lost and which was refused then.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_takes_the_copy_its_move_made() {
    for way in ["MOVE", "COPY", "refused in the end"] {
        let f = account_with_another().await;
        let archived = if way == "refused in the end" {
            archive_with_fault(&f, "UID EXPUNGE", FaultKind::NoAnswer).await
        } else {
            f.on_server("INBOX", |m| m.no_move = way == "COPY");
            let archived = archive(&f);
            assert_eq!(f.flush().await.unwrap().applied, 1, "{way}");
            archived
        };
        f.on_server("Archive", |m| m.messages.insert(4, message(1, "\\Seen")));
        if way != "refused in the end" {
            f.sync().await;
        }
        assert!(f.core.undo(archived).unwrap(), "{way}");
        f.on_server("INBOX", |m| m.refuse_next_select = way == "refused in the end");
        f.flush().await.unwrap();
        for _ in 0..2 {
            f.sync().await;
        }
        assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), (vec![7, 8], vec![2, 4]), "{way}");
        assert_eq!((flags_of(&f, "INBOX", 8), flags_of(&f, "Archive", 4)), ("\\Flagged".into(), "\\Seen".into()), "{way}");
        assert_eq!((here(&f, "INBOX"), here(&f, "Archive")), (own(&["Note 1", "Note 7"]), own(&["Note 1", "Note 2"])));
        assert_nothing_queued(&f, way);
    }
}

/// Two copies of one message, the flagged one in the Inbox and a read one in
/// Work, are both archived, and one of the moves is undone, or both are, while
/// the server answers. Each goes back to where it was, and the other stays.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_leaves_the_move_of_another_copy_alone() {
    for by_copy in [false, true] {
        for undone in [&["INBOX"][..], &["Work"], &["INBOX", "Work"]] {
            let case = format!("COPY: {by_copy}, undone: {undone:?}");
            let f = Fixture::new(vec![
                ("INBOX", mailbox("", [(1, message(1, "\\Flagged")), (7, message(7, ""))])),
                ("Work", mailbox("", [(5, message(1, "\\Seen")), (6, message(6, ""))])),
                ("Archive", mailbox("\\Archive", [(2, message(2, ""))])),
            ])
            .await;
            let moves = ["INBOX", "Work"].map(|name| {
                f.on_server(name, |m| m.no_move = by_copy);
                let from = f.id(name);
                f.core.move_to(from, doc(&f, from, "Note 1"), f.id("Archive"), Duration::ZERO).unwrap()
            });
            let (flushed, ()) = flush_and_meanwhile(&f, undone[0], Held::Change, |core| {
                for (name, action) in ["INBOX", "Work"].into_iter().zip(moves) {
                    assert!(!undone.contains(&name) || core.undo(action).unwrap(), "{case}: {name}");
                }
            })
            .await;
            // One that was undone before its turn is not sent.
            assert_eq!(flushed.applied, if undone.len() == 2 { 1 } else { 2 }, "{case}");
            f.flush().await.unwrap();
            for _ in 0..2 {
                f.sync().await;
            }
            let flags = |name: &str| uids(&f, name).into_iter().map(|uid| flags_of(&f, name, uid)).collect::<Vec<_>>();
            let back = |name: &str| undone.contains(&name);
            assert_eq!(flags("INBOX").contains(&"\\Flagged".into()), back("INBOX"), "{case}");
            assert_eq!(flags("Work").contains(&"\\Seen".into()), back("Work"), "{case}");
            assert_eq!(flags("Archive").contains(&"\\Flagged".into()), !back("INBOX"), "{case}");
            assert_eq!(flags("Archive").contains(&"\\Seen".into()), !back("Work"), "{case}");
            let all = ["INBOX", "Work", "Archive"].map(|name| (on_server(&f, name), here(&f, name)));
            assert!(all.iter().all(|(there, here)| there == here), "{case}: {all:?}");
            assert_eq!(all.iter().map(|(there, _)| there.len()).sum::<usize>(), 5, "{case}");
            assert_nothing_queued(&f, &case);
        }
    }
}

/// The server does not name the copy. It is the one that was not known in
/// Archive before the move and is there after a sync; until then nothing is
/// moved, and with two such copies nothing is moved at all.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_without_a_named_copy_takes_the_only_new_one() {
    for meanwhile in [true, false] {
        for others in [[true, false], [false, true], [true, true]] {
            let case = format!("undone meanwhile: {meanwhile}, other copies before and after: {others:?}");
            let f = account_with_another().await;
            if others[0] {
                f.on_server("Archive", |m| m.messages.insert(3, message(1, "\\Seen")));
                f.sync().await;
            }
            f.on_server("INBOX", |m| m.no_copyuid = true);
            let archived = archive(&f);
            if meanwhile {
                let undone = flush_and_meanwhile(&f, "INBOX", Held::Change, |core| core.undo(archived).unwrap()).await.1;
                assert!(undone, "{case}");
            } else {
                assert_eq!(f.flush().await.unwrap().applied, 1, "{case}");
                assert!(!f.core.undo(archived).unwrap(), "{case}: not known yet");
            }
            let before = uids(&f, "Archive");
            assert_eq!(f.flush().await.unwrap(), FlushReport::default(), "{case}");
            assert_eq!(uids(&f, "Archive"), before, "{case}: nobody looked yet");
            if others[1] {
                f.on_server("Archive", |m| m.messages.insert(before[before.len() - 1] + 1, message(1, "\\Seen")));
            }
            let report = f.sync().await;
            if !meanwhile {
                assert_eq!(f.core.undo(archived).unwrap(), !others[1], "{case}");
            } else {
                assert_eq!(report.actions_rejected, usize::from(others[1]), "{case}");
            }
            for _ in 0..2 {
                f.sync().await;
            }
            if others[1] {
                assert_eq!(uids(&f, "INBOX"), [7], "{case}: too late");
                assert_eq!(uids(&f, "Archive").len(), before.len() + 1, "{case}");
                assert_eq!(here(&f, "INBOX"), ["Note 7"], "{case}");
            } else {
                assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), (vec![7, 8], vec![2, 3]), "{case}");
                assert_eq!((flags_of(&f, "INBOX", 8), flags_of(&f, "Archive", 3)), ("\\Flagged".into(), "\\Seen".into()));
            }
            assert_nothing_queued(&f, &case);
        }
    }
}

/// What a sync found after the move is the move's copy for good. Another
/// client puts a copy beside it, and removes the one or the other, before the
/// undo or while its command is on the way: nobody's other copy is moved,
/// whether or not the server named the move's own.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_does_not_look_for_its_copy_again() {
    for named in [true, false] {
        for gone in [3, 4] {
            let case = format!("named: {named}, gone: {gone}");
            let f = account_with_another().await;
            f.on_server("INBOX", |m| m.no_copyuid = !named);
            let archived = archive(&f);
            assert_eq!(f.flush().await.unwrap().applied, 1, "{case}");
            f.sync().await;
            f.on_server("Archive", |m| {
                m.messages.insert(4, message(1, "\\Seen"));
                m.messages.remove(&gone);
                m.messages.insert(5, message(5, ""));
            });
            f.sync().await;
            assert_eq!(f.core.undo(archived).unwrap(), gone == 4, "{case}");
            f.flush().await.unwrap();
            for _ in 0..2 {
                f.sync().await;
            }
            let expected = if gone == 4 { (vec![7, 8], vec![2, 5]) } else { (vec![7], vec![2, 4, 5]) };
            assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), expected, "{case}");
            assert_nothing_queued(&f, &case);
        }
    }
}

/// The server does not name the copy, and before the first sync another client
/// removes it and puts its own there: the only new copy is not the move's, as
/// one that came before it is gone. Other mail that came changes nothing.
#[tokio::test(flavor = "multi_thread")]
async fn a_copy_is_not_taken_for_one_that_went_unseen() {
    for replaced in [true, false] {
        let f = account_with_another().await;
        f.on_server("INBOX", |m| m.no_copyuid = true);
        let archived = archive(&f);
        assert_eq!(f.flush().await.unwrap().applied, 1);
        f.on_server("Archive", |m| {
            if replaced {
                m.messages.remove(&3);
                m.messages.insert(4, message(1, "\\Seen"));
            } else {
                m.messages.insert(4, message(4, ""));
            }
        });
        f.sync().await;
        assert_eq!(f.core.undo(archived).unwrap(), !replaced);
        f.flush().await.unwrap();
        f.sync().await;
        let expected = if replaced { (vec![7], vec![2, 4]) } else { (vec![7, 8], vec![2, 4]) };
        assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), expected, "replaced: {replaced}");
        assert_nothing_queued(&f, "a copy that went unseen");
    }
}

/// Two copies of a message are archived, and the server names only one of the
/// new copies, or none. Another client removes one of these before the first
/// sync. The other is not taken for the one that is gone.
#[tokio::test(flavor = "multi_thread")]
async fn a_moves_copy_is_not_taken_for_that_of_another_move() {
    for (named, gone) in [([true, false], 4), ([false, true], 3), ([false, false], 3), ([false, false], 4)] {
        let case = format!("named: {named:?}, gone: {gone}");
        let f = Fixture::new(vec![
            ("INBOX", mailbox("", [(1, message(1, "\\Flagged")), (7, message(7, ""))])),
            ("Work", mailbox("", [(5, message(1, "\\Seen")), (6, message(6, ""))])),
            ("Archive", mailbox("\\Archive", [(2, message(2, ""))])),
        ])
        .await;
        let moves = ["INBOX", "Work"].map(|name| f.core.move_to(f.id(name), doc(&f, f.id(name), "Note 1"), f.id("Archive"), Duration::ZERO));
        for (name, named) in ["INBOX", "Work"].into_iter().zip(named) {
            f.on_server(name, |m| m.no_copyuid = !named);
        }
        assert_eq!(f.flush().await.unwrap().applied, 2, "{case}");
        f.on_server("Archive", |m| {
            m.messages.remove(&gone);
            m.messages.insert(5, message(5, ""));
        });
        f.sync().await;
        // The one whose copy is gone; nothing is known of the other either
        // when neither has a name.
        let lost = usize::from(gone == 4);
        for (which, archived) in moves.into_iter().enumerate() {
            let undone = f.core.undo(archived.unwrap()).unwrap();
            assert_eq!(undone, which != lost && named[which], "{case}: {which}");
        }
        f.flush().await.unwrap();
        f.sync().await;
        let wrong = ["INBOX", "Work"][lost];
        assert!(!on_server(&f, wrong).contains(&"Note 1".to_string()), "{case}: {wrong}");
        assert_nothing_queued(&f, &case);
    }
}

/// A flag change that was sent is undone on the copy it was made on. Another
/// client's copy beside it, which is newer, keeps its flags, also when the
/// other one is gone: then it is too late.
#[tokio::test(flavor = "multi_thread")]
async fn marks_are_undone_on_the_copy_they_were_made_on() {
    for batch in [false, true] {
        for gone in [false, true] {
            let case = format!("batch: {batch}, gone: {gone}");
            let f = account().await;
            let inbox = f.id("INBOX");
            let note = doc(&f, inbox, "Note 1");
            let marked = if batch {
                Err(f.core.mark_all_read(Scope::Mailbox(inbox), Duration::ZERO).unwrap().batch.unwrap())
            } else {
                Ok(f.core.set_flags(inbox, note, Flags::SEEN, Flags::default(), Duration::ZERO).unwrap().unwrap())
            };
            assert_eq!(f.flush().await.unwrap().applied, 1, "{case}");
            f.on_server("INBOX", |m| {
                m.messages.insert(8, message(1, "\\Seen \\Answered"));
                if gone {
                    m.messages.remove(&1);
                }
            });
            f.sync().await;
            let undone = match marked {
                Ok(action) => f.core.undo(action).unwrap(),
                Err(batch) => f.core.undo_batch(batch).unwrap().undone == 1,
            };
            assert_eq!(undone, !gone, "{case}");
            f.flush().await.unwrap();
            f.sync().await;
            assert_eq!(flags_of(&f, "INBOX", 8), "\\Seen \\Answered", "{case}");
            assert_eq!(uids(&f, "INBOX"), if gone { vec![8] } else { vec![1, 8] }, "{case}");
            assert!(gone || flags_of(&f, "INBOX", 1) == "\\Flagged", "{case}");
            assert_nothing_queued(&f, &case);
        }
    }
}

/// A move that was carried out without an answer is refused then and was
/// undone meanwhile. Its own copy comes back, although another client put one
/// into the Inbox since.
#[tokio::test(flavor = "multi_thread")]
async fn another_copy_at_home_is_not_the_message_coming_back() {
    let f = account_with_another().await;
    let archived = archive(&f);
    f.on_server("INBOX", |m| m.drop_after_change = true);
    f.flush().await.unwrap_err();
    assert!(f.core.undo(archived).unwrap());
    f.on_server("INBOX", |m| {
        (m.drop_after_change, m.refuse_next_select) = (false, true);
        m.messages.insert(8, message(1, "\\Seen"));
    });
    f.flush().await.unwrap();
    for _ in 0..2 {
        f.sync().await;
    }
    assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), (vec![7, 8, 9], vec![2]));
    assert_eq!((flags_of(&f, "INBOX", 8), flags_of(&f, "INBOX", 9)), ("\\Seen".into(), "\\Flagged".into()));
    assert_nothing_queued(&f, "another copy at home");
}

/// The first look into Archive after the move shows no copy: the undo that
/// waits is given up then and told, and does not take the copy another client
/// makes there later.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_is_given_up_when_the_first_look_shows_no_copy() {
    let f = account_with_another().await;
    f.on_server("INBOX", |m| m.no_copyuid = true);
    let archived = archive(&f);
    assert!(flush_and_meanwhile(&f, "INBOX", Held::Change, |core| core.undo(archived).unwrap()).await.1);
    f.on_server("Archive", |m| m.messages.remove(&3));
    assert_eq!(f.sync().await.actions_rejected, 1);
    f.on_server("Archive", |m| m.messages.insert(4, message(1, "\\Seen")));
    for _ in 0..2 {
        f.sync().await;
    }
    assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), (vec![7], vec![2, 4]));
    assert_nothing_queued(&f, "no copy at first");
}

/// The server renumbered Archive since it was read here, and `COPYUID` names
/// the copy by the new numbers: the undo goes by those, before the next sync
/// and after it.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_takes_a_copy_named_under_a_numbering_not_seen_yet() {
    for synced in [false, true] {
        let f = account_with_another().await;
        f.on_server("Archive", |m| m.uidvalidity = 9);
        let archived = archive(&f);
        assert_eq!(f.flush().await.unwrap().applied, 1);
        if synced {
            f.sync().await;
        }
        assert!(f.core.undo(archived).unwrap(), "synced: {synced}");
        assert_eq!(here(&f, "INBOX"), ["Note 1", "Note 7"], "synced: {synced}: at once");
        for _ in 0..2 {
            f.sync().await;
        }
        assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), (vec![7, 8], vec![2]), "synced: {synced}");
        assert_eq!((here(&f, "INBOX"), here(&f, "Archive")), (own(&["Note 1", "Note 7"]), own(&["Note 2"])));
        assert_nothing_queued(&f, "renumbered");
    }
}

/// The COPY of a move never arrives, the user undoes the move, and another
/// client copies the message to where that COPY would have put it. That copy
/// stays: only one the server named to the move is the move's own.
#[tokio::test(flavor = "multi_thread")]
async fn another_clients_copy_is_not_taken_for_an_undone_moves() {
    for arrived in [false, true] {
        let f = account().await;
        let kind = if arrived { FaultKind::NoAnswer } else { FaultKind::NotArrived };
        let archived = archive_with_fault(&f, "UID COPY", kind).await;
        assert!(f.core.undo(archived).unwrap());
        f.on_server("Archive", |m| m.messages.insert(3, message(1, "\\Seen")));
        f.on_server("INBOX", |m| m.refuse_next_select = true);
        f.sync().await;
        f.sync().await;
        assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), (vec![1], vec![2, 3]), "arrived: {arrived}");
        assert_eq!((here(&f, "INBOX"), here(&f, "Archive")), (own(&["Note 1"]), own(&["Note 1", "Note 2"])));
        assert_nothing_queued(&f, "copied by another client");
    }
}

/// A copy the server named goes when its move is refused for good, also on
/// a server that refuses STATUS or has no UIDPLUS.
#[tokio::test(flavor = "multi_thread")]
async fn the_named_copy_of_a_refused_move_is_removed() {
    for refuse_status in [false, true] {
        let f = account().await;
        f.on_server("Archive", |m| m.refuse_status = refuse_status);
        f.on_server("INBOX", |m| (m.no_move, m.refuse_store) = (true, true));
        archive(&f);
        assert_eq!(f.flush().await.unwrap().rejected, 1);
        f.on_server("Archive", |m| m.refuse_status = false);
        f.on_server("INBOX", |m| m.refuse_store = false);
        f.sync().await;
        assert_back_in_inbox(&f, &format!("STATUS refused: {refuse_status}"));
    }
}

/// What the server can do changes while a move is half done: `MOVE` comes or
/// goes, or UIDPLUS does. With a copy that has a name the move goes on from
/// there and makes no other one.
#[tokio::test(flavor = "multi_thread")]
async fn a_move_goes_on_from_its_copy_whatever_the_server_can_do_by_now() {
    // Whether the server has MOVE and UIDPLUS at first, and later.
    for (before, after) in [
        ((false, true), (true, true)),
        ((false, true), (true, false)),
        ((false, true), (false, false)),
        ((true, true), (false, true)),
        ((true, true), (false, false)),
        ((true, false), (false, true)),
    ] {
        for (command, kind) in [
            ("UID MOVE", FaultKind::NotArrived),
            ("UID MOVE", FaultKind::NoAnswer),
            ("UID STORE", FaultKind::NotArrived),
            ("UID STORE", FaultKind::NoAnswer),
            ("UID EXPUNGE", FaultKind::NotArrived),
            ("UID EXPUNGE", FaultKind::NoAnswer),
        ] {
            if before.0 != (command == "UID MOVE") {
                continue;
            }
            let case = format!("{command} {kind:?}, MOVE and UIDPLUS: {before:?}, then {after:?}");
            let f = account().await;
            let can = |(can_move, uidplus): (bool, bool)| {
                f.on_server("INBOX", |m| (m.no_move, m.no_uidplus) = (!can_move, !uidplus));
            };
            can(before);
            f.on_server("INBOX", |m| m.fault = Some(Fault { command, kind, pause: None }));
            archive(&f);
            f.flush().await.unwrap_err();
            can(after);
            let told: usize = [f.sync().await, f.sync().await].iter().map(|report| report.copies_left.len()).sum();
            assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), (vec![], vec![2, 3]), "{case}");
            assert_eq!((here(&f, "INBOX"), here(&f, "Archive")), (own(&[]), own(&["Note 1", "Note 2"])), "{case}");
            assert_eq!(told, 0, "{case}");
            assert_nothing_queued(&f, &case);
        }
    }
}

/// The original is expunged, that answer is lost, and the server refuses to
/// open the Inbox for the attempt after. The move was done, so its copy is
/// the message and stays, also when the message has a copy in a third mailbox.
#[tokio::test(flavor = "multi_thread")]
async fn the_copy_of_a_finished_move_stays_whatever_other_copies_there_are() {
    let f = Fixture::new(vec![
        ("INBOX", mailbox("", [(1, message(1, ""))])),
        ("Archive", mailbox("\\Archive", [(2, message(2, ""))])),
        ("Work", mailbox("", [(1, message(1, ""))])),
    ])
    .await;
    archive_with_fault(&f, "UID EXPUNGE", FaultKind::NoAnswer).await;
    f.on_server("INBOX", |m| m.refuse_next_select = true);
    f.sync().await;
    f.sync().await;
    assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive"), uids(&f, "Work")), (vec![], vec![2, 3], vec![1]));
    assert_eq!((here(&f, "INBOX"), here(&f, "Archive")), (own(&[]), own(&["Note 1", "Note 2"])));
    assert_nothing_queued(&f, "finished");
}

/// When the user undoes the move of a [`a_move_by_copy_ends_well_wherever_it_stops`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Undone {
    /// Not at all.
    Never,
    /// While the server is busy with the command that goes wrong.
    Meanwhile,
    /// After that.
    After,
}

/// How many copies of message 1 are left in the Inbox and in Archive.
const MOVED: (usize, usize) = (0, 1);
/// As before the move.
const IN_PLACE: (usize, usize) = (1, 0);
/// In place, with a copy nobody can tell to be the move's.
const IN_BOTH: (usize, usize) = (1, 1);
/// Moved, with another such copy.
const MOVED_TWICE: (usize, usize) = (0, 2);

/// A move by COPY, a deletion mark and EXPUNGE, where one of the three does
/// not arrive, is carried out without an answer, or is refused; undone or
/// not; and sent again to a server that opens the Inbox or refuses to.
///
/// Message 1 is never lost, and both sides agree after two syncs with nothing
/// left to send. A second copy stays only where the server did not name the
/// first one, and is told once, also when the original was moved back beside
/// it. Where it named neither of two, nothing tells
/// which one an undo is about, and the move stands.
#[tokio::test(flavor = "multi_thread")]
async fn a_move_by_copy_ends_well_wherever_it_stops() {
    use FaultKind::{NoAnswer, NotArrived, Refused};
    // The command, what happens to it, whether the server names copies, and
    // the outcome: kept and sent again, kept and refused then, undone and
    // sent again, undone and refused then.
    let table = [
        ("UID COPY", NotArrived, true, [MOVED, IN_PLACE, IN_PLACE, IN_PLACE]),
        ("UID COPY", NoAnswer, true, [MOVED_TWICE, IN_BOTH, IN_BOTH, IN_BOTH]),
        ("UID COPY", Refused, true, [IN_PLACE; 4]),
        ("UID STORE", NotArrived, true, [MOVED, IN_PLACE, IN_PLACE, IN_PLACE]),
        ("UID STORE", NoAnswer, true, [MOVED, MOVED, IN_PLACE, IN_PLACE]),
        ("UID STORE", Refused, true, [IN_PLACE; 4]),
        ("UID EXPUNGE", NotArrived, true, [MOVED, MOVED, IN_PLACE, IN_PLACE]),
        ("UID EXPUNGE", NoAnswer, true, [MOVED, MOVED, IN_PLACE, IN_PLACE]),
        ("UID EXPUNGE", Refused, true, [MOVED, MOVED, IN_PLACE, IN_PLACE]),
        ("UID COPY", NotArrived, false, [MOVED, IN_PLACE, IN_PLACE, IN_PLACE]),
        ("UID COPY", NoAnswer, false, [MOVED_TWICE, IN_BOTH, MOVED_TWICE, IN_BOTH]),
        ("UID COPY", Refused, false, [IN_PLACE; 4]),
        ("UID STORE", NotArrived, false, [MOVED_TWICE, IN_BOTH, MOVED_TWICE, IN_BOTH]),
        ("UID STORE", NoAnswer, false, [MOVED, MOVED, IN_PLACE, IN_PLACE]),
        ("UID STORE", Refused, false, [IN_BOTH; 4]),
        ("UID EXPUNGE", NotArrived, false, [MOVED, MOVED, IN_PLACE, IN_PLACE]),
        ("UID EXPUNGE", NoAnswer, false, [MOVED, MOVED, IN_PLACE, IN_PLACE]),
        ("UID EXPUNGE", Refused, false, [MOVED, MOVED, IN_PLACE, IN_PLACE]),
    ];
    // Every row at the same time: each has a server and a store of its own.
    let rows: Vec<_> = table.into_iter().map(|row| tokio::spawn(wrong_outcomes(row))).collect();
    let mut wrong = Vec::new();
    for row in rows {
        wrong.extend(row.await.unwrap());
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}

/// A row of the table of [`a_move_by_copy_ends_well_wherever_it_stops`].
type StoppedAt = (&'static str, FaultKind, bool, [(usize, usize); 4]);

/// Run one row of that table, with every time to undo and both answers after.
///
/// Input: the row. Returns a line for each case that ended otherwise.
async fn wrong_outcomes((command, kind, named, outcomes): StoppedAt) -> Vec<String> {
    let mut wrong = Vec::new();
    for undone in [Undone::Never, Undone::Meanwhile, Undone::After] {
        for refused in [false, true] {
            let too_late = (command, kind, named, undone) == ("UID EXPUNGE", FaultKind::Refused, false, Undone::After);
            let kept = undone == Undone::Never || too_late;
            let expected = outcomes[usize::from(!kept) * 2 + usize::from(refused)];
            let found = stopped_move(command, kind, named, undone, refused).await;
            let told = usize::from(expected == IN_BOTH || expected == MOVED_TWICE);
            if found != (expected, expected, told) {
                wrong.push(format!(
                    "{command} {kind:?}, named: {named}, undone: {undone:?}, then refused: {refused}: \
                     {found:?} instead of {expected:?}"
                ));
            }
        }
    }
    wrong
}

/// One case of [`a_move_by_copy_ends_well_wherever_it_stops`].
///
/// Inputs: the command, what happens to it, whether the server names copies,
/// when the move is undone and whether the Inbox is refused once after that.
/// Checks that nothing is queued and message 2 is untouched. Returns the
/// copies of message 1 in the Inbox and in Archive on the server and here,
/// and how many copies the syncs reported as left.
async fn stopped_move(
    command: &'static str,
    kind: FaultKind,
    named: bool,
    undone: Undone,
    refused: bool,
) -> ((usize, usize), (usize, usize), usize) {
    // The message does not get its old UID again when it is moved back.
    let f = account_with_another().await;
    let pause = (undone == Undone::Meanwhile).then(|| Arc::new(Barrier::new(2)));
    f.on_server("INBOX", |m| {
        m.no_move = true;
        m.no_copyuid = !named;
        m.fault = Some(Fault { command, kind, pause: pause.clone() });
    });
    let archived = archive(&f);
    let meanwhile = async {
        if let Some(pause) = pause {
            pause.wait().await;
            assert!(f.core.undo(archived).unwrap());
            pause.wait().await;
        }
    };
    let (flushed, ()) = tokio::join!(f.flush(), meanwhile);
    assert_eq!(flushed.is_err(), kind != FaultKind::Refused, "{command} {kind:?}");
    if undone == Undone::After {
        // A move that was rolled back has nothing to undo, and one that is
        // done cannot be undone before a sync found its copy.
        let done = kind != FaultKind::Refused || (command == "UID EXPUNGE" && named);
        assert_eq!(f.core.undo(archived).unwrap(), done, "{command} {kind:?}");
    }
    f.on_server("INBOX", |m| m.refuse_next_select = refused);
    // A pass of its own: one that is refused the Inbox would end there.
    f.flush().await.unwrap();
    f.on_server("INBOX", |m| m.refuse_next_select = false);
    let mut told = 0;
    for _ in 0..2 {
        told += f.sync().await.copies_left.len();
    }
    assert_nothing_queued(&f, command);
    let count = |found: Vec<String>| found.iter().filter(|subject| *subject == "Note 1").count();
    assert_eq!(on_server(&f, "Archive").iter().filter(|subject| *subject == "Note 2").count(), 1);
    (
        (count(on_server(&f, "INBOX")), count(on_server(&f, "Archive"))),
        (count(here(&f, "INBOX")), count(here(&f, "Archive"))),
        told,
    )
}

/// Texts as strings.
fn own(texts: &[&str]) -> Vec<String> {
    texts.iter().map(|text| text.to_string()).collect()
}

/// A move the server refuses, for good or for now: undone during the
/// command, the message stays where it is and nothing is tried again.
#[tokio::test(flavor = "multi_thread")]
async fn a_refused_move_that_was_undone_leaves_the_message_in_place() {
    let f = account().await;
    let archived = archive(&f);
    f.on_server("INBOX", |m| m.refuse_move = Some("NO [NOPERM] not from here"));
    let (flushed, undone) = flush_and_meanwhile(&f, "INBOX", Held::Change, |core| core.undo(archived).unwrap()).await;
    assert!(undone);
    assert_eq!(flushed, FlushReport { applied: 0, rejected: 1 });
    f.sync().await;
    assert_back_in_inbox(&f, "refused for good");

    let archived = archive(&f);
    f.on_server("INBOX", |m| m.refuse_move = Some("NO [UNAVAILABLE] try again later"));
    let (flushed, undone) = flush_and_meanwhile(&f, "INBOX", Held::Change, |core| core.undo(archived).unwrap()).await;
    assert!(undone);
    assert_eq!(flushed, FlushReport::default());
    assert_back_in_inbox(&f, "refused for now");
}

/// Marks: before the command nothing is sent, after it the opposite of what
/// really changed is. The star the message had stays.
#[tokio::test(flavor = "multi_thread")]
async fn marks_undone_while_they_are_sent_are_changed_back() {
    for held in [Held::Select, Held::Change] {
        let f = account().await;
        let inbox = f.id("INBOX");
        let note = doc(&f, inbox, "Note 1");
        let add = Flags::SEEN.with(Flags::FLAGGED);
        let marked = f.core.set_flags(inbox, note, add, Flags::default(), Duration::ZERO).unwrap().unwrap();
        let (_, undone) = flush_and_meanwhile(&f, "INBOX", held, |core| {
            let undone = core.undo(marked).unwrap();
            (undone, core.undo(marked).unwrap())
        })
        .await;
        assert_eq!(undone, (true, false), "{held:?}");
        assert_eq!(f.core.store().mailbox_copies(inbox).unwrap(), [(1, Flags::FLAGGED)], "{held:?}: here at once");
        f.sync().await;
        assert_eq!(f.on_server("INBOX", |m| m.messages[&1].flags.clone()), "\\Flagged", "{held:?}");
        assert_eq!(f.core.store().mailbox_copies(inbox).unwrap(), [(1, Flags::FLAGGED)], "{held:?}");
        let sent = f.on_server("INBOX", |m| m.changes.len());
        assert_eq!(sent, if held == Held::Select { 0 } else { 2 }, "{held:?}");
        assert_nothing_queued(&f, "marks");
    }
}

/// Flags to add and to remove go in two commands. The server takes the first
/// and is too busy for the second, once or again: undone then, the message
/// gets its flags back at the next sync.
#[tokio::test(flavor = "multi_thread")]
async fn marks_of_which_the_server_took_half_are_changed_back() {
    for times_refused in [1, 2] {
        let f = account().await;
        let inbox = f.id("INBOX");
        let note = doc(&f, inbox, "Note 1");
        let marked = f.core.set_flags(inbox, note, Flags::SEEN, Flags::FLAGGED, Duration::ZERO).unwrap().unwrap();
        f.on_server("INBOX", |m| m.busy_for = Some("-FLAGS"));
        for time in 0..times_refused {
            assert_eq!(f.flush_at(now() + time * 100).await.unwrap(), FlushReport::default());
        }
        assert_eq!(f.on_server("INBOX", |m| m.messages[&1].flags.clone()), "\\Flagged \\Seen");
        f.on_server("INBOX", |m| m.busy_for = None);
        assert!(f.core.undo(marked).unwrap());
        assert!(!f.core.undo(marked).unwrap(), "once");
        assert_eq!(f.core.store().mailbox_copies(inbox).unwrap(), [(1, Flags::FLAGGED)], "here at once");
        f.sync().await;
        assert_eq!(f.on_server("INBOX", |m| m.messages[&1].flags.clone()), "\\Flagged", "{times_refused}");
        assert_eq!(f.core.store().mailbox_copies(inbox).unwrap(), [(1, Flags::FLAGGED)], "{times_refused}");
        assert_nothing_queued(&f, "half of the marks");
    }
}

/// The server takes the flag to add and refuses for good to remove the
/// other: at once, or after it was too busy for that the first time. The
/// half it took is changed back in the same go, and the message is here as
/// it is there. If that is refused too, the message shows what the server has.
#[tokio::test(flavor = "multi_thread")]
async fn a_flag_change_refused_halfway_is_changed_back() {
    for (busy_first, stuck) in [(false, false), (true, false), (false, true)] {
        let case = format!("busy first: {busy_first}, stuck: {stuck}");
        let f = account().await;
        let inbox = f.id("INBOX");
        let note = doc(&f, inbox, "Note 1");
        let marked = f.core.set_flags(inbox, note, Flags::SEEN, Flags::FLAGGED, Duration::ZERO).unwrap().unwrap();
        if busy_first {
            f.on_server("INBOX", |m| m.busy_for = Some("-FLAGS"));
            assert_eq!(f.flush().await.unwrap(), FlushReport::default(), "{case}");
            f.on_server("INBOX", |m| (m.busy_for, m.refuse_next_select) = (None, true));
        } else {
            f.on_server("INBOX", |m| m.refuse_for = Some(if stuck { "-FLAGS" } else { "-FLAGS.SILENT (\\Flagged)" }));
        }
        let expected = FlushReport { applied: usize::from(!stuck), rejected: if stuck { 2 } else { 1 } };
        assert_eq!(f.flush_at(now() + 100).await.unwrap(), expected, "{case}");
        let flags = if stuck { Flags::FLAGGED.with(Flags::SEEN) } else { Flags::FLAGGED };
        let text = if stuck { "\\Flagged \\Seen" } else { "\\Flagged" };
        for after in ["at once", "after a sync"] {
            assert_eq!(f.on_server("INBOX", |m| m.messages[&1].flags.clone()), text, "{case}: {after}");
            assert_eq!(f.core.store().mailbox_copies(inbox).unwrap(), [(1, flags)], "{case}: {after}");
            assert_nothing_queued(&f, &case);
            f.sync().await;
        }
        assert!(!f.core.undo(marked).unwrap(), "{case}: undone already");
    }
}

/// The connection breaks at either half of a flag change, before or after it
/// was carried out, and the server refuses the attempt after that for good.
/// Both flags are as they were, whichever halves were done. What another
/// client changed since stays.
#[tokio::test(flavor = "multi_thread")]
async fn an_unanswered_flag_change_that_is_refused_then_is_taken_back_whole() {
    let halves = ["UID STORE 1 +FLAGS", "UID STORE 1 -FLAGS"];
    for (half, kind, before, after, expected) in [
        (halves[0], FaultKind::NotArrived, "\\Flagged", None, Flags::FLAGGED),
        (halves[0], FaultKind::NoAnswer, "\\Flagged", None, Flags::FLAGGED),
        (halves[1], FaultKind::NotArrived, "\\Flagged", None, Flags::FLAGGED),
        (halves[1], FaultKind::NoAnswer, "\\Flagged", None, Flags::FLAGGED),
        // Read already: only the star is gone.
        (halves[1], FaultKind::NoAnswer, "\\Flagged \\Seen", None, Flags::FLAGGED.with(Flags::SEEN)),
        // Answered in another client.
        (halves[1], FaultKind::NoAnswer, "\\Flagged", Some("\\Seen \\Answered"), Flags::FLAGGED.with(Flags::ANSWERED)),
        // Another client took the star off.
        (halves[0], FaultKind::NotArrived, "\\Flagged", Some(""), Flags::default()),
    ] {
        let case = format!("{half} {kind:?}, {before} at first, {after:?} since");
        let f = Fixture::new(vec![("INBOX", mailbox("", [(1, message(1, before))]))]).await;
        let inbox = f.id("INBOX");
        let marked =
            f.core.set_flags(inbox, doc(&f, inbox, "Note 1"), Flags::SEEN, Flags::FLAGGED, Duration::ZERO).unwrap();
        f.on_server("INBOX", |m| m.fault = Some(Fault { command: half, kind, pause: None }));
        f.flush().await.unwrap_err();
        f.on_server("INBOX", |m| {
            m.refuse_next_select = true;
            if let Some(after) = after {
                m.messages.get_mut(&1).unwrap().flags = after.into();
            }
        });
        assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 1, rejected: 1 }, "{case}");
        assert!(!f.core.undo(marked.unwrap()).unwrap(), "{case}: undone already");
        for _ in 0..2 {
            f.sync().await;
            let on_server = f.on_server("INBOX", |m| m.messages[&1].flags.clone());
            let names = [(Flags::FLAGGED, "\\Flagged"), (Flags::SEEN, "\\Seen"), (Flags::ANSWERED, "\\Answered")];
            for (flag, name) in names {
                assert_eq!(on_server.contains(name), expected.contains(flag), "{case}: {on_server}");
            }
            assert_eq!(f.core.store().mailbox_copies(inbox).unwrap(), [(1, expected)], "{case}");
            assert_nothing_queued(&f, &case);
        }
    }
}

/// The user archives the message while a flag change before that waits, and
/// the server refuses the change halfway: the second half, or the attempt
/// after one without an answer. The message arrives with the flags it had at
/// first, except those changed since, whether or not the server names it.
#[tokio::test(flavor = "multi_thread")]
async fn a_flag_change_refused_halfway_is_changed_back_on_a_message_moved_since() {
    for halfway in ["refused", "unanswered", "busy first"] {
        for (answered, named) in [(false, true), (true, true), (false, false)] {
            for undone in [false, true] {
                let case = format!("{halfway}, answered since: {answered}, named: {named}, undone: {undone}");
                let f = account_with_another().await;
                let inbox = f.id("INBOX");
                let note = doc(&f, inbox, "Note 1");
                f.on_server("INBOX", |m| m.no_copyuid = !named);
                f.core.set_flags(inbox, note, Flags::SEEN, Flags::FLAGGED, Duration::ZERO).unwrap().unwrap();
                match halfway {
                    "refused" => {}
                    "unanswered" => {
                        let fault = Fault { command: "UID STORE 1 -FLAGS", kind: FaultKind::NoAnswer, pause: None };
                        f.on_server("INBOX", |m| m.fault = Some(fault));
                        f.flush().await.unwrap_err();
                    }
                    _ => {
                        f.on_server("INBOX", |m| m.busy_for = Some("-FLAGS"));
                        assert_eq!(f.flush().await.unwrap(), FlushReport::default(), "{case}");
                        f.on_server("INBOX", |m| m.busy_for = None);
                    }
                }
                if answered {
                    f.core.set_flags(inbox, note, Flags::ANSWERED, Flags::default(), Duration::ZERO).unwrap().unwrap();
                }
                let archived = archive(&f);
                f.on_server("INBOX", |m| match halfway {
                    "unanswered" => m.refuse_next_select = true,
                    _ => m.refuse_for = Some("-FLAGS.SILENT (\\Flagged)"),
                });
                let flushed = f.flush_at(now() + 100).await.unwrap();
                assert_eq!(flushed.rejected, 1, "{case}");
                f.on_server("INBOX", |m| m.refuse_for = None);
                let expected = if answered { Flags::FLAGGED.with(Flags::ANSWERED) } else { Flags::FLAGGED };
                if named {
                    let at_once = f.core.store().mailbox_copies(f.id("Archive")).unwrap();
                    assert!(at_once.contains(&(3, expected)), "{case}: at once {at_once:?}");
                }
                f.sync().await;
                if undone {
                    assert!(f.core.undo(archived).unwrap(), "{case}");
                    f.sync().await;
                }
                f.sync().await;
                let (name, uid) = if undone { ("INBOX", 8) } else { ("Archive", 3) };
                let text = flags_of(&f, name, uid);
                for (flag, word) in
                    [(Flags::FLAGGED, "\\Flagged"), (Flags::SEEN, "\\Seen"), (Flags::ANSWERED, "\\Answered")]
                {
                    assert_eq!(text.contains(word), expected.contains(flag), "{case}: {text}");
                }
                assert!(f.core.store().mailbox_copies(f.id(name)).unwrap().contains(&(uid, expected)), "{case}");
                assert_nothing_queued(&f, &case);
            }
        }
    }
}

/// What the user did to the message since is left alone when a change before
/// it is refused halfway: they undid it, or marked the message themselves.
#[tokio::test(flavor = "multi_thread")]
async fn a_flag_change_refused_halfway_leaves_later_changes_alone() {
    for undo in [true, false] {
        let f = account().await;
        let inbox = f.id("INBOX");
        let note = doc(&f, inbox, "Note 1");
        let marked = f.core.set_flags(inbox, note, Flags::SEEN, Flags::FLAGGED, Duration::ZERO).unwrap().unwrap();
        f.on_server("INBOX", |m| m.busy_for = Some("-FLAGS"));
        f.flush().await.unwrap();
        f.on_server("INBOX", |m| (m.busy_for, m.refuse_for) = (None, Some("-FLAGS.SILENT (\\Flagged)")));
        if undo {
            assert!(f.core.undo(marked).unwrap());
        } else {
            for read in [false, true] {
                let (seen, none) = (Flags::SEEN, Flags::default());
                let (add, remove) = if read { (seen, none) } else { (none, seen) };
                f.core.set_flags(inbox, note, add, remove, Duration::ZERO).unwrap().unwrap();
            }
        }
        f.flush_at(now() + 100).await.unwrap();
        f.sync().await;
        let (text, flags) = if undo {
            ("\\Flagged", Flags::FLAGGED)
        } else {
            ("\\Flagged \\Seen", Flags::FLAGGED.with(Flags::SEEN))
        };
        assert_eq!(f.on_server("INBOX", |m| m.messages[&1].flags.clone()), text, "undone: {undo}");
        assert_eq!(f.core.store().mailbox_copies(inbox).unwrap(), [(1, flags)], "undone: {undo}");
        assert_nothing_queued(&f, "later changes");
    }
}

/// Labels: an added one goes again, a removed one comes back.
#[tokio::test(flavor = "multi_thread")]
async fn labels_undone_while_they_are_sent_are_changed_back() {
    for held in [Held::Select, Held::Change] {
        let f = gmail().await;
        let (inbox, work) = (f.id("INBOX"), f.id("Work"));
        let note = doc(&f, inbox, "Note 1");
        let added = f.core.store().enqueue_add_label(inbox, note, work, 0, 0).unwrap().unwrap();
        let (_, undone) = flush_and_meanwhile(&f, "INBOX", held, |core| core.undo(added).unwrap()).await;
        assert!(undone, "{held:?}");
        assert!(here(&f, "Work").is_empty(), "{held:?}: gone at once");
        f.sync().await;
        assert!(on_server(&f, "Work").is_empty() && here(&f, "Work").is_empty(), "{held:?}");
        assert_eq!((on_server(&f, "INBOX"), here(&f, "INBOX")), (vec!["Note 1".into()], vec!["Note 1".into()]));
        assert_nothing_queued(&f, "added label");

        // Taken off the Inbox through the copy in All Mail.
        let removed = f.core.store().enqueue_remove_label(inbox, note, 0, 0).unwrap();
        let (_, undone) = flush_and_meanwhile(&f, "All Mail", held, |core| core.undo(removed).unwrap()).await;
        assert!(undone, "{held:?}");
        assert_eq!(here(&f, "INBOX"), ["Note 1"], "{held:?}: back at once");
        f.sync().await;
        assert_eq!((on_server(&f, "INBOX"), here(&f, "INBOX")), (vec!["Note 1".into()], vec!["Note 1".into()]));
        assert_nothing_queued(&f, "removed label");
    }
}

/// "Mark all as read" undone during its command, by the same two answers.
#[tokio::test(flavor = "multi_thread")]
async fn a_batch_undone_while_it_is_sent_is_changed_back() {
    for held in [Held::Select, Held::Change] {
        let f = Fixture::new(vec![("INBOX", mailbox("", [1, 2, 3].map(|n| (n, message(n, "")))))]).await;
        let inbox = f.id("INBOX");
        let batch = f.core.store().enqueue_mark_all_read(Scope::Mailbox(inbox), 0, 0).unwrap().batch.unwrap();
        let (_, undone) = flush_and_meanwhile(&f, "INBOX", held, |core| core.undo_batch(batch).unwrap()).await;
        assert_eq!(undone, BatchUndo { undone: 3, too_late: 0 }, "{held:?}");
        f.sync().await;
        let unread = |m: &mut FakeMailbox| m.messages.values().filter(|m| !m.flags.contains("\\Seen")).count();
        assert_eq!(f.on_server("INBOX", unread), 3, "{held:?}");
        assert!(f.core.store().mailbox_copies(inbox).unwrap().iter().all(|(_, flags)| !flags.contains(Flags::SEEN)));
        assert_eq!(f.on_server("INBOX", |m| m.changes.len()), if held == Held::Select { 0 } else { 2 }, "{held:?}");
        assert_nothing_queued(&f, "batch");
    }
}

/// A server too busy to open the mailbox says nothing about an attempt
/// before, whose answer was lost: an undo still sends the opposite.
#[tokio::test(flavor = "multi_thread")]
async fn a_busy_server_does_not_make_an_unanswered_change_unsent() {
    for together in [false, true] {
        let f = Fixture::new(vec![("INBOX", mailbox("", [(1, message(1, ""))]))]).await;
        let inbox = f.id("INBOX");
        let store = f.core.store();
        let (single, batch) = if together {
            (None, store.enqueue_mark_all_read(Scope::Mailbox(inbox), 0, 0).unwrap().batch)
        } else {
            let note = doc(&f, inbox, "Note 1");
            (store.enqueue_set_flags(inbox, note, Flags::SEEN, Flags::default(), 0, 0).unwrap(), None)
        };
        f.on_server("INBOX", |m| m.drop_after_change = true);
        f.flush().await.unwrap_err();
        f.on_server("INBOX", |m| (m.drop_after_change, m.busy) = (false, true));
        assert_eq!(f.flush().await.unwrap(), FlushReport::default());
        f.on_server("INBOX", |m| m.busy = false);
        if let Some(action) = single {
            assert!(f.core.undo(action).unwrap());
        }
        if let Some(batch) = batch {
            assert_eq!(f.core.undo_batch(batch).unwrap().undone, 1);
        }
        // A single change waiting for its next attempt gives way to its opposite.
        let queued = store.due_actions(f.account, i64::MAX).unwrap();
        assert_eq!(queued.len(), if together { 2 } else { 1 }, "together: {together}");
        assert_eq!(
            queued.last().unwrap().kind,
            ActionKind::SetFlags { add: Flags::default(), remove: Flags::SEEN },
            "together: {together}"
        );
    }
}
