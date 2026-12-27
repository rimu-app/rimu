//! Every way a move can stop, crossed with everything that may happen around
//! it: an undo, a second copy of the message, a sync at the same time, a
//! server that can do something else by the next attempt, a flag change.
//!
//! There are too many combinations to give an outcome to each. Instead the
//! end is compared with what the user asked for, and [`excuse`] names the
//! combinations that end differently on purpose.

use super::*;

/// What a server can do.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Can {
    /// `MOVE` and UIDPLUS.
    Move,
    /// UIDPLUS, so a move is COPY, STORE and `UID EXPUNGE`.
    Uidplus,
    /// Neither: a move is COPY and STORE.
    Neither,
}

/// A command and what goes wrong with it; `None` for nothing.
type Stop = Option<(&'static str, FaultKind)>;

/// The second copy of the message in Archive, which another client makes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Other {
    /// There is none.
    None,
    /// It was there and known here before the move.
    Known,
    /// It was there and not known here yet.
    Unknown,
    /// It came right after the first attempt.
    Later,
}

/// Which attempt a sync runs beside, and the mailbox it opens meanwhile.
type Overlap = Option<(Attempt, &'static str)>;

/// One of the two attempts at sending the move.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Attempt {
    /// The first, with the fault.
    First,
    /// The one after it.
    Second,
}

/// When the move is undone.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Undo {
    /// Not at all.
    Never,
    /// While the server is busy with the command that goes wrong, or with the
    /// first one.
    Meanwhile,
    /// After the first attempt.
    After,
    /// After the first attempt and a sync, which may have sent it again.
    AfterSync,
}

/// A change of the message's flags beside the move.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Marks {
    /// None.
    None,
    /// Read and no longer starred, queued before the move.
    Before,
    /// The same, and the server refuses its second half.
    RefusedBefore,
    /// Read, after the first attempt, wherever the message is listed then.
    After,
}

/// One combination.
#[derive(Debug, Clone, Copy)]
struct Case {
    /// What the server can do at first.
    can: Can,
    /// Where the first attempt stops.
    stop: Stop,
    /// Whether the server names copies at first (`COPYUID`).
    named: bool,
    /// When the move is undone.
    undo: Undo,
    /// Whether the next attempt is refused the Inbox.
    refused: bool,
    /// The second copy.
    other: Other,
    /// The sync at the same time.
    overlap: Overlap,
    /// What the server can do from the second attempt on, and whether it
    /// names copies then.
    then: (Can, bool),
    /// The flag change.
    marks: Marks,
}

/// All combinations, in a fixed order.
fn cases() -> Vec<Case> {
    use FaultKind::{NoAnswer, NotArrived, Refused};
    let mut stops: Vec<(Can, Stop)> = Vec::new();
    for (can, commands) in [
        (Can::Move, &["UID MOVE"][..]),
        (Can::Uidplus, &["UID COPY", "UID STORE", "UID EXPUNGE"]),
        (Can::Neither, &["UID COPY", "UID STORE"]),
    ] {
        stops.push((can, None));
        for command in commands {
            stops.extend([NotArrived, NoAnswer, Refused].map(|kind| (can, Some((*command, kind)))));
        }
    }
    let mut all = Vec::new();
    for (can, stop) in stops {
        for named in [true, false] {
            for undo in [Undo::Never, Undo::Meanwhile, Undo::After, Undo::AfterSync] {
                for refused in [false, true] {
                    for other in [Other::None, Other::Known, Other::Unknown, Other::Later] {
                        for overlap in [
                            None,
                            Some((Attempt::First, "INBOX")),
                            Some((Attempt::First, "Archive")),
                            Some((Attempt::Second, "INBOX")),
                            Some((Attempt::Second, "Archive")),
                        ] {
                            for next in [Can::Move, Can::Uidplus, Can::Neither] {
                                for names in [true, false] {
                                    for marks in [Marks::None, Marks::Before, Marks::RefusedBefore, Marks::After] {
                                        let then = (next, names);
                                        all.push(Case { can, stop, named, undo, refused, other, overlap, then, marks });
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    // Without UIDPLUS no copy has a name.
    all.retain(|case| !(case.named && case.can == Can::Neither) && case.then != (Can::Neither, true));
    all
}

/// How a combination ended.
#[derive(Debug, Clone, PartialEq, Eq)]
struct End {
    /// The flags of the user's own copies in the Inbox and in Archive.
    own: [Vec<String>; 2],
    /// The flags of the other client's copy.
    other: Vec<String>,
    /// Whether the undo was accepted.
    undone: bool,
    /// Whether the later flag change was accepted.
    marked: bool,
    /// How many actions were reported as refused or given up.
    rejected: usize,
    /// How many copies were reported as left.
    told: usize,
    /// The undos reported as lost.
    lost: Vec<LostUndo>,
}

/// The flags of a message on the server without its deletion mark, sorted.
fn plain_flags(flags: &str) -> Vec<&str> {
    let mut flags: Vec<&str> = flags.split_whitespace().filter(|flag| *flag != "\\Deleted").collect();
    flags.sort_unstable();
    flags
}

/// The copies of message 1 in a mailbox of the server by UID, with flags,
/// without those marked deleted.
fn copies(f: &Fixture, name: &str) -> Vec<(u32, String)> {
    f.on_server(name, |m| {
        let first = |message: &FakeMessage| String::from_utf8_lossy(&message.raw).contains("Subject: Note 1\r\n");
        let there = m.messages.iter().filter(|(_, m)| first(m) && !m.flags.contains("\\Deleted"));
        there.map(|(uid, message)| (*uid, plain_flags(&message.flags).join(" "))).collect()
    })
}

/// Check that a mailbox lists here what the server has.
fn assert_same(f: &Fixture, name: &str, case: &str) {
    let mut there: Vec<(u32, String)> = f.on_server(name, |m| {
        let kept = m.messages.iter().filter(|(_, m)| !m.flags.contains("\\Deleted"));
        kept.map(|(uid, message)| (*uid, plain_flags(&message.flags).join(" "))).collect()
    });
    let words = [(Flags::ANSWERED, "\\Answered"), (Flags::FLAGGED, "\\Flagged"), (Flags::SEEN, "\\Seen")];
    let listed = f.core.store().mailbox_copies(f.id(name)).unwrap().into_iter().map(|(uid, flags)| {
        let set: Vec<&str> = words.iter().filter(|(flag, _)| flags.contains(*flag)).map(|(_, word)| *word).collect();
        (uid, set.join(" "))
    });
    let mut listed: Vec<(u32, String)> = listed.collect();
    there.sort();
    listed.sort();
    assert_eq!(listed, there, "{case}: {name} here and on the server");
}

/// Run one combination to its end.
///
/// Checks on the way what always holds: nothing stays queued, both sides
/// agree on every copy and its flags, and the other client's copy is as it
/// was. Returns how it ended.
async fn run(case: Case) -> End {
    let text = format!("{case:?}");
    // Message 7 keeps the server from giving message 1 its old UID again.
    let f = Fixture::new(vec![
        ("INBOX", mailbox("", [(1, message(1, "\\Flagged")), (7, message(7, ""))])),
        ("Archive", mailbox("\\Archive", [(2, message(2, ""))])),
    ])
    .await;
    let inbox = f.id("INBOX");
    let note = doc(&f, inbox, "Note 1");
    let add_other = || {
        f.on_server("Archive", |m| {
            let uid = m.messages.keys().max().unwrap() + 1;
            m.messages.insert(uid, message(1, "\\Answered"));
        });
    };
    if case.other == Other::Known {
        add_other();
        f.sync().await;
    }
    let set_up = |can: Can, named: bool| {
        f.on_server("INBOX", |m| {
            (m.no_move, m.no_uidplus, m.no_copyuid) = (can != Can::Move, can == Can::Neither, !named);
        });
    };
    set_up(case.can, case.named);
    let mut end = End {
        own: [Vec::new(), Vec::new()],
        other: Vec::new(),
        undone: false,
        marked: false,
        rejected: 0,
        told: 0,
        lost: Vec::new(),
    };

    // The first attempt.
    let mut archived = None;
    let (mut undone, mut rejected) = (false, 0);
    let first = async {
        if matches!(case.marks, Marks::Before | Marks::RefusedBefore) {
            f.core.set_flags(inbox, note, Flags::SEEN, Flags::FLAGGED, Duration::ZERO).unwrap().unwrap();
            // Sent before the move, so that a fault meant for that hits it.
            if case.marks == Marks::RefusedBefore {
                f.on_server("INBOX", |m| m.refuse_for = Some("-FLAGS.SILENT (\\Flagged)"));
            }
        }
        if case.other == Other::Unknown {
            add_other();
        }
        let action = archive(&f);
        archived = Some(action);
        let pause = (case.undo == Undo::Meanwhile).then(|| Arc::new(Barrier::new(2)));
        f.on_server("INBOX", |m| match case.stop {
            Some((command, kind)) => {
                // Not the one that changes the flags before it.
                let command = if command == "UID STORE" { "UID STORE 1 +FLAGS.SILENT (\\DELETED)" } else { command };
                m.fault = Some(Fault { command, kind, pause: pause.clone() });
            }
            None => m.change_pause = pause.clone(),
        });
        let meanwhile = async {
            if let Some(pause) = pause {
                pause.wait().await;
                f.on_server("INBOX", |m| m.change_pause = None);
                undone = f.core.undo(action).unwrap();
                pause.wait().await;
            }
        };
        let (flushed, ()) = tokio::join!(f.flush(), meanwhile);
        rejected += flushed.map_or(0, |report| report.rejected);
        f.on_server("INBOX", |m| m.refuse_for = None);
    };
    match case.overlap {
        Some((Attempt::First, name)) => {
            let report = sync_and_meanwhile(&f, name, first).await;
            end.rejected += report.actions_rejected;
            end.told += report.copies_left.len();
        }
        Some((Attempt::Second, _)) | None => first.await,
    }
    end.lost.extend(lost(&f));
    let archived = archived.unwrap();
    if case.other == Other::Later {
        add_other();
    }

    // What the user does then, and the second attempt.
    let (can, named) = case.then;
    set_up(can, named);
    if case.undo == Undo::AfterSync {
        let report = f.sync().await;
        end.rejected += report.actions_rejected;
        end.told += report.copies_left.len();
        end.lost.extend(lost(&f));
    }
    if case.marks == Marks::After {
        for name in ["INBOX", "Archive"] {
            let mailbox = f.id(name);
            if here(&f, name).contains(&"Note 1".to_string()) {
                let set = f.core.set_flags(mailbox, note, Flags::SEEN, Flags::default(), Duration::ZERO);
                end.marked |= set.is_ok_and(|action| action.is_some());
            }
        }
    }
    if matches!(case.undo, Undo::After | Undo::AfterSync) {
        undone = f.core.undo(archived).unwrap();
    }
    f.on_server("INBOX", |m| m.refuse_next_select = case.refused);
    let second = async {
        rejected += f.flush().await.unwrap().rejected;
    };
    match case.overlap {
        Some((Attempt::Second, name)) => {
            let report = sync_and_meanwhile(&f, name, second).await;
            end.rejected += report.actions_rejected;
            end.told += report.copies_left.len();
        }
        Some((Attempt::First, _)) | None => second.await,
    }
    end.lost.extend(lost(&f));
    f.on_server("INBOX", |m| m.refuse_next_select = false);
    for _ in 0..3 {
        let report = f.sync().await;
        end.rejected += report.actions_rejected;
        end.told += report.copies_left.len();
        end.lost.extend(lost(&f));
    }
    end.rejected += rejected;
    end.undone = undone;

    assert_nothing_queued(&f, &text);
    assert_same(&f, "INBOX", &text);
    assert_same(&f, "Archive", &text);
    let is_other = |flags: &str| flags.contains("\\Answered");
    let others = |name: &str| -> Vec<String> {
        copies(&f, name).into_iter().map(|(_, flags)| flags).filter(|flags| is_other(flags)).collect()
    };
    end.other = others("Archive");
    let expected = usize::from(case.other != Other::None);
    assert_eq!((others("INBOX").len(), end.other.len()), (0, expected), "{text}: another client's copy");
    end.own = ["INBOX", "Archive"]
        .map(|name| copies(&f, name).into_iter().map(|(_, flags)| flags).filter(|flags| !is_other(flags)).collect());
    assert!(!end.own.concat().is_empty(), "{text}: the message is lost");
    // An accepted undo is told once if the message is not back, else never.
    let expected = (end.undone && end.own[0].is_empty()).then(|| LostUndo {
        message: note,
        subject: "Note 1".into(),
        kind: LostUndoKind::MoveBack,
        found_in: Some(f.id("Archive")),
        target: Some(inbox),
        target_name: "INBOX".into(),
    });
    assert_eq!(end.lost, Vec::from_iter(expected), "{text}: lost undos");
    end
}

/// Run many combinations, a few at a time. Returns each with its end.
async fn run_all(cases: Vec<Case>) -> Vec<(Case, End)> {
    let runs: Vec<_> = cases
        .into_iter()
        .map(|case| {
            tokio::spawn(async move {
                let _turn = TURNS.acquire().await.unwrap();
                (case, run(case).await)
            })
        })
        .collect();
    let mut ends = Vec::new();
    for run in runs {
        ends.push(run.await.unwrap());
    }
    ends
}

impl Case {
    /// Whether the server never named the copy that the move ended with.
    fn is_nameless(&self) -> bool {
        match self.stop {
            None | Some((_, FaultKind::Refused)) => !self.named,
            Some(("UID MOVE", FaultKind::NoAnswer)) => true,
            // The next attempt makes the copy.
            Some(("UID MOVE" | "UID COPY", FaultKind::NotArrived)) | Some(("UID COPY", FaultKind::NoAnswer)) => {
                !self.then.1
            }
            // It goes on from the first one's, or makes another one.
            Some((_, FaultKind::NotArrived | FaultKind::NoAnswer)) => !self.named,
        }
    }

    /// Whether the move may leave a second copy of its own: the server took a
    /// COPY and gave it no name, or nobody heard it, and had the original
    /// unmarked after that.
    fn may_copy_twice(&self) -> bool {
        match self.stop {
            Some(("UID COPY", FaultKind::NoAnswer)) => true,
            Some(("UID STORE", FaultKind::NotArrived | FaultKind::Refused)) => !self.named,
            None | Some(_) => false,
        }
    }

    /// Whether the server refused the move with the original in place.
    fn is_refused(&self) -> bool {
        let at_once = matches!(self.stop, Some(("UID MOVE" | "UID COPY" | "UID STORE", FaultKind::Refused)));
        at_once || (self.refused && self.stop.is_some())
    }
}

/// Why a combination may end differently from what the user asked for.
///
/// Inputs: the combination and how it ended. Returns `Ok` with the reason, or
/// with an empty text when it ended as asked, and what is wrong otherwise.
/// Each reason comes with something that tells the user: a refused action, a
/// copy reported as left, or an undo that says it is too late.
fn excuse(case: &Case, end: &End) -> Result<&'static str, &'static str> {
    let places = (end.own[0].len(), end.own[1].len());
    let has_two = places.0 + places.1 == 2;
    let asked = case.undo != Undo::Never;
    // One that another client may have made meanwhile can be the move's.
    let hides = matches!(case.other, Other::Unknown | Other::Later);
    if has_two && end.told != 1 {
        return Err("a copy is left and not told once");
    }
    if !has_two && end.told > usize::from(hides) {
        return Err("a copy is told that is not there");
    }
    if has_two && !case.may_copy_twice() {
        return Err("a second copy was made for nothing");
    }
    match (places, asked, end.undone) {
        ((1, 0), true, true) | ((0, 1), false, _) => Ok(""),
        ((1, 0), _, false) if case.is_refused() && end.rejected > 0 => Ok("refused: it stays where it was"),
        ((0, 1), true, false) if case.is_nameless() => Ok("too late: no name"),
        ((0, 1), true, true) if case.is_nameless() && end.rejected > 0 => Ok("given up: no name"),
        ((0, 2), false, _) => Ok("moved, with a copy too many"),
        ((0, 2), true, false) if case.is_nameless() => Ok("too late: two copies without a name"),
        ((0, 2), true, true) if case.is_nameless() && end.rejected > 0 => Ok("given up: two copies without a name"),
        ((1, 1), true, true) => Ok("undone, with a copy too many"),
        ((1, 1), _, false) if case.is_refused() && end.rejected > 0 => Ok("refused, with a copy too many"),
        _ => Err("not as asked, and for no known reason"),
    }
}

/// Check the flags at the end.
///
/// Inputs: as [`excuse`]. Returns what is wrong, if anything.
fn wrong_flags(case: &Case, end: &End) -> Option<&'static str> {
    let expected = match case.marks {
        Marks::None | Marks::RefusedBefore | Marks::After => "\\Flagged",
        Marks::Before => "\\Seen",
    };
    let read = |flags: &String| case.marks == Marks::After && end.marked && flags.contains("\\Seen");
    let own = end.own.concat();
    if own.iter().any(|flags| flags != expected && !(read(flags) && flags == "\\Flagged \\Seen")) {
        return Some("other flags than before and than asked");
    }
    if end.other.iter().any(|flags| flags != "\\Answered" && !read(flags)) {
        return Some("another client's copy was changed");
    }
    // Of two copies in a mailbox the newest is the one that is listed.
    if end.marked && !(case.refused && end.rejected > 0) && !own.iter().chain(&end.other).any(read) {
        return Some("a flag change is gone");
    }
    None
}

/// Run some of the combinations and compare each end with what was asked.
///
/// Input: how many, spread evenly over all of them, and where to start.
/// Prints how often each reason of [`excuse`] was met, and fails with the
/// combinations that have none.
async fn check(count: usize, start: usize) {
    let all = cases();
    // A prime that divides no dimension, so that every step changes all.
    const STEP: usize = 48_611;
    let picked = (0..count).map(|at| all[(start + at * STEP) % all.len()]).collect();
    let mut met = std::collections::BTreeMap::new();
    let mut wrong = Vec::new();
    for (case, end) in run_all(picked).await {
        match excuse(&case, &end) {
            Ok(reason) => *met.entry(reason).or_insert(0) += 1,
            Err(problem) => wrong.push(format!("{problem}: {case:?} => {end:?}")),
        }
        wrong.extend(wrong_flags(&case, &end).map(|problem| format!("{problem}: {case:?} => {end:?}")));
    }
    println!("{met:#?}");
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// A sample of the combinations ends as the user asked, or differently for a
/// reason that they are told about.
#[tokio::test(flavor = "multi_thread")]
async fn moves_end_as_asked_or_say_why_not() {
    check(120, 0).await;
}

/// The same with many more, which takes some minutes. `MOVE_CASES` says how
/// many, `MOVE_START` which come first.
#[tokio::test(flavor = "multi_thread")]
#[ignore = "takes minutes"]
async fn many_moves_end_as_asked_or_say_why_not() {
    let number = |name: &str, usual| std::env::var(name).ok().and_then(|text| text.parse().ok()).unwrap_or(usual);
    check(number("MOVE_CASES", 4_000), number("MOVE_START", 1)).await;
}
