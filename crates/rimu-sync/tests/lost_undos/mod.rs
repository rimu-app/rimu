//! What is told of accepted undos that come to nothing: each one once, as soon
//! as it is known, and none of which nothing was lost.

use super::*;

/// What is told of message 1.
///
/// Inputs: the account, what the undo was to do, where the message is and the
/// mailbox it was to go back to, or the label's.
fn told(f: &Fixture, kind: LostUndoKind, found_in: Option<&str>, target: &str) -> Vec<LostUndo> {
    let found_in = found_in.map(|name| f.id(name));
    let (subject, target_name) = ("Note 1".to_string(), target.to_string());
    vec![LostUndo { message: 1, subject, kind, found_in, target: Some(f.id(target)), target_name }]
}

/// The end of an undone move that stands.
fn stays_moved(f: &Fixture) -> Vec<LostUndo> {
    told(f, LostUndoKind::MoveBack, Some("Archive"), "INBOX")
}

/// Label message 1 "Work" on Gmail. Returns the action.
fn add_label(f: &Fixture) -> ActionId {
    let inbox = f.id("INBOX");
    f.core.store().enqueue_add_label(inbox, doc(f, inbox, "Note 1"), f.id("Work"), 0, 0).unwrap().unwrap()
}

/// Sync until nothing can change any more. Returns what each round told.
async fn syncs(f: &Fixture) -> Vec<Vec<LostUndo>> {
    let mut each = Vec::new();
    for _ in 0..3 {
        f.sync().await;
        each.push(lost(f));
    }
    each
}

/// The server carried the action out and did not name the copy: that the undo
/// is lost is told by the round that finds the message, and only by that.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_without_a_named_copy_is_told_when_the_message_is_found() {
    for label in [false, true] {
        let f = if label { gmail().await } else { account().await };
        f.on_server("INBOX", |m| m.no_copyuid = true);
        let action = if label { add_label(&f) } else { archive(&f) };
        flush_and_meanwhile(&f, "INBOX", Held::Change, |core| assert!(core.undo(action).unwrap())).await;
        assert_eq!(lost(&f), [], "label: {label}: nobody looked yet");
        let expected = if label { told(&f, LostUndoKind::RemoveLabel, None, "Work") } else { stays_moved(&f) };
        assert_eq!(syncs(&f).await, [expected, vec![], vec![]], "label: {label}");
    }
}

/// The answer is lost, the action is undone, and the server refuses the next
/// attempt for good. If the first one was carried out the undo is lost, and
/// told by the first sync that can see it, however late that is; if not, there
/// was nothing to undo.
#[tokio::test(flavor = "multi_thread")]
async fn an_undo_dropped_with_a_refused_retry_is_told_only_if_the_first_attempt_was_done() {
    for label in [false, true] {
        for done in [false, true] {
            for unread in [None, Some(false), Some(true)] {
                let case = format!("label: {label}, done: {done}, destination not listed at first: {unread:?}");
                let f = if label { gmail().await } else { account().await };
                let (command, dest) = if label { ("UID COPY", "Work") } else { ("UID MOVE", "Archive") };
                let kind = if done { FaultKind::NoAnswer } else { FaultKind::NotArrived };
                f.on_server("INBOX", |m| m.fault = Some(Fault { command, kind, pause: None }));
                let action = if label { add_label(&f) } else { archive(&f) };
                f.flush().await.unwrap_err();
                assert!(f.core.undo(action).unwrap(), "{case}");
                f.on_server("INBOX", |m| m.refuse_next_select = true);
                assert_eq!(f.flush().await.unwrap().rejected, 1, "{case}");
                f.flush_at(now() + 2 * 86_400).await.unwrap();
                assert_eq!(lost(&f), [], "{case}: not known yet");
                if let Some(home) = unread {
                    // A mailbox that was not listed says nothing.
                    let name = if home { "INBOX" } else { dest };
                    f.on_server(name, |m| m.refuse_search = true);
                    f.sync().await;
                    if !(label && home) {
                        assert_eq!(lost(&f), [], "{case}: {name} was not read");
                        f.on_server(name, |m| m.refuse_search = false);
                    }
                }
                let expected = match (done, label) {
                    (true, true) => told(&f, LostUndoKind::RemoveLabel, None, "Work"),
                    (true, false) => stays_moved(&f),
                    (false, true | false) => vec![],
                };
                assert_eq!(syncs(&f).await, [expected, vec![], vec![]], "{case}");
            }
        }
    }
}

/// An action that is undone after the server did it, one of each kind that has
/// a text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Undone {
    /// Archived.
    Move,
    /// Labelled "Work".
    Label,
    /// Taken out of the Inbox on Gmail.
    Unlabel,
}

/// Do one of these, let the server carry it out and undo it.
///
/// Returns the account and the mailbox the opposite is sent through.
async fn undone(kind: Undone) -> (Fixture, &'static str) {
    let f = if kind == Undone::Move { account().await } else { gmail().await };
    let inbox = f.id("INBOX");
    let (action, through) = match kind {
        Undone::Move => (archive(&f), "Archive"),
        Undone::Label => (add_label(&f), "INBOX"),
        Undone::Unlabel => {
            (f.core.store().enqueue_remove_label(inbox, doc(&f, inbox, "Note 1"), 0, 0).unwrap(), "All Mail")
        }
    };
    assert_eq!(f.flush().await.unwrap().applied, 1, "{kind:?}");
    f.sync().await;
    assert!(f.core.undo(action).unwrap(), "{kind:?}");
    (f, through)
}

/// What is told when the undo of such an action is lost.
fn told_of(f: &Fixture, kind: Undone) -> Vec<LostUndo> {
    match kind {
        Undone::Move => stays_moved(f),
        Undone::Label => told(f, LostUndoKind::RemoveLabel, None, "Work"),
        Undone::Unlabel => told(f, LostUndoKind::AddLabel, None, "INBOX"),
    }
}

/// The server refuses the opposite for good: told at once, also by a delivery,
/// which reads no mailbox. An undone flag change is not.
#[tokio::test(flavor = "multi_thread")]
async fn a_refused_opposite_is_told_at_once() {
    for kind in [Undone::Move, Undone::Label, Undone::Unlabel] {
        let (f, through) = undone(kind).await;
        f.on_server(through, |m| m.refuse_next_select = true);
        assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 0, rejected: 1 }, "{kind:?}");
        assert_eq!(lost(&f), told_of(&f, kind), "{kind:?}");
        assert_eq!(syncs(&f).await, [[], [], []], "{kind:?}: once");
    }
    let f = account().await;
    let inbox = f.id("INBOX");
    let read = f.core.set_flags(inbox, 1, Flags::SEEN, Flags::default(), Duration::ZERO).unwrap().unwrap();
    f.flush().await.unwrap();
    assert!(f.core.undo(read).unwrap());
    f.on_server("INBOX", |m| m.refuse_next_select = true);
    assert_eq!(f.flush().await.unwrap().rejected, 1);
    assert_eq!((lost(&f), syncs(&f).await), (vec![], vec![vec![]; 3]), "flags");
}

/// The answer to the opposite is lost and the next attempt is refused for
/// good: it is told if the first one was not carried out, and once a sync has
/// seen that.
#[tokio::test(flavor = "multi_thread")]
async fn an_opposite_refused_after_a_lost_answer_is_told_if_it_was_not_done() {
    for kind in [Undone::Move, Undone::Label, Undone::Unlabel] {
        for done in [false, true] {
            let case = format!("{kind:?}, done: {done}");
            let (f, through) = undone(kind).await;
            let command = match kind {
                Undone::Move => "UID MOVE",
                Undone::Label => "UID STORE",
                Undone::Unlabel => "UID COPY",
            };
            let fault = if done { FaultKind::NoAnswer } else { FaultKind::NotArrived };
            f.on_server(through, |m| m.fault = Some(Fault { command, kind: fault, pause: None }));
            f.flush().await.unwrap_err();
            f.on_server(through, |m| m.refuse_next_select = true);
            let refused = f.flush().await.unwrap();
            assert_eq!(lost(&f), [], "{case}: {refused:?}: not known yet");
            let expected = if done { vec![] } else { told_of(&f, kind) };
            assert_eq!(syncs(&f).await, [expected, vec![], vec![]], "{case}");
        }
    }
}

/// Another client gave the label anew, by another copy: that one stays, so the
/// message still has the label and the undo is told as lost. If they only took
/// it off, the message is as the undo wanted it.
#[tokio::test(flavor = "multi_thread")]
async fn the_undo_of_a_label_given_anew_is_told() {
    for anew in [true, false] {
        let (f, _) = undone(Undone::Label).await;
        f.on_server("Work", |m| {
            let copy = m.messages.remove(&1).unwrap();
            if anew {
                m.messages.insert(8, copy);
            }
        });
        f.flush().await.unwrap();
        let expected = if anew { told_of(&f, Undone::Label) } else { vec![] };
        assert_eq!(lost(&f), expected, "anew: {anew}");
        assert_eq!(syncs(&f).await, [[], [], []], "anew: {anew}: once");
    }
}

/// The server numbers the mailbox anew before the opposite is sent.
#[tokio::test(flavor = "multi_thread")]
async fn the_undo_of_a_move_into_a_renumbered_mailbox_is_told() {
    let (f, _) = undone(Undone::Move).await;
    f.on_server("Archive", |m| m.uidvalidity = 2);
    assert_eq!(syncs(&f).await, [stays_moved(&f), vec![], vec![]]);
}

/// The mailbox the message was moved to is deleted before the opposite is sent.
/// The message is nowhere then, and what is told does not say where it is.
#[tokio::test(flavor = "multi_thread")]
async fn the_undo_of_a_move_into_a_deleted_mailbox_is_told() {
    let f = Fixture::new(vec![
        ("INBOX", mailbox("", [(1, message(1, ""))])),
        ("Projects", mailbox("", [(2, message(2, ""))])),
    ])
    .await;
    let moved = f.core.move_to(f.id("INBOX"), 1, f.id("Projects"), Duration::ZERO).unwrap();
    assert_eq!(f.flush().await.unwrap().applied, 1);
    assert!(f.core.undo(moved).unwrap());
    f.state.lock().unwrap().remove("Projects");
    let expected = told(&f, LostUndoKind::MoveBack, None, "INBOX");
    assert_eq!(syncs(&f).await, [expected, vec![], vec![]]);
}

/// Nothing is told of a refused action that was not undone, nor of an undo that
/// did what it was to do.
#[tokio::test(flavor = "multi_thread")]
async fn nothing_is_told_where_no_undo_was_lost() {
    let f = account().await;
    archive(&f);
    f.on_server("INBOX", |m| m.refuse_next_select = true);
    assert_eq!(f.flush().await.unwrap().rejected, 1);
    assert_eq!((lost(&f), syncs(&f).await), (vec![], vec![vec![]; 3]), "refused, not undone");
    for kind in [Undone::Move, Undone::Label, Undone::Unlabel] {
        let (f, _) = undone(kind).await;
        assert_eq!(f.flush().await.unwrap(), FlushReport { applied: 1, rejected: 0 }, "{kind:?}");
        assert_eq!((lost(&f), syncs(&f).await), (vec![], vec![vec![]; 3]), "{kind:?}: undone");
    }
}

/// The server is too busy for an action whose undo waits: neither is done.
#[tokio::test(flavor = "multi_thread")]
async fn nothing_is_told_when_the_action_was_never_done() {
    let f = account().await;
    f.on_server("INBOX", |m| m.refuse_move = Some("NO [INUSE] busy"));
    let archived = archive(&f);
    flush_and_meanwhile(&f, "INBOX", Held::Change, |core| assert!(core.undo(archived).unwrap())).await;
    assert_eq!((lost(&f), syncs(&f).await), (vec![], vec![vec![]; 3]));
    assert_back_in_inbox(&f, "busy");
}

/// The user moves the message on before the lost undo can be told: where it is
/// now is their doing.
#[tokio::test(flavor = "multi_thread")]
async fn nothing_is_told_when_the_user_moved_the_message_since() {
    let (f, _) = undone(Undone::Move).await;
    f.on_server("Archive", |m| m.refuse_next_select = true);
    assert_eq!(f.flush().await.unwrap().rejected, 1);
    let trash = f.core.store().upsert_mailbox(f.account, "Trash", None).unwrap();
    f.state.lock().unwrap().insert("Trash".into(), mailbox("\\Trash", []));
    f.core.move_to(f.id("Archive"), 1, trash, Duration::ZERO).unwrap();
    assert_eq!((lost(&f), syncs(&f).await), (vec![], vec![vec![]; 3]));
    assert_eq!(on_server(&f, "Trash"), ["Note 1"]);
}

/// The user gives the message another label before the lost undo of the first
/// one can be told: that leaves the first label on, so it is told all the same.
#[tokio::test(flavor = "multi_thread")]
async fn a_lost_undo_is_told_when_the_message_got_another_label_since() {
    let (f, through) = undone(Undone::Label).await;
    f.on_server(through, |m| m.refuse_next_select = true);
    assert_eq!(f.flush().await.unwrap().rejected, 1);
    let later = f.core.store().upsert_mailbox(f.account, "Later", None).unwrap();
    f.state.lock().unwrap().insert("Later".into(), mailbox("", []));
    f.core.store().enqueue_add_label(f.id("Work"), 1, later, 0, 0).unwrap().unwrap();
    assert_eq!((lost(&f), syncs(&f).await), (told_of(&f, Undone::Label), vec![vec![]; 3]));
    assert_eq!((on_server(&f, "Work"), on_server(&f, "Later")), (vec!["Note 1".into()], vec!["Note 1".into()]));
}
