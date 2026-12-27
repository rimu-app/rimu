//! Undoing an action while its commands are under way, against the scripted
//! fake IMAP server: up to the claim nothing is sent, and from then on the
//! opposite follows, so the user gets what they asked for either way.

mod fake_imap;
mod lost_undos;
mod move_outcomes;
mod synced_account;
mod undo_outcomes;

use std::future::Future;
use std::sync::Arc;
use std::time::Duration;

use rimu_core::Core;
use rimu_store::{ActionId, ActionKind, BatchUndo, Flags, LostUndo, LostUndoKind, MailboxId, Scope};
use rimu_sync::{FlushReport, SyncReport};
use synced_account::{mailbox, message, now, Fixture};
use tokio::sync::{Barrier, Semaphore};

use fake_imap::{FakeMailbox, FakeMessage, Fault, FaultKind};

/// How many cases of the tables run at the same time, all tables together.
/// Each has a server and a store of its own.
static TURNS: Semaphore = Semaphore::const_new(4);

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
async fn flush_and_meanwhile<T>(
    f: &Fixture,
    name: &str,
    held: Held,
    meanwhile: impl FnOnce(&Core) -> T,
) -> (FlushReport, T) {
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

/// The undos that are lost, as a round that has come to its end tells them.
fn lost(f: &Fixture) -> Vec<LostUndo> {
    f.core.store().take_lost_undos(f.account).unwrap()
}

/// Archive message 1. Returns the action.
fn archive(f: &Fixture) -> ActionId {
    let inbox = f.id("INBOX");
    f.core.move_to(inbox, doc(f, inbox, "Note 1"), f.id("Archive"), Duration::ZERO).unwrap()
}

/// Check that message 1 is in the Inbox and only there, on both sides.
fn assert_back_in_inbox(f: &Fixture, case: &str) {
    assert_eq!(
        (on_server(f, "INBOX"), on_server(f, "Archive")),
        (vec!["Note 1".into()], vec!["Note 2".into()]),
        "{case}"
    );
    assert_eq!((here(f, "INBOX"), here(f, "Archive")), (vec!["Note 1".into()], vec!["Note 2".into()]), "{case}");
    assert_nothing_queued(f, case);
}

/// Check that message 1 is in Archive and only there, on both sides.
fn assert_stays_in_archive(f: &Fixture, case: &str) {
    let archived = own(&["Note 1", "Note 2"]);
    assert_eq!((on_server(f, "INBOX"), on_server(f, "Archive")), (vec![], archived.clone()), "{case}");
    assert_eq!((here(f, "INBOX"), here(f, "Archive")), (vec![], archived), "{case}");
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
/// undoes: the message shows in the Inbox at once and is moved back if the
/// answer names the new copy. If not, the undo is given up and told.
#[tokio::test(flavor = "multi_thread")]
async fn a_move_undone_while_the_server_answers_is_moved_back_if_its_copy_is_named() {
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
        assert_eq!(flushed, FlushReport { applied: 1, rejected: usize::from(no_copyuid) }, "{case}");
        assert_eq!(on_server(&f, "Archive"), ["Note 1", "Note 2"], "{case}: the server did move it");
        assert_eq!(here(&f, "INBOX").is_empty(), no_copyuid, "{case}: at once");
        for _ in 0..2 {
            f.sync().await;
            if no_copyuid {
                assert_stays_in_archive(&f, &case);
            } else {
                assert_back_in_inbox(&f, &case);
            }
        }
        assert!(!f.core.undo(archived).unwrap(), "{case}: nothing left to undo");
    }
}

/// A conversation, archived as one: undone while the server answers the
/// first of its moves, that message goes back if its copy was named, and the
/// other is not moved.
#[tokio::test(flavor = "multi_thread")]
async fn an_archived_conversation_undone_while_it_is_sent_comes_back() {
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
        let given_up = usize::from(no_copyuid);
        assert_eq!((undone, flushed), (vec![true, true], FlushReport { applied: 1, rejected: given_up }), "{case}");
        let back = if no_copyuid { own(&["Note 3"]) } else { own(&["Note 1", "Note 3"]) };
        assert_eq!(here(&f, "INBOX"), back, "{case}: at once");
        f.sync().await;
        assert_eq!((on_server(&f, "INBOX"), here(&f, "INBOX")), (back.clone(), back), "{case}");
        assert_eq!((on_server(&f, "Archive").len(), here(&f, "Archive").len()), (given_up, given_up), "{case}");
        assert_nothing_queued(&f, &case);
    }
}

/// The connection breaks after the server carried out the move, so nobody
/// learns which copy it made: the undo is given up, and the message is where
/// the move put it.
#[tokio::test(flavor = "multi_thread")]
async fn a_move_undone_after_its_answer_was_lost_stands() {
    let f = account().await;
    let archived = archive(&f);
    f.on_server("INBOX", |m| m.drop_after_change = true);
    f.flush().await.unwrap_err();
    f.on_server("INBOX", |m| m.drop_after_change = false);
    assert!(f.core.undo(archived).unwrap());
    assert_eq!(here(&f, "INBOX"), ["Note 1"]);
    assert_eq!(f.sync().await.actions_rejected, 1);
    assert_stays_in_archive(&f, "after the sync");
}

/// The connection breaks at the copy that adds a label, and the server
/// refuses the attempt after the undo for good. No answer named a copy, so
/// the label stays if the first one was carried out, the copy in the Inbox
/// does too, and nothing waits any longer.
#[tokio::test(flavor = "multi_thread")]
async fn a_label_undone_after_its_answer_was_lost_stays_when_the_retry_is_refused() {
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
            let expected: &[&str] = if name == "INBOX" || carried_out { &["Note 1"] } else { &[] };
            assert_eq!((on_server(&f, name), here(&f, name)), (own(expected), own(expected)), "{case}: {name}");
        }
        assert_nothing_queued(&f, &case);
    }
}

/// Archive message 1 by COPY, where the last command has no answer, undo that
/// and have the server refuse the attempt after it for good.
///
/// Inputs: the account and whether that command was carried out. The copy has
/// a name, so what the undo has to do depends on whether the original is gone.
async fn undone_and_refused(f: &Fixture, is_gone: bool) {
    let kind = if is_gone { FaultKind::NoAnswer } else { FaultKind::NotArrived };
    let archived = archive_with_fault(f, "UID EXPUNGE", kind).await;
    assert!(f.core.undo(archived).unwrap(), "gone: {is_gone}");
    f.on_server("INBOX", |m| m.refuse_next_select = true);
    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 0, rejected: 1 }, "gone: {is_gone}");
    assert_eq!(on_server(f, "Archive"), ["Note 1", "Note 2"], "gone: {is_gone}: its copy");
}

/// A mailbox the server opens but does not list was not looked into: the undo
/// of a move that was refused in the end waits until both were listed.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_waits_until_its_mailboxes_were_listed() {
    for not_listed in ["Archive", "INBOX"] {
        for is_gone in [true, false] {
            let case = format!("not listed: {not_listed}, gone: {is_gone}");
            let f = account().await;
            undone_and_refused(&f, is_gone).await;
            f.on_server(not_listed, |m| m.refuse_search = true);
            f.sync().await;
            assert_eq!(on_server(&f, "Archive"), ["Note 1", "Note 2"], "{case}: not known yet");
            f.on_server(not_listed, |m| m.refuse_search = false);
            f.sync().await;
            f.sync().await;
            assert_back_in_inbox(&f, &case);
        }
    }
}

/// An action that makes no copy: its answer is lost, it is undone, and the
/// attempt after that is refused for good. The message is back as it was on
/// both sides after one sync, with nothing left to send.
#[tokio::test(flavor = "multi_thread")]
async fn what_was_undone_after_a_lost_answer_is_undone_although_the_retry_is_refused() {
    for kind in ["flags", "remove label", "batch"] {
        let f = gmail().await;
        let store = f.core.store();
        let inbox = f.id("INBOX");
        let note = doc(&f, inbox, "Note 1");
        // A removed label is taken off through the copy in All Mail.
        let opened = if kind == "remove label" { "All Mail" } else { "INBOX" };
        let (single, batch) = match kind {
            "flags" => (store.enqueue_set_flags(inbox, note, Flags::SEEN, Flags::default(), 0, 0).unwrap(), None),
            "remove label" => (Some(store.enqueue_remove_label(inbox, note, 0, 0).unwrap()), None),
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
    for is_gone in [true, false] {
        let f = account().await;
        undone_and_refused(&f, is_gone).await;
        f.flush_at(now() + 3 * 86_400).await.unwrap();
        assert_eq!(on_server(&f, "Archive"), ["Note 1", "Note 2"], "gone: {is_gone}: nobody looked yet");
        assert_eq!((here(&f, "INBOX"), here(&f, "Archive")), (own(&["Note 1"]), own(&["Note 2"])), "gone: {is_gone}");
        f.sync().await;
        f.sync().await;
        assert_back_in_inbox(&f, &format!("gone: {is_gone}"));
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

/// A sync has read Inbox and Archive when a move is sent, its answer is lost,
/// it is undone and refused then. What that sync saw is older than all of
/// this, so the undo waits for the next one.
#[tokio::test(flavor = "multi_thread")]
async fn a_sync_that_read_too_early_does_not_end_an_undo() {
    for is_gone in [true, false] {
        let f = account_with_junk().await;
        sync_and_meanwhile(&f, "Junk", undone_and_refused(&f, is_gone)).await;
        for _ in 0..2 {
            f.sync().await;
        }
        assert_back_in_inbox(&f, &format!("gone: {is_gone}"));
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
        assert_eq!(
            (flags_of(&f, "INBOX", 8), flags_of(&f, "Archive", 4)),
            ("\\Flagged".into(), "\\Seen".into()),
            "{way}"
        );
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

/// How the message comes to Archive, or seems to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Arrives {
    /// By `MOVE`, without a name.
    Moved,
    /// By COPY, without a name.
    Copied,
    /// The COPY never arrives, and another client removes the original.
    NeverCopied,
    /// Another client removes the original, and `MOVE` is answered OK.
    WasGone,
}

/// The server does not name the copy, or there is none: an undo is too late,
/// or given up once the command is over, and no copy is moved, whichever there
/// are. That holds before and after a sync, for a single new copy, another
/// client's in its place, or several, and with numbers known from before
/// Archive was renumbered.
#[tokio::test(flavor = "multi_thread")]
async fn a_copy_without_a_name_is_never_moved_back() {
    let mut runs = Vec::new();
    for arrives in [Arrives::Moved, Arrives::Copied, Arrives::NeverCopied, Arrives::WasGone] {
        for others in ["none", "beside it", "in its place"] {
            for renumbered in [false, true] {
                for undone in ["meanwhile", "after the answer", "after a sync"] {
                    let case =
                        format!("{arrives:?}, another copy: {others}, renumbered: {renumbered}, undone {undone}");
                    let run = tokio::spawn(async move {
                        let _turn = TURNS.acquire().await.unwrap();
                        wrongs_without_a_name(arrives, others, renumbered, undone).await
                    });
                    runs.push((case, run));
                }
            }
        }
    }
    let mut failed = Vec::new();
    for (case, run) in runs {
        let wrong = run.await.unwrap();
        if !wrong.is_empty() {
            failed.push(format!("{case}: {}", wrong.join("; ")));
        }
    }
    assert!(failed.is_empty(), "{} are wrong\n{}", failed.len(), failed.join("\n"));
}

/// One case of [`a_copy_without_a_name_is_never_moved_back`].
///
/// Inputs: how the message comes to Archive, which other copy there is,
/// whether Archive was renumbered before, and when the move is undone.
/// Returns what is wrong at the end.
async fn wrongs_without_a_name(arrives: Arrives, others: &str, renumbered: bool, undone: &str) -> Vec<String> {
    let f = Fixture::new(vec![
        ("INBOX", mailbox("", [(1, message(1, "\\Flagged")), (7, message(7, ""))])),
        ("Work", mailbox("", [(5, message(1, "\\Seen")), (6, message(6, ""))])),
        ("Archive", mailbox("\\Archive", [(2, message(2, ""))])),
    ])
    .await;
    if renumbered {
        // An earlier move made a copy there with the UID that comes next again.
        let work = f.id("Work");
        f.core.move_to(work, doc(&f, work, "Note 1"), f.id("Archive"), Duration::ZERO).unwrap();
        f.sync().await;
        f.on_server("Archive", |m| {
            m.uidvalidity = 2;
            m.messages.remove(&3);
        });
        f.sync().await;
    }
    f.on_server("INBOX", |m| {
        (m.no_copyuid, m.absent_is_fine) = (true, true);
        m.no_move = matches!(arrives, Arrives::Copied | Arrives::NeverCopied);
    });
    let archived = archive(&f);
    if arrives == Arrives::NeverCopied {
        let kind = FaultKind::NotArrived;
        f.on_server("INBOX", |m| m.fault = Some(Fault { command: "UID COPY", kind, pause: None }));
        f.flush().await.unwrap_err();
    }
    if matches!(arrives, Arrives::NeverCopied | Arrives::WasGone) {
        f.on_server("INBOX", |m| m.messages.remove(&1));
    }
    let meanwhile = undone == "meanwhile";
    let (flushed, accepted) = if meanwhile && arrives != Arrives::NeverCopied {
        flush_and_meanwhile(&f, "INBOX", Held::Change, |core| core.undo(archived).unwrap()).await
    } else {
        let accepted = meanwhile && f.core.undo(archived).unwrap();
        (f.flush().await.unwrap(), accepted)
    };
    let mut wrong = Vec::new();
    if (accepted, flushed) != (meanwhile, FlushReport { applied: 1, rejected: usize::from(meanwhile) }) {
        wrong.push(format!("undo accepted: {accepted}, {flushed:?}"));
    }
    f.on_server("Archive", |m| {
        let next = m.messages.keys().max().unwrap() + 1;
        if others == "in its place" {
            m.messages.remove(&3);
        }
        if others != "none" {
            m.messages.insert(next, message(1, "\\Seen \\Answered"));
        }
    });
    let there = uids(&f, "Archive");
    if undone == "after a sync" {
        f.sync().await;
    }
    if f.core.undo(archived).unwrap() {
        wrong.push("the undo was accepted".into());
    }
    f.flush().await.unwrap();
    for _ in 0..2 {
        f.sync().await;
    }
    if (uids(&f, "INBOX"), uids(&f, "Archive")) != (vec![7], there.clone()) {
        let moved =
            f.on_server("INBOX", |m| m.messages.iter().map(|(uid, m)| (*uid, m.flags.clone())).collect::<Vec<_>>());
        wrong.push(format!("Archive had {there:?} and has {:?}, the Inbox {moved:?}", uids(&f, "Archive")));
    }
    for name in ["INBOX", "Work", "Archive"] {
        if here(&f, name) != on_server(&f, name) {
            wrong.push(format!("{name}: {:?} here, {:?} on the server", here(&f, name), on_server(&f, name)));
        }
    }
    assert_nothing_queued(&f, undone);
    wrong
}

/// Every way a server may name the new copy, and answers that name none. The
/// undo takes the very copy that was named or is too late.
#[tokio::test(flavor = "multi_thread")]
async fn the_name_of_a_copy_is_read_wherever_the_answer_has_it() {
    let answers: [(bool, &'static [&'static str]); 17] = [
        (true, &["OK [COPYUID {v} {uid} {new}] done"]),
        (true, &["* OK [COPYUID {v} {uid} {new}] done", "OK done"]),
        (true, &["* OK [copyuid {v} {uid} {new}]", "* 1 EXPUNGE", "OK done"]),
        (true, &["* 1 EXPUNGE", "* 1 EXISTS", "* OK [COPYUID {v} {uid} {new}] done", "OK [READ-WRITE] done"]),
        (true, &["* OK [COPYUID {v} {uid} {new}] done", "* 1 EXPUNGE", "OK [COPYUID {v} {uid} {new}] done"]),
        (true, &["* OK [COPYUID {v} {uid}:4 {new}:6] done", "OK done"]),
        (true, &["OK [COPYUID {v} 8,{uid},9:10 90,{new},91:92] done"]),
        (false, &["OK done"]),
        (false, &["OK [COPYUID {v} {uid}] done"]),
        (false, &["OK [COPYUID {v} {uid} {new}:9] done"]),
        (false, &["OK [COPYUID {v} 6 {new}] done"]),
        (false, &["OK [COPYUID 0 {uid} {new}] done"]),
        (false, &["OK [COPYUID {v} 0,{uid} {new},4] done"]),
        (false, &["OK [COPYUID {v} {uid},2 {new},{new}] done"]),
        (false, &["OK [COPYUID {v} {uid} x{new}] done"]),
        (false, &["* OK [COPYUID {v} {uid} 2] done", "OK [COPYUID {v} {uid} {new}] done"]),
        (false, &["* NO [COPYUID {v} {uid} {new}] done", "OK done"]),
    ];
    for (named, answer) in answers {
        for by_copy in [false, true] {
            for meanwhile in [false, true] {
                let case = format!("{answer:?}, COPY: {by_copy}, undone meanwhile: {meanwhile}");
                let f = account_with_another().await;
                f.on_server("INBOX", |m| (m.no_move, m.copy_answer) = (by_copy, Some(answer)));
                let archived = archive(&f);
                if meanwhile {
                    let (flushed, undone) =
                        flush_and_meanwhile(&f, "INBOX", Held::Change, |core| core.undo(archived).unwrap()).await;
                    assert!(undone, "{case}");
                    assert_eq!(flushed, FlushReport { applied: 1, rejected: usize::from(!named) }, "{case}");
                } else {
                    assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 1, rejected: 0 }, "{case}");
                    assert_eq!(f.core.undo(archived).unwrap(), named, "{case}");
                }
                for _ in 0..2 {
                    f.sync().await;
                }
                let expected = if named { (vec![7, 8], vec![2]) } else { (vec![7], vec![2, 3]) };
                assert_eq!((uids(&f, "INBOX"), uids(&f, "Archive")), expected, "{case}");
                assert_nothing_queued(&f, &case);
            }
        }
    }
}

/// Another client gives the message the label, and Rimu sees that before its
/// own change is sent, at first or after an attempt without an answer. There is
/// nothing to change then, and an undo leaves the label there. So it does when
/// the message is moved to a label it has.
#[tokio::test(flavor = "multi_thread")]
async fn a_label_that_was_there_stays_after_an_undo() {
    for (moved, unanswered) in [(false, false), (false, true), (true, false)] {
        let case = format!("moved: {moved}, an attempt before: {unanswered}");
        let f = gmail().await;
        let (inbox, work) = (f.id("INBOX"), f.id("Work"));
        let (note, store) = (doc(&f, inbox, "Note 1"), f.core.store());
        let later = now() + 3_600;
        let queued = if moved {
            store.enqueue_move(inbox, note, work, later, 0).unwrap()
        } else {
            store.enqueue_add_label(inbox, note, work, later, 0).unwrap().unwrap()
        };
        if unanswered {
            let kind = FaultKind::NotArrived;
            f.on_server("INBOX", |m| m.fault = Some(Fault { command: "UID COPY", kind, pause: None }));
            f.flush_at(later + 1).await.unwrap_err();
        }
        f.on_server("Work", |m| m.messages.insert(8, FakeMessage { gmail_id: Some(77), ..message(1, "") }));
        f.sync().await;
        assert!(store.mailbox_copies(work).unwrap().contains(&(8, Flags::default())), "{case}: seen");
        // A COPY would be refused.
        f.on_server("INBOX", |m| m.fault = Some(Fault { command: "UID COPY", kind: FaultKind::Refused, pause: None }));
        assert_eq!(f.flush_at(later + 2).await.unwrap(), FlushReport { applied: 1, rejected: 0 }, "{case}");
        f.on_server("INBOX", |m| m.fault = None);
        f.sync().await;
        assert!(!f.core.undo(queued).unwrap(), "{case}: too late");
        f.flush().await.unwrap();
        f.sync().await;
        assert_eq!((uids(&f, "Work"), store.mailbox_copies(work).unwrap().len()), (vec![8], 1), "{case}");
        assert_eq!(uids(&f, "INBOX").len(), usize::from(!moved), "{case}");
        assert_nothing_queued(&f, &case);
    }
}

/// The server is busy, or does not answer, when an added label is undone.
/// Until the undo is sent again another client may have taken the label off,
/// and given it anew. The undo is about the copy it was made for and leaves
/// any other, whether or not a sync has shown it; then it is given up.
#[tokio::test(flavor = "multi_thread")]
async fn a_repeated_undo_of_a_label_leaves_a_newer_one() {
    let mut wrong = Vec::new();
    for change in ["nothing", "gone", "replaced", "renumbered", "unanswered"] {
        for (meanwhile, seen) in [(false, false), (false, true), (true, false), (true, true)] {
            let case = format!("{change}, undone meanwhile: {meanwhile}, seen: {seen}");
            let f = gmail().await;
            let (inbox, work) = (f.id("INBOX"), f.id("Work"));
            let added = f.core.store().enqueue_add_label(inbox, doc(&f, inbox, "Note 1"), work, 0, 0).unwrap().unwrap();
            let is_unanswered = change == "unanswered";
            let interrupt = |f: &Fixture, on: bool| {
                let fault = Fault { command: "UID STORE", kind: FaultKind::NoAnswer, pause: None };
                for name in ["INBOX", "All Mail"] {
                    f.on_server(name, |m| {
                        m.busy = on && !is_unanswered;
                        m.fault = (on && is_unanswered).then(|| fault.clone());
                    });
                }
            };
            if meanwhile {
                let undo = |core: &Core| {
                    interrupt(&f, true);
                    core.undo(added).unwrap()
                };
                assert!(flush_and_meanwhile(&f, "INBOX", Held::Change, undo).await.1, "{case}");
            } else {
                f.flush().await.unwrap();
                f.sync().await;
                interrupt(&f, true);
                assert!(f.core.undo(added).unwrap(), "{case}");
            }
            let first = f.flush().await;
            assert_eq!(first.is_err(), is_unanswered, "{case}: {first:?}");
            interrupt(&f, false);
            f.on_server("Work", |m| match change {
                "nothing" | "unanswered" => {}
                "gone" => m.messages.clear(),
                "replaced" => {
                    let copy = m.messages.remove(&1).unwrap();
                    m.messages.insert(8, copy);
                }
                "renumbered" => m.uidvalidity += 1,
                other => panic!("{other}"),
            });
            if seen {
                f.sync().await;
            }
            let sent = f.flush_at(now() + 3_601).await.unwrap();
            f.sync().await;
            let (left, is_refused) = match change {
                "nothing" | "gone" | "unanswered" => (vec![], false),
                "replaced" => (vec![8], true),
                "renumbered" => (vec![1], true),
                other => panic!("{other}"),
            };
            // The sync that finds other numbers gives the undo up itself, and
            // one may send what the server did not answer.
            let is_told = seen && ["renumbered", "unanswered"].contains(&change);
            let here: Vec<u32> = f.core.store().mailbox_copies(work).unwrap().iter().map(|(uid, _)| *uid).collect();
            if (uids(&f, "Work"), &here) != (left.clone(), &left)
                || (!is_told && sent.rejected != usize::from(is_refused))
            {
                wrong.push(format!("{case}: {:?} on the server, {here:?} here, {sent:?}", uids(&f, "Work")));
            }
            assert_nothing_queued(&f, &case);
        }
    }
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// The label's copy is there when the undo looks, and while the undo waits for
/// the mailbox it is sent through, another client gives the label anew and a
/// sync records that. The newer label stays, and the undo is given up.
#[tokio::test(flavor = "multi_thread")]
async fn a_label_given_again_while_its_undo_waits_stays() {
    for replaced in [false, true] {
        let case = format!("replaced: {replaced}");
        let f = gmail().await;
        let (inbox, work) = (f.id("INBOX"), f.id("Work"));
        let added = f.core.store().enqueue_add_label(inbox, doc(&f, inbox, "Note 1"), work, 0, 0).unwrap().unwrap();
        f.flush().await.unwrap();
        f.sync().await;
        let (examined, selected) = (Arc::new(Barrier::new(2)), Arc::new(Barrier::new(2)));
        f.on_server("Work", |m| m.examine_pause = Some(examined.clone()));
        let acting = async {
            examined.wait().await;
            f.on_server("Work", |m| m.examine_pause = None);
            assert!(f.core.undo(added).unwrap(), "{case}");
            for name in ["INBOX", "All Mail"] {
                f.on_server(name, |m| m.select_pause = Some(selected.clone()));
            }
            let replacing = async {
                selected.wait().await;
                for name in ["INBOX", "All Mail"] {
                    f.on_server(name, |m| m.select_pause = None);
                }
                if replaced {
                    f.on_server("Work", |m| {
                        let copy = m.messages.remove(&1).unwrap();
                        m.messages.insert(8, copy);
                    });
                }
                examined.wait().await;
                let has_newer = || f.core.store().mailbox_copies(work).unwrap().iter().any(|(uid, _)| *uid == 8);
                for _ in 0..200 {
                    if !replaced || has_newer() {
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(20)).await;
                }
                assert_eq!(has_newer(), replaced, "{case}: recorded by the sync");
                selected.wait().await;
            };
            tokio::join!(f.flush(), replacing).0.unwrap()
        };
        let (_, sent) = tokio::join!(f.sync(), acting);
        assert_eq!((sent.applied, sent.rejected), if replaced { (0, 1) } else { (1, 0) }, "{case}: {sent:?}");
        f.sync().await;
        let left = if replaced { vec![8] } else { vec![] };
        let here: Vec<u32> = f.core.store().mailbox_copies(work).unwrap().iter().map(|(uid, _)| *uid).collect();
        assert_eq!((uids(&f, "Work"), here), (left.clone(), left), "{case}");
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

/// A move whose last answer was lost is refused then and was undone meanwhile.
/// Its own copy, which has a name, comes back, although another client put one
/// into the Inbox since.
#[tokio::test(flavor = "multi_thread")]
async fn another_copy_at_home_is_not_the_message_coming_back() {
    let f = account_with_another().await;
    let archived = archive_with_fault(&f, "UID EXPUNGE", FaultKind::NoAnswer).await;
    assert!(f.core.undo(archived).unwrap());
    f.on_server("INBOX", |m| {
        m.refuse_next_select = true;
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
/// first one, and is told once. A move that was carried out and whose copy has
/// no name stands, also when it is undone.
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
        ("UID COPY", NotArrived, false, [MOVED, IN_PLACE, MOVED, IN_PLACE]),
        ("UID COPY", NoAnswer, false, [MOVED_TWICE, IN_BOTH, MOVED_TWICE, IN_BOTH]),
        ("UID COPY", Refused, false, [IN_PLACE; 4]),
        ("UID STORE", NotArrived, false, [MOVED_TWICE, IN_BOTH, MOVED_TWICE, IN_BOTH]),
        ("UID STORE", NoAnswer, false, [MOVED; 4]),
        ("UID STORE", Refused, false, [IN_BOTH; 4]),
        ("UID EXPUNGE", NotArrived, false, [MOVED; 4]),
        ("UID EXPUNGE", NoAnswer, false, [MOVED; 4]),
        ("UID EXPUNGE", Refused, false, [MOVED; 4]),
    ];
    let rows: Vec<_> = table
        .into_iter()
        .map(|row| {
            tokio::spawn(async move {
                let _turn = TURNS.acquire().await.unwrap();
                wrong_outcomes(row).await
            })
        })
        .collect();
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
            let expected = outcomes[usize::from(undone != Undone::Never) * 2 + usize::from(refused)];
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
        // done cannot be undone without a name for its copy.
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
                    assert_eq!(f.core.undo(archived).unwrap(), named, "{case}");
                    f.sync().await;
                }
                f.sync().await;
                let (name, uid) = if undone && named { ("INBOX", 8) } else { ("Archive", 3) };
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
        let (text, flags) =
            if undo { ("\\Flagged", Flags::FLAGGED) } else { ("\\Flagged \\Seen", Flags::FLAGGED.with(Flags::SEEN)) };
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
