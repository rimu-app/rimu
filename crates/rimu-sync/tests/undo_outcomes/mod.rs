//! Undo of every kind of change on a message of which there are two copies,
//! with a change on both, while other clients remove copies or add their own
//! at every moment between the server's answer and the opposite.
//!
//! Every copy has a keyword of its own on the server, so that the end says
//! what became of which. Each has to be where the user's last word puts it;
//! [`may_decline`] names the undos that may be too late instead, and those
//! have to say so.

use rimu_store::{BatchId, DeletionScope};

use super::*;

/// A change of a copy.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Change {
    /// None.
    Nothing,
    /// It is moved to Archive.
    Move,
    /// It is marked read and loses its star.
    Marks,
    /// Its whole mailbox is marked read.
    MarkAll,
    /// It is deleted for good; its mailbox is the Trash then.
    Delete,
}

/// What other clients do.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Event {
    /// Nothing.
    Nothing,
    /// The copy from the Inbox is removed, wherever it is.
    FirstGoes,
    /// The copy from Work is removed, wherever it is.
    SecondGoes,
    /// Another copy comes to Archive.
    Arrives,
    /// Another copy comes to the Inbox.
    ArrivesAtHome,
    /// The copy from the Inbox is removed and another one comes to Archive.
    Replaced,
}

/// When they do it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum When {
    /// After the server's answer, before the mailboxes are read again.
    Answered,
    /// After that reading, before the undo; the next sync tells.
    Read,
    /// After the undo, before the opposite is sent.
    Undone,
}

/// One combination.
#[derive(Debug, Clone, Copy)]
struct Case {
    /// The changes of the copy in the Inbox and of the one in Work.
    changes: [Change; 2],
    /// Which of them are undone.
    undone: [bool; 2],
    /// Whether the undo comes before the mailboxes are read again.
    early: bool,
    /// What other clients do.
    event: Event,
    /// When they do it.
    when: When,
    /// Whether the server has `MOVE`, and UIDPLUS.
    can: (bool, bool),
    /// Whether it names the new copy of each of the two.
    named: [bool; 2],
}

/// All combinations, in a fixed order.
fn cases() -> Vec<Case> {
    let mut all = Vec::new();
    for first in [Change::Move, Change::Marks, Change::MarkAll] {
        for second in [Change::Nothing, Change::Move, Change::Marks, Change::MarkAll, Change::Delete] {
            for undone in [[true, false], [false, true], [true, true]] {
                for early in [false, true] {
                    for event in [
                        Event::Nothing,
                        Event::FirstGoes,
                        Event::SecondGoes,
                        Event::Arrives,
                        Event::ArrivesAtHome,
                        Event::Replaced,
                    ] {
                        for when in [When::Answered, When::Read, When::Undone] {
                            for can in [(true, true), (false, true), (false, false)] {
                                for named in [[true, true], [true, false], [false, true], [false, false]] {
                                    let changes = [first, second];
                                    all.push(Case { changes, undone, early, event, when, can, named });
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    // Without UIDPLUS no copy has a name, and there is nothing to undo of no
    // change.
    all.retain(|case| {
        (case.can.1 || case.named == [false, false]) && !(case.changes[1] == Change::Nothing && case.undone[1])
    });
    all
}

/// The keywords of the two copies and of the other clients' ones.
const TAGS: [&str; 3] = ["$first", "$second", "$other"];
/// Where the two copies are at first, with their flags.
const HOMES: [(&str, &str); 2] = [("INBOX", "\\Flagged"), ("Work", "\\Answered")];
/// The mailboxes.
const NAMES: [&str; 3] = ["INBOX", "Work", "Archive"];

/// A copy on the server: its mailbox and its flags without the keyword.
type Place = (&'static str, String);

/// The flags of a copy in a fixed order, without keywords and the deletion
/// mark.
fn flags_in_order(flags: &str) -> String {
    let mut flags: Vec<&str> = flags.split_whitespace().filter(|f| f.starts_with('\\') && *f != "\\Deleted").collect();
    flags.sort_unstable();
    flags.join(" ")
}

/// Where the copies with a keyword are on the server.
fn tagged(f: &Fixture, tag: &str) -> Vec<Place> {
    let mut found = Vec::new();
    for name in NAMES {
        f.on_server(name, |m| {
            let there = m.messages.values().filter(|m| m.flags.contains(tag) && !m.flags.contains("\\Deleted"));
            found.extend(there.map(|message| (name, flags_in_order(&message.flags))));
        });
    }
    found
}

/// Remove the copies with a keyword, as another client does. No UID is given
/// out again.
fn remove(f: &Fixture, tag: &str) {
    for name in NAMES {
        f.on_server(name, |m| {
            let last = m.messages.keys().next_back().copied().unwrap_or(0);
            m.messages.retain(|_, message| !message.flags.contains(tag));
            if m.messages.keys().next_back().is_none_or(|uid| *uid < last) {
                m.messages.insert(last + 1, message(100 + last, ""));
            }
        });
    }
}

/// Put another client's copy of message 1 into a mailbox.
fn arrive(f: &Fixture, name: &str) {
    f.on_server(name, |m| {
        let uid = m.messages.keys().next_back().map_or(1, |last| last + 1);
        m.messages.insert(uid, message(1, &format!("\\Draft {}", TAGS[2])));
    });
}

/// Something to undo.
#[derive(Debug, Clone, Copy)]
enum Queued {
    /// Nothing.
    Nothing,
    /// One action.
    One(ActionId),
    /// A batch, and how many copies it covers.
    Batch(BatchId, u32),
}

/// Make a change to the copy in a mailbox. Returns what to undo.
fn make(f: &Fixture, change: Change, name: &str) -> Queued {
    let mailbox = f.id(name);
    let note = doc(f, mailbox, "Note 1");
    let now = Duration::ZERO;
    let batch = |queued: rimu_store::QueuedBatch| Queued::Batch(queued.batch.unwrap(), queued.messages);
    match change {
        Change::Nothing => Queued::Nothing,
        Change::Move => Queued::One(f.core.move_to(mailbox, note, f.id("Archive"), now).unwrap()),
        Change::Marks => {
            Queued::One(f.core.set_flags(mailbox, note, Flags::SEEN, Flags::FLAGGED, now).unwrap().unwrap())
        }
        Change::MarkAll => batch(f.core.mark_all_read(Scope::Mailbox(mailbox), now).unwrap()),
        Change::Delete => {
            let plan = f.core.deletion_plan(DeletionScope::Messages(&[(mailbox, note)])).unwrap();
            batch(f.core.delete_for_good(&plan.parts, now).unwrap())
        }
    }
}

/// Undo a change. Returns whether that was accepted for every copy.
fn undo(f: &Fixture, queued: Queued) -> bool {
    match queued {
        Queued::Nothing => false,
        Queued::One(action) => f.core.undo(action).unwrap(),
        Queued::Batch(batch, copies) => f.core.undo_batch(batch).unwrap().undone == copies,
    }
}

impl Case {
    /// Let the other clients do their part, if this is the moment.
    fn play(&self, f: &Fixture, when: When) {
        if self.when != when {
            return;
        }
        match self.event {
            Event::Nothing => {}
            Event::FirstGoes => remove(f, TAGS[0]),
            Event::SecondGoes => remove(f, TAGS[1]),
            Event::Arrives => arrive(f, "Archive"),
            Event::ArrivesAtHome => arrive(f, "INBOX"),
            Event::Replaced => {
                remove(f, TAGS[0]);
                arrive(f, "Archive");
            }
        }
    }

    /// Whether another client removes a copy.
    fn goes(&self, which: usize) -> bool {
        match self.event {
            Event::Nothing | Event::Arrives | Event::ArrivesAtHome => false,
            Event::FirstGoes | Event::Replaced => which == 0,
            Event::SecondGoes => which == 1,
        }
    }

    /// Where other clients' copies are at the end.
    fn others(&self) -> Vec<Place> {
        match self.event {
            Event::Nothing | Event::FirstGoes | Event::SecondGoes => Vec::new(),
            Event::Arrives | Event::Replaced => vec![("Archive", "\\Draft".into())],
            Event::ArrivesAtHome => vec![("INBOX", "\\Draft".into())],
        }
    }

    /// Where a copy is once its change was made: nowhere, or in a mailbox with
    /// these flags.
    fn changed(&self, which: usize) -> Vec<Place> {
        let (home, flags) = HOMES[which];
        let read = |star: bool| {
            let kept = flags.split_whitespace().filter(|flag| star || *flag != "\\Flagged").collect::<Vec<_>>();
            flags_in_order(&format!("{} \\Seen", kept.join(" ")))
        };
        match self.changes[which] {
            Change::Nothing => vec![(home, flags.into())],
            Change::Move => vec![("Archive", flags.into())],
            Change::Marks => vec![(home, read(false))],
            Change::MarkAll => vec![(home, read(true))],
            Change::Delete => Vec::new(),
        }
    }

    /// Whether the undo of a change is too late although the copy is there, or
    /// was deleted: no name says which copy the move made.
    fn may_decline(&self, which: usize) -> bool {
        match self.changes[which] {
            Change::Delete => true,
            Change::Nothing | Change::Marks | Change::MarkAll => false,
            Change::Move => !self.named[which],
        }
    }
}

/// Play one combination. Returns what is wrong at the end.
async fn wrongs(case: Case) -> Vec<String> {
    let trash = if case.changes[1] == Change::Delete { "\\Trash" } else { "" };
    let copy = |which: usize| message(1, &format!("{} {}", HOMES[which].1, TAGS[which]));
    let f = Fixture::new(vec![
        ("INBOX", mailbox("", [(1, copy(0)), (7, message(7, ""))])),
        ("Work", mailbox(trash, [(5, copy(1)), (6, message(6, ""))])),
        ("Archive", mailbox("\\Archive", [(2, message(2, ""))])),
    ])
    .await;
    for (which, (home, _)) in HOMES.into_iter().enumerate() {
        let named = case.named[which];
        f.on_server(home, |m| (m.no_move, m.no_uidplus, m.no_copyuid) = (!case.can.0, !case.can.1, !named));
    }
    let queued = [0, 1].map(|which| make(&f, case.changes[which], HOMES[which].0));
    let mut rejected = f.flush().await.unwrap().rejected;
    let mut told = lost(&f);
    let undo_all = |f: &Fixture| [0, 1].map(|which| case.undone[which] && undo(f, queued[which]));
    let mut accepted = [false; 2];
    case.play(&f, When::Answered);
    if case.early {
        accepted = undo_all(&f);
        case.play(&f, When::Undone);
    }
    rejected += f.sync().await.actions_rejected;
    told.extend(lost(&f));
    case.play(&f, When::Read);
    if !case.early {
        accepted = undo_all(&f);
        case.play(&f, When::Undone);
    }
    rejected += f.flush().await.unwrap().rejected;
    told.extend(lost(&f));
    for _ in 0..3 {
        rejected += f.sync().await.actions_rejected;
        told.extend(lost(&f));
    }

    assert_nothing_queued(&f, &format!("{case:?}"));
    let mut wrong = Vec::new();
    for name in NAMES {
        let mut there = f.on_server(name, |m| {
            let kept = m.messages.iter().filter(|(_, m)| !m.flags.contains("\\Deleted"));
            kept.map(|(uid, m)| (*uid, flags_in_order(&m.flags).replace("\\Draft", ""))).collect::<Vec<_>>()
        });
        there.sort();
        let words = [(Flags::ANSWERED, "\\Answered"), (Flags::FLAGGED, "\\Flagged"), (Flags::SEEN, "\\Seen")];
        let listed = f.core.store().mailbox_copies(f.id(name)).unwrap().into_iter().map(|(uid, flags)| {
            let set: Vec<&str> =
                words.iter().filter(|(flag, _)| flags.contains(*flag)).map(|(_, word)| *word).collect();
            (uid, set.join(" "))
        });
        let mut listed: Vec<_> = listed.collect();
        listed.sort();
        if listed != there {
            wrong.push(format!("{name}: {listed:?} here, {there:?} on the server"));
        }
    }
    if tagged(&f, TAGS[2]) != case.others() {
        wrong.push(format!("another client's copy: {:?}", tagged(&f, TAGS[2])));
    }
    for which in [0, 1] {
        let found = tagged(&f, TAGS[which]);
        let (home, flags) = HOMES[which];
        if case.goes(which) {
            if !found.is_empty() {
                wrong.push(format!("{} is back: {found:?}", TAGS[which]));
            }
            continue;
        }
        let is_undone = found == [(home, flags.to_string())];
        let is_changed = found == case.changed(which);
        let is_said = !accepted[which] || rejected > 0;
        let is_right = match (case.undone[which], case.may_decline(which)) {
            (true, false) => is_undone,
            (true, true) => is_undone || (is_changed && is_said),
            (false, _) => is_changed,
        };
        // A message that is in the mailbox it was to go back to is back there,
        // whichever copy that is.
        let at_home = f.core.store().mailbox_copies(f.id(home)).unwrap().iter().any(|(uid, _)| {
            f.on_server(home, |m| String::from_utf8_lossy(&m.messages[uid].raw).contains("Subject: Note 1\r\n"))
        });
        let is_lost = accepted[which] && case.changes[which] == Change::Move && !at_home;
        let times = told.iter().filter(|undo| undo.target == Some(f.id(home))).count();
        if times != usize::from(is_lost) {
            wrong.push(format!("{}: told {times} times that its undo is lost, which is {is_lost}", TAGS[which]));
        }
        if !is_right {
            wrong.push(format!("{}: {found:?}, undo accepted: {}, refused: {rejected}", TAGS[which], accepted[which]));
        }
    }
    wrong
}

/// Play some of the combinations, a few at a time.
///
/// Inputs: how many and which comes first; they are spread evenly over all.
/// Fails with those that end wrong.
async fn check(count: usize, start: usize) {
    let all = cases();
    // A prime that divides no dimension, so that every step changes all.
    const STEP: usize = 7_919;
    let picked = (0..count.min(all.len())).map(|at| all[(start + at * STEP) % all.len()]);
    let runs: Vec<_> = picked
        .map(|case| {
            tokio::spawn(async move {
                let _turn = TURNS.acquire().await.unwrap();
                (case, wrongs(case).await)
            })
        })
        .collect();
    let mut failed = Vec::new();
    for run in runs {
        let (case, wrong) = run.await.unwrap();
        if !wrong.is_empty() {
            failed.push(format!("{case:?}: {wrong:?}"));
        }
    }
    println!("{} of {} combinations, {} wrong", count.min(all.len()), all.len(), failed.len());
    assert!(failed.is_empty(), "{} are wrong\n{}", failed.len(), failed[..failed.len().min(25)].join("\n"));
}

/// A sample of the combinations ends as the user asked, or the undo says that
/// it is too late.
#[tokio::test(flavor = "multi_thread")]
async fn undone_changes_of_two_copies_end_where_they_belong() {
    check(120, 0).await;
}

/// The same with all of them, which takes some minutes. `UNDO_CASES` says how
/// many, `UNDO_START` which comes first.
#[tokio::test(flavor = "multi_thread")]
#[ignore = "takes minutes"]
async fn every_undone_change_of_two_copies_ends_where_it_belongs() {
    let number = |name: &str| std::env::var(name).ok().and_then(|text| text.parse().ok());
    check(number("UNDO_CASES").unwrap_or(usize::MAX), number("UNDO_START").unwrap_or(0)).await;
}

/// A change of a Gmail message's labels. It is in the Inbox and in All Mail.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LabelChange {
    /// "Work" is added.
    Add,
    /// "INBOX" is taken off.
    Remove,
}

/// What other clients do to the label that is changed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LabelEvent {
    /// Nothing.
    Nothing,
    /// They take it off.
    Goes,
    /// They take it off and add it again, which makes another copy.
    ComesAnew,
    /// They delete the message.
    AllGoes,
}

/// Play one change of a label that is undone.
///
/// Inputs: the change, what other clients do and when, and whether the undo
/// comes before the first reading and the server names the new copy. Returns
/// what is wrong at the end.
async fn label_wrongs(change: LabelChange, event: LabelEvent, when: When, early: bool, named: bool) -> Vec<String> {
    let f = gmail().await;
    for name in ["INBOX", "All Mail"] {
        f.on_server(name, |m| m.no_copyuid = !named);
    }
    let (inbox, work) = (f.id("INBOX"), f.id("Work"));
    let note = doc(&f, inbox, "Note 1");
    let (label, queued) = match change {
        LabelChange::Add => ("Work", f.core.store().enqueue_add_label(inbox, note, work, 0, 0).unwrap().unwrap()),
        LabelChange::Remove => ("INBOX", f.core.store().enqueue_remove_label(inbox, note, 0, 0).unwrap()),
    };
    let play = |now: When| {
        if now != when || event == LabelEvent::Nothing {
            return;
        }
        let gone: &[&str] = if event == LabelEvent::AllGoes { &["INBOX", "Work", "All Mail"] } else { &[label] };
        for name in gone {
            f.on_server(name, |m| {
                let last = m.messages.keys().next_back().copied().unwrap_or(0);
                m.messages.clear();
                m.messages.insert(last + 1, FakeMessage { gmail_id: Some(100), ..message(100, "") });
            });
        }
        if event == LabelEvent::ComesAnew {
            f.on_server(label, |m| {
                let uid = m.messages.keys().next_back().unwrap() + 1;
                m.messages.insert(uid, FakeMessage { gmail_id: Some(77), ..message(1, "") });
            });
        }
    };
    let mut rejected = f.flush().await.unwrap().rejected;
    let mut told = lost(&f);
    play(When::Answered);
    let mut accepted = false;
    if early {
        accepted = f.core.undo(queued).unwrap();
        play(When::Undone);
    }
    rejected += f.sync().await.actions_rejected;
    told.extend(lost(&f));
    play(When::Read);
    if !early {
        accepted = f.core.undo(queued).unwrap();
        play(When::Undone);
    }
    rejected += f.flush().await.unwrap().rejected;
    told.extend(lost(&f));
    for _ in 0..3 {
        rejected += f.sync().await.actions_rejected;
        told.extend(lost(&f));
    }

    assert_nothing_queued(&f, &format!("{change:?} {event:?} {when:?}"));
    let mut wrong = Vec::new();
    let count = |name: &str| on_server(&f, name).iter().filter(|subject| *subject == "Note 1").count();
    for name in ["INBOX", "Work", "All Mail"] {
        if on_server(&f, name) != here(&f, name) {
            wrong.push(format!("{name}: {:?} here, {:?} on the server", here(&f, name), on_server(&f, name)));
        }
    }
    let is_said = !accepted || rejected > 0;
    let is_right = match (event, change) {
        (LabelEvent::AllGoes, _) => count("INBOX") + count("Work") + count("All Mail") == 0,
        // Without a name nobody can tell which copy it is.
        (LabelEvent::Nothing, LabelChange::Add) => count(label) == if named { 0 } else { 1 } && (named || is_said),
        (LabelEvent::Goes, LabelChange::Add) => count(label) == 0,
        // The label of the other client stays if it is known here that it is
        // theirs. A message has a label once: the opposite cannot tell.
        (LabelEvent::ComesAnew, LabelChange::Add) => {
            let is_known = when == When::Answered && !early && named;
            count(label) == 1 || (!is_known && accepted && count(label) == 0)
        }
        // Theirs is the last word if the opposite was sent before.
        (LabelEvent::Goes, LabelChange::Remove) if early && when == When::Read => count(label) == 0,
        (LabelEvent::Nothing | LabelEvent::Goes | LabelEvent::ComesAnew, LabelChange::Remove) => count(label) == 1,
    };
    // An undo that was given up is told if the label is not as asked by now.
    let as_asked = (count(label) == 0) == (change == LabelChange::Add);
    let is_lost = accepted && rejected > 0 && !as_asked;
    if told.len() != usize::from(is_lost) {
        wrong.push(format!("{label}: told {told:?}, lost: {is_lost}, refused: {rejected}"));
    }
    if !is_right {
        wrong.push(format!("{label}: {} copies, undo accepted: {accepted}, refused: {rejected}", count(label)));
    }
    let others = if event == LabelEvent::AllGoes { 0 } else { 1 };
    if count("All Mail") != others || (change == LabelChange::Add && count("INBOX") != others) {
        wrong.push(format!("INBOX: {}, All Mail: {}", count("INBOX"), count("All Mail")));
    }
    wrong
}

/// Every undone change of a label of a Gmail message ends as asked, whatever
/// other clients do to the label meanwhile, or says that it is too late.
#[tokio::test(flavor = "multi_thread")]
async fn undone_labels_end_as_asked() {
    let mut runs = Vec::new();
    for change in [LabelChange::Add, LabelChange::Remove] {
        for event in [LabelEvent::Nothing, LabelEvent::Goes, LabelEvent::ComesAnew, LabelEvent::AllGoes] {
            for when in [When::Answered, When::Read, When::Undone] {
                for (early, named) in [(true, true), (true, false), (false, true), (false, false)] {
                    let case = format!("{change:?} {event:?} {when:?}, early: {early}, named: {named}");
                    runs.push(tokio::spawn(async move {
                        let _turn = TURNS.acquire().await.unwrap();
                        (case, label_wrongs(change, event, when, early, named).await)
                    }));
                }
            }
        }
    }
    let mut failed = Vec::new();
    for run in runs {
        let (case, wrong) = run.await.unwrap();
        if !wrong.is_empty() {
            failed.push(format!("{case}: {wrong:?}"));
        }
    }
    assert!(failed.is_empty(), "{} are wrong\n{}", failed.len(), failed.join("\n"));
}
