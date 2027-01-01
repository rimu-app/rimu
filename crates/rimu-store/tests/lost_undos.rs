//! What is kept about an accepted undo that had to be given up, for how long,
//! and what of it is told.

use std::path::Path;

use rimu_model::ParsedMessage;
use rimu_store::{
    AccountId, ActionId, BatchId, DeletionScope, Flags, Location, LostUndo, LostUndoKind, MailboxId, MailboxRole,
    Refused, Store, SyncCursor, TextSource,
};

/// An account with message 1 in the Inbox (UID 5), read to its end like the
/// empty Archive and Trash.
struct Fixture {
    /// The store's directory.
    dir: tempfile::TempDir,
    /// The store.
    store: Store,
    /// The account.
    account: AccountId,
    /// Its mailboxes.
    inbox: MailboxId,
    archive: MailboxId,
    trash: MailboxId,
}

impl Fixture {
    /// Make the account.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        let mailbox = |name: &str, role| store.upsert_mailbox(account, name, Some(role)).unwrap();
        let inbox = mailbox("INBOX", MailboxRole::Inbox);
        let archive = mailbox("Archive", MailboxRole::Archive);
        let trash = mailbox("Trash", MailboxRole::Trash);
        let f = Self { dir, store, account, inbox, archive, trash };
        for mailbox in [inbox, archive, trash] {
            let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(100), highestmodseq: None };
            f.store.set_sync_cursor(mailbox, cursor).unwrap();
        }
        let parsed = ParsedMessage { message_id: "a@x".into(), subject: "Hello".into(), ..Default::default() };
        f.store.ingest(&at(inbox, 5), b"raw", &parsed).unwrap();
        f.read();
        f
    }

    /// Record that every mailbox was read to its end just now.
    fn read(&self) {
        let start = self.store.start_reading().unwrap();
        for mailbox in self.store.mailboxes(self.account).unwrap() {
            self.store.mailbox_was_read(mailbox.id, start, mailbox.uidvalidity).unwrap();
        }
    }

    /// Archive the message, have the server do that and undo it. Returns the
    /// opposite, which is due.
    fn undone(&self) -> ActionId {
        let archived = self.store.enqueue_move(self.inbox, 1, self.archive, 0, 0).unwrap();
        self.store.complete_copied_action(archived, 1, 8).unwrap();
        self.store.reverse_action(archived, 0).unwrap().unwrap()
    }

    /// What is told now.
    fn take(&self) -> Vec<LostUndo> {
        self.store.take_lost_undos(self.account).unwrap()
    }

    /// What is told when the message stays in Archive.
    fn lost(&self) -> LostUndo {
        LostUndo {
            message: 1,
            subject: "Hello".into(),
            kind: LostUndoKind::MoveBack,
            found_in: Some(self.archive),
            target: Some(self.inbox),
            target_name: "INBOX".into(),
        }
    }
}

/// An unread copy at a UID.
fn at(mailbox: MailboxId, uid: u32) -> Location {
    Location { mailbox, uid, flags: Flags::default(), modseq: None }
}

/// A lost undo waits in the store until it is taken, also when the app quits,
/// and is handed out once.
#[test]
fn a_lost_undo_is_told_once_also_after_a_restart() {
    let f = Fixture::new();
    f.store.reject_action(f.undone()).unwrap();
    let expected = vec![f.lost()];
    let Fixture { dir, store, account, .. } = f;
    drop(store);
    let store = Store::open(dir.path()).unwrap();
    assert_eq!(store.take_lost_undos(account).unwrap(), expected);
    drop(store);
    let store = Store::open(dir.path()).unwrap();
    assert_eq!(store.take_lost_undos(account).unwrap(), []);
}

/// What the list shows of an encrypted message from here on.
///
/// Inputs: the store, the subject and where that is from.
fn relist(store: &Store, subject: &str, source: TextSource) {
    let parsed = ParsedMessage { message_id: "a@x".into(), subject: subject.into(), ..Default::default() };
    store.relist_message(1, &parsed, source).unwrap();
}

/// The subject told is the one a list may show by then, not the one from when
/// the undo was given up. One from inside an encrypted message goes with the
/// transaction that forbids to show it, also when the message is gone.
#[test]
fn a_lost_undo_is_told_with_the_subject_a_list_may_show() {
    const SEARCH: &str = "search-encrypted-mail";
    for gone_before in [false, true] {
        for (relisted, gone_after) in [(false, false), (false, true), (true, false), (true, true)] {
            let case = format!("gone before: {gone_before}, relisted: {relisted}, gone after: {gone_after}");
            let f = Fixture::new();
            let delete = || {
                f.store.reset_mailbox(f.archive).unwrap();
                f.store.purge_orphans(f.account).unwrap();
                assert!(f.store.summaries(&[1]).unwrap().is_empty(), "{case}");
            };
            f.store.set_setting(SEARCH, "1").unwrap();
            relist(&f.store, "The secret offer", TextSource::Inside);
            f.store.reject_action(f.undone()).unwrap();
            if gone_before {
                delete();
            }
            f.store.set_setting_against_encrypted_text(SEARCH, "0").unwrap();
            if relisted && !gone_before {
                relist(&f.store, "...", TextSource::Outside);
            }
            if gone_after && !gone_before {
                delete();
            }
            // Turned on again, a note that was cleared has nothing to show.
            f.store.set_setting(SEARCH, "1").unwrap();
            f.store.set_setting_against_encrypted_text(SEARCH, "0").unwrap();
            let told: Vec<String> = f.take().into_iter().map(|lost| lost.subject).collect();
            let is_there = !gone_before && !gone_after;
            assert_eq!(told, [if relisted && is_there { "..." } else { "" }], "{case}");
        }
    }
}

/// What was never from inside an encrypted message stays when the search of
/// encrypted mail is turned off, and a message that is gone keeps the subject
/// it had as long as that is not turned off.
#[test]
fn a_lost_undo_keeps_a_subject_that_may_be_shown() {
    let f = Fixture::new();
    relist(&f.store, "Hello", TextSource::Plain);
    f.store.reject_action(f.undone()).unwrap();
    f.store.set_setting_against_encrypted_text("search-encrypted-mail", "0").unwrap();
    f.store.reset_mailbox(f.archive).unwrap();
    f.store.purge_orphans(f.account).unwrap();
    assert_eq!(f.take(), [LostUndo { found_in: None, ..f.lost() }]);
}

/// It goes with its account, and is not told for another one.
#[test]
fn a_lost_undo_belongs_to_its_account() {
    let f = Fixture::new();
    f.store.reject_action(f.undone()).unwrap();
    let other = f.store.add_account("other@example.com", "Other").unwrap();
    assert_eq!(f.store.take_lost_undos(other).unwrap(), []);
    f.store.remove_account(f.account).unwrap();
    assert_eq!(f.take(), []);
}

/// When the opposite is dropped because its mailbox was numbered anew, the
/// message has to be found again before anything is told: it may have been moved
/// back already if the opposite was on its way. Until then it is not deleted.
#[test]
fn an_undo_dropped_with_a_renumbered_mailbox_waits_for_the_next_reading() {
    for claimed in [false, true] {
        for back in [false, true] {
            let case = format!("claimed: {claimed}, back: {back}");
            let f = Fixture::new();
            let opposite = f.undone();
            if claimed {
                assert!(f.store.claim_action(opposite).unwrap());
            }
            f.store.reset_mailbox(f.archive).unwrap();
            assert_eq!(f.take(), [], "{case}: not read again yet");
            assert!(f.store.purge_orphans_so_far(f.account).unwrap().is_empty(), "{case}: still needed");
            let found = if back { f.inbox } else { f.archive };
            assert!(f.store.begin_mailbox_generation(f.archive, 2, true).unwrap(), "{case}");
            f.store.link_copy(&at(found, 9), 1).unwrap();
            f.read();
            assert_eq!(f.take(), if back { vec![] } else { vec![f.lost()] }, "{case}");
            assert_eq!(f.take(), [], "{case}: once");
        }
    }
}

/// Whatever was carried out so far is two days old by now, and the change that
/// comes next lets go of what is no longer needed of it.
///
/// Inputs: the account and a free UID in its Trash for the message to change.
fn two_days_later(f: &Fixture, uid: u32) {
    let conn = rusqlite::Connection::open(f.dir.path().join("rimu.db")).unwrap();
    conn.execute("UPDATE action SET done_at = done_at - 2 * 86400 WHERE state = 'done'", []).unwrap();
    let id = format!("{uid}@x");
    let parsed = ParsedMessage { message_id: id.clone(), subject: "Another".into(), ..Default::default() };
    let another = f.store.ingest(&at(f.trash, uid), id.as_bytes(), &parsed).unwrap().doc_id;
    let read = f.store.enqueue_set_flags(f.trash, another, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap();
    f.store.complete_action(read, None).unwrap();
}

/// What the user did since is not forgotten while the mailboxes are not read,
/// however long that takes: a move settles the undo, and one that was undone
/// does not.
#[test]
fn a_later_move_counts_however_late_the_mailboxes_are_read() {
    for undone in [false, true] {
        let f = Fixture::new();
        let other = f.store.upsert_mailbox(f.account, "Other", None).unwrap();
        let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(100), highestmodseq: None };
        f.store.set_sync_cursor(other, cursor).unwrap();
        f.undone();
        f.store.reset_mailbox(f.archive).unwrap();
        assert!(f.store.begin_mailbox_generation(f.archive, 2, true).unwrap());
        f.store.link_copy(&at(f.archive, 9), 1).unwrap();
        let moved = f.store.enqueue_move(f.archive, 1, other, 0, 0).unwrap();
        f.store.complete_copied_action(moved, 1, 20).unwrap();
        if undone {
            let back = f.store.reverse_action(moved, 0).unwrap().unwrap();
            f.store.complete_copied_action(back, 2, 10).unwrap();
        }
        assert_eq!(f.take(), [], "the Inbox was not read yet");
        two_days_later(&f, 30);
        f.read();
        let expected = if undone { vec![f.lost()] } else { vec![] };
        assert_eq!([f.take(), f.take()], [expected, vec![]], "undone: {undone}");
        two_days_later(&f, 31);
        let conn = rusqlite::Connection::open(f.dir.path().join("rimu.db")).unwrap();
        let kept: i64 =
            conn.query_row("SELECT count(*) FROM action WHERE message_id = 1", [], |row| row.get(0)).unwrap();
        assert_eq!(kept, 0, "undone: {undone}: nothing needs it now");
    }
}

/// What takes the row of an action away that the server has carried out.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Forgotten {
    /// The folder it moved the message to is renamed on the server: it is gone,
    /// and the message is in one with another name.
    Renamed,
    /// That folder is gone with the message.
    Deleted,
    /// That folder is numbered anew.
    Renumbered,
    /// Two days go by.
    Old,
    /// The message has no copy left and is purged.
    Purged,
}

impl Forgotten {
    /// Every way.
    const ALL: [Forgotten; 5] =
        [Forgotten::Renamed, Forgotten::Deleted, Forgotten::Renumbered, Forgotten::Old, Forgotten::Purged];
}

/// What became of a later move when its undo came.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Later {
    /// There was no undo.
    Stands,
    /// The server moved the message back.
    Undone,
    /// The server refused that, so the move stands, and this is told instead.
    UndoRefused,
}

/// A later move counts although nothing but the noted undo knows of it by the
/// time the Inbox is read, and one that was undone does not count.
#[test]
fn a_later_move_counts_whatever_takes_its_row_away() {
    let mut wrong = Vec::new();
    for forgotten in Forgotten::ALL {
        for later in [Later::Stands, Later::Undone, Later::UndoRefused] {
            let f = Fixture::new();
            let mailbox = |name: &str| {
                let mailbox = f.store.upsert_mailbox(f.account, name, None).unwrap();
                let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(100), highestmodseq: None };
                f.store.set_sync_cursor(mailbox, cursor).unwrap();
                mailbox
            };
            let other = mailbox("Other");
            f.undone();
            f.store.reset_mailbox(f.archive).unwrap();
            assert!(f.store.begin_mailbox_generation(f.archive, 2, true).unwrap());
            f.store.link_copy(&at(f.archive, 9), 1).unwrap();
            let moved = f.store.enqueue_move(f.archive, 1, other, 0, 0).unwrap();
            f.store.complete_copied_action(moved, 1, 20).unwrap();
            let is_undone = match later {
                Later::Stands => false,
                Later::Undone => {
                    let back = f.store.reverse_action(moved, 0).unwrap().unwrap();
                    f.store.complete_copied_action(back, 2, 10).unwrap();
                    true
                }
                Later::UndoRefused => {
                    f.store.reject_action(f.store.reverse_action(moved, 0).unwrap().unwrap()).unwrap();
                    false
                }
            };
            let at_once = f.take();
            let mut renamed = None;
            match forgotten {
                Forgotten::Renamed | Forgotten::Deleted => {
                    assert_eq!(f.store.retire_mailboxes(&[other]).unwrap(), [other]);
                    if forgotten == Forgotten::Renamed {
                        let mailbox = mailbox("Renamed");
                        if !is_undone {
                            f.store.link_copy(&at(mailbox, 20), 1).unwrap();
                        }
                        renamed = Some(mailbox);
                    }
                    assert!(!f.store.undo_actions(&[moved], 0).unwrap(), "it cannot be undone after that");
                }
                Forgotten::Renumbered => {
                    f.store.reset_mailbox(other).unwrap();
                    assert!(f.store.begin_mailbox_generation(other, 2, true).unwrap());
                }
                Forgotten::Old => two_days_later(&f, 30),
                Forgotten::Purged => {
                    for mailbox in [f.archive, other] {
                        f.store.reset_mailbox(mailbox).unwrap();
                        assert!(f.store.begin_mailbox_generation(mailbox, 3, true).unwrap());
                    }
                    let start = f.store.start_reading().unwrap();
                    for mailbox in [f.archive, other] {
                        f.store.mailbox_was_read(mailbox, start, Some(3)).unwrap();
                    }
                    assert_eq!(f.store.purge_orphans(f.account).unwrap(), [1]);
                }
            }
            f.read();
            let told: Vec<LostUndo> = at_once.into_iter().chain(f.take()).collect();
            // Where the message is now, if anywhere.
            let found_in = match forgotten {
                Forgotten::Purged => None,
                Forgotten::Renamed | Forgotten::Deleted | Forgotten::Renumbered | Forgotten::Old => Some(f.archive),
            };
            let expected = match later {
                Later::Stands => vec![],
                Later::Undone => vec![LostUndo { found_in, ..f.lost() }],
                Later::UndoRefused => vec![LostUndo {
                    found_in: Some(other),
                    target: Some(f.archive),
                    target_name: "Archive".into(),
                    ..f.lost()
                }],
            };
            if told != expected {
                wrong.push(format!("{forgotten:?}, {later:?}, Renamed is {renamed:?}: {told:?}"));
            }
        }
    }
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// What happened to the folder the message was to be moved back from, Archive,
/// before the user moved the message on.
struct Retired {
    /// What it is.
    name: &'static str,
    /// The UIDVALIDITY of Archive; every other folder has 1.
    uidvalidity: u32,
    /// The Gmail id of the message.
    gmail: Option<u64>,
    /// Whether another folder has a copy too.
    has_other_copy: bool,
    /// The folder it is found in then: one that was there before, or a new one with
    /// this UIDVALIDITY.
    found: Option<u32>,
    /// Its UID there. It was 8 in Archive.
    uid: u32,
    /// Whether moving it on from there settles the undo.
    settles: bool,
}

/// A folder that is renamed on the server is another one here. Moving the message
/// on from there counts as from the old one if it must be the same copy: it was
/// the only one, or it has the same UID and UIDVALIDITY. Else the folder may be
/// gone and the message be in the new one from elsewhere.
#[test]
fn a_move_out_of_the_renamed_source_counts_if_it_is_the_same_copy() {
    let renamed = Retired {
        name: "renamed",
        uidvalidity: 1,
        gmail: None,
        has_other_copy: false,
        found: Some(1),
        uid: 8,
        settles: true,
    };
    let cases = [
        Retired { name: "renamed, numbered anew", uidvalidity: 7, found: Some(9), uid: 1, ..renamed },
        Retired { name: "a folder that was there", found: None, settles: false, ..renamed },
        Retired { name: "two copies, one numbering", has_other_copy: true, settles: false, ..renamed },
        Retired { name: "two copies, kept", uidvalidity: 7, has_other_copy: true, found: Some(7), ..renamed },
        Retired {
            name: "two copies, another UID",
            uidvalidity: 7,
            has_other_copy: true,
            found: Some(7),
            uid: 9,
            settles: false,
            ..renamed
        },
        Retired {
            name: "two copies, another UIDVALIDITY",
            uidvalidity: 7,
            has_other_copy: true,
            found: Some(9),
            settles: false,
            ..renamed
        },
        // All Mail has it as well, so a new label says nothing.
        Retired {
            name: "Gmail, a new label",
            uidvalidity: 7,
            gmail: Some(77),
            found: Some(9),
            settles: false,
            ..renamed
        },
        Retired { name: "Gmail, renamed", uidvalidity: 7, gmail: Some(77), found: Some(7), ..renamed },
        renamed,
    ];
    /// What becomes of the move.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    enum Moved {
        /// It was carried out.
        Done,
        /// It waits.
        Queued,
        /// It was refused.
        Refused,
        /// It was carried out and undone.
        Undone,
    }
    let mut wrong = Vec::new();
    for case in &cases {
        for moved in [Moved::Done, Moved::Queued, Moved::Refused, Moved::Undone] {
            let f = Fixture::new();
            let mailbox = |name: &str, uidvalidity| {
                let mailbox = f.store.upsert_listed_mailbox(f.account, name, None, None).unwrap();
                let cursor = SyncCursor { uidvalidity: Some(uidvalidity), uidnext: Some(100), highestmodseq: None };
                f.store.set_sync_cursor(mailbox, cursor).unwrap();
                mailbox
            };
            let (other, there) = (mailbox("Other", 1), mailbox("There", 1));
            let cursor = SyncCursor { uidvalidity: Some(case.uidvalidity), uidnext: Some(100), highestmodseq: None };
            f.store.set_sync_cursor(f.archive, cursor).unwrap();
            if let Some(id) = case.gmail {
                f.store.set_gmail_id(1, id).unwrap();
            }
            if case.has_other_copy {
                f.store.link_copy(&at(mailbox("Copy", 1), 3), 1).unwrap();
            }
            f.store.reject_action(f.undone()).unwrap();
            // As the next reading finds it.
            f.store.link_copy(&at(f.archive, 8), 1).unwrap();
            assert_eq!(f.store.retire_mailboxes(&[f.archive]).unwrap(), [f.archive]);
            let found = case.found.map_or(there, |uidvalidity| mailbox("Archive Renamed", uidvalidity));
            f.store.link_copy(&at(found, case.uid), 1).unwrap();
            let action = f.store.enqueue_move(found, 1, other, 0, 0).unwrap();
            match moved {
                Moved::Done => drop(f.store.complete_copied_action(action, 1, 20).unwrap()),
                Moved::Queued => {}
                Moved::Refused => f.store.reject_action(action).unwrap(),
                Moved::Undone => {
                    f.store.complete_copied_action(action, 1, 20).unwrap();
                    let back = f.store.reverse_action(action, 0).unwrap().unwrap();
                    f.store.complete_copied_action(back, found.0 as u32, 30).unwrap();
                }
            }
            let is_told = !f.take().is_empty();
            let expected = match moved {
                Moved::Done | Moved::Queued => !case.settles,
                Moved::Refused | Moved::Undone => true,
            };
            if is_told != expected {
                wrong.push(format!("{}, {moved:?}: told is {is_told}", case.name));
            }
            if moved == Moved::Queued && case.settles {
                f.store.reject_action(action).unwrap();
                assert_eq!(f.take().len(), 1, "{}: it waited for the move", case.name);
            }
        }
    }
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// The folders after Archive, where the message had UID 8 under UIDVALIDITY 7, was
/// retired with a given-up undo to move the message back from it.
struct Renamed {
    /// The store with the message.
    f: Fixture,
    /// A folder that was there all the time.
    other: MailboxId,
}

impl Renamed {
    /// Retire Archive. Input: whether another old folder has the message too, so that
    /// only its numbers tell the copy.
    fn new(has_other_copy: bool) -> Self {
        let f = Fixture::new();
        let r = Self { other: f.store.upsert_listed_mailbox(f.account, "Other", None, None).unwrap(), f };
        r.number(r.other, 1);
        r.number(r.f.archive, 7);
        if has_other_copy {
            r.folder("Copy", 1);
        }
        r.f.store.reject_action(r.f.undone()).unwrap();
        r.f.store.link_copy(&at(r.f.archive, 8), 1).unwrap();
        r.retire(r.f.archive);
        r
    }

    /// Give a folder a UIDVALIDITY.
    fn number(&self, mailbox: MailboxId, uidvalidity: u32) {
        let cursor = SyncCursor { uidvalidity: Some(uidvalidity), uidnext: Some(100), highestmodseq: None };
        self.f.store.set_sync_cursor(mailbox, cursor).unwrap();
    }

    /// Find a new folder with this UIDVALIDITY that has the message under UID 8.
    fn folder(&self, name: &str, uidvalidity: u32) -> MailboxId {
        let mailbox = self.f.store.upsert_listed_mailbox(self.f.account, name, None, None).unwrap();
        self.number(mailbox, uidvalidity);
        self.f.store.link_copy(&at(mailbox, 8), 1).unwrap();
        mailbox
    }

    /// The folder with this name.
    fn mailbox(&self, name: &str) -> MailboxId {
        self.f.store.upsert_listed_mailbox(self.f.account, name, None, None).unwrap()
    }

    /// Send a move of the message from the new folder "Second", which may be the renamed
    /// one, to another new one that was not read yet. Returns the move and that folder.
    fn send_to(&self, name: &str) -> (ActionId, MailboxId) {
        let second = self.folder("Second", 7);
        let new = self.mailbox(name);
        self.number(new, 7);
        let action = self.f.store.enqueue_move(second, 1, new, 0, 0).unwrap();
        assert!(self.f.store.claim_action(action).unwrap());
        (action, new)
    }

    /// The move of [`Renamed::send_to`] on a server without `MOVE`: the message is copied,
    /// the original is not deleted, and the copy is found and then removed. The user moves
    /// the original on. Inputs: the folder, and what happens before and after the refusal.
    fn copy_only(&self, name: &str, before: Then, after: Then) {
        let (action, new) = self.send_to(name);
        let sent = self.f.store.due_actions(self.f.account, i64::MAX).unwrap();
        let sent = sent.iter().find(|sent| sent.id == action).unwrap();
        let note = self.f.store.note_copied_move(sent, 8, 7, new).unwrap();
        before(self);
        self.f.store.name_copied_move(note, 7, 20).unwrap();
        self.f.store.reject_sent_action(action, Refused::Later).unwrap();
        self.f.store.link_copy(&at(new, 20), 1).unwrap();
        after(self);
        let copies = self.f.store.copies_of_refused_moves(self.f.account).unwrap();
        self.f.store.copied_move_removed(&copies[0]).unwrap();
        self.move_on(self.mailbox("Second"), self.other);
    }

    /// The server does not have a folder any more.
    fn retire(&self, mailbox: MailboxId) {
        assert_eq!(self.f.store.retire_mailboxes(&[mailbox]).unwrap(), [mailbox]);
    }

    /// The user moves the message on, and the server does it.
    fn move_on(&self, from: MailboxId, to: MailboxId) {
        let action = self.f.store.enqueue_move(from, 1, to, 0, 0).unwrap();
        self.f.store.complete_copied_action(action, 1, 20).unwrap();
    }
}

/// What happens after Archive was retired.
type Then = fn(&Renamed);

/// A second folder may as well be the renamed one, or have been: moving the message
/// out of one of them leaves open whether that was the copy of the undo.
#[test]
fn a_move_does_not_count_if_another_folder_may_be_the_renamed_source() {
    // What happens, and whether it is told where the old copy is the only one, and
    // where only its numbers tell it.
    let cases: [(&str, Then, [bool; 2]); 26] = [
        (
            "two alike",
            |r| {
                r.folder("Renamed", 7);
                r.move_on(r.folder("Second", 7), r.other);
            },
            [true, true],
        ),
        (
            "the other is found after the move",
            |r| {
                r.move_on(r.folder("Second", 7), r.other);
                r.folder("Renamed", 7);
            },
            [true, true],
        ),
        (
            "and the folder it went to is gone",
            |r| {
                r.move_on(r.folder("Second", 7), r.other);
                r.retire(r.other);
                r.folder("Renamed", 7);
            },
            [true, true],
        ),
        (
            "and the folder it came from is gone",
            |r| {
                let second = r.folder("Second", 7);
                r.move_on(second, r.other);
                r.retire(second);
                r.folder("Renamed", 7);
            },
            [true, true],
        ),
        (
            "the other is gone, both were read",
            |r| {
                let (renamed, second) = (r.folder("Renamed", 7), r.folder("Second", 7));
                r.f.read();
                r.retire(renamed);
                r.move_on(second, r.other);
            },
            [true, true],
        ),
        (
            "the other is gone before the end of a reading",
            |r| {
                let (renamed, second) = (r.folder("Renamed", 7), r.folder("Second", 7));
                r.retire(renamed);
                r.move_on(second, r.other);
            },
            [true, true],
        ),
        (
            "the other is numbered anew",
            |r| {
                let (renamed, second) = (r.folder("Renamed", 7), r.folder("Second", 7));
                r.f.store.reset_mailbox(renamed).unwrap();
                assert!(r.f.store.begin_mailbox_generation(renamed, 9, true).unwrap());
                r.move_on(second, r.other);
            },
            [true, true],
        ),
        (
            "the other lost its copy",
            |r| {
                let (renamed, second) = (r.folder("Renamed", 7), r.folder("Second", 7));
                r.f.read();
                r.f.store.remove_copy(renamed, 8).unwrap();
                r.move_on(second, r.other);
            },
            [true, true],
        ),
        (
            "the other has other numbers",
            |r| {
                r.folder("Second", 9);
                r.move_on(r.folder("Renamed", 7), r.other);
            },
            [false, false],
        ),
        (
            "the one with other numbers is moved",
            |r| {
                r.folder("Renamed", 7);
                r.move_on(r.folder("Second", 9), r.other);
            },
            [true, true],
        ),
        (
            "it is moved to the other",
            |r| {
                let renamed = r.folder("Renamed", 6);
                r.move_on(r.folder("Second", 9), renamed);
            },
            [true, true],
        ),
        (
            "both are moved, numbered anew",
            |r| {
                let (renamed, second) = (r.folder("Renamed", 6), r.folder("Second", 9));
                r.move_on(renamed, r.f.trash);
                r.move_on(second, r.other);
            },
            [true, true],
        ),
        (
            "renamed twice",
            |r| {
                r.retire(r.folder("Renamed", 7));
                r.f.read();
                r.move_on(r.folder("Again", 7), r.other);
            },
            [false, false],
        ),
        (
            "it is moved to a new folder, the server names no copy",
            |r| {
                let renamed = r.folder("Renamed", 7);
                let new = r.f.store.upsert_listed_mailbox(r.f.account, "New", None, None).unwrap();
                r.number(new, 7);
                let action = r.f.store.enqueue_move(renamed, 1, new, 0, 0).unwrap();
                r.f.store.complete_action(action, None).unwrap();
                r.f.store.link_copy(&at(new, 8), 1).unwrap();
            },
            [false, false],
        ),
        (
            "it is moved to the other, which is read later",
            |r| {
                let new = r.f.store.upsert_listed_mailbox(r.f.account, "Renamed", None, None).unwrap();
                r.number(new, 7);
                let action = r.f.store.enqueue_move(r.folder("Second", 7), 1, new, 0, 0).unwrap();
                r.f.store.complete_copied_action(action, 7, 20).unwrap();
                r.f.store.link_copy(&at(new, 8), 1).unwrap();
            },
            [true, true],
        ),
        (
            "it is to be moved to the other, which is read before",
            |r| {
                let new = r.f.store.upsert_listed_mailbox(r.f.account, "Renamed", None, None).unwrap();
                r.number(new, 7);
                let action = r.f.store.enqueue_move(r.folder("Second", 7), 1, new, 0, 0).unwrap();
                r.f.store.link_copy(&at(new, 8), 1).unwrap();
                r.f.store.complete_copied_action(action, 7, 20).unwrap();
            },
            [true, true],
        ),
        (
            "it is moved to the other, which is read while that is sent",
            |r| {
                let (action, new) = r.send_to("Renamed");
                r.f.store.link_copy(&at(new, 8), 1).unwrap();
                r.f.store.complete_copied_action(action, 7, 20).unwrap();
            },
            [true, true],
        ),
        (
            "the same, and the server names no copy",
            |r| {
                let (action, new) = r.send_to("New");
                r.f.store.link_copy(&at(new, 8), 1).unwrap();
                r.f.store.complete_action(action, None).unwrap();
            },
            [false, false],
        ),
        (
            "the same, and the server names that copy",
            |r| {
                let (action, new) = r.send_to("New");
                r.f.store.link_copy(&at(new, 8), 1).unwrap();
                r.f.store.complete_copied_action(action, 7, 8).unwrap();
            },
            [false, false],
        ),
        (
            "the same, and the server refuses it",
            |r| {
                let (action, new) = r.send_to("Renamed");
                r.f.store.link_copy(&at(new, 8), 1).unwrap();
                r.f.store.reject_action(action).unwrap();
                r.move_on(r.mailbox("Second"), r.other);
            },
            [true, true],
        ),
        (
            "the same, and the server refuses it for now",
            |r| {
                let (action, new) = r.send_to("Renamed");
                r.f.store.link_copy(&at(new, 8), 1).unwrap();
                assert!(r.f.store.postpone_action(action, "busy", true, 0).unwrap());
                assert!(r.f.store.claim_action(action).unwrap());
                r.f.store.complete_action(action, None).unwrap();
            },
            [true, true],
        ),
        (
            "copied to the other, but not deleted, the other read before",
            |r| {
                let new = r.mailbox("Renamed");
                r.number(new, 7);
                r.f.store.link_copy(&at(new, 8), 1).unwrap();
                r.copy_only("Renamed", |_| {}, |_| {});
            },
            [true, true],
        ),
        (
            "the same, the other read while that is sent",
            |r| {
                r.copy_only("Renamed", |r| r.f.store.link_copy(&at(r.mailbox("Renamed"), 8), 1).unwrap(), |_| {});
            },
            [true, true],
        ),
        (
            "the same, the other read after it",
            |r| {
                r.copy_only("Renamed", |_| {}, |r| r.f.store.link_copy(&at(r.mailbox("Renamed"), 8), 1).unwrap());
            },
            [true, true],
        ),
        ("copied to a new folder, but not deleted", |r| r.copy_only("New", |_| {}, |_| {}), [false, false]),
        (
            "copied by another client later",
            |r| {
                r.move_on(r.folder("Renamed", 7), r.other);
                r.f.read();
                r.folder("New", 9);
            },
            [false, false],
        ),
    ];
    let mut wrong = Vec::new();
    for (name, then, told) in &cases {
        for has_other_copy in [false, true] {
            let r = Renamed::new(has_other_copy);
            then(&r);
            let is_told = !r.f.take().is_empty();
            if is_told != told[usize::from(has_other_copy)] {
                wrong.push(format!("{name}, another copy: {has_other_copy}: told is {is_told}"));
            }
        }
    }
    assert!(wrong.is_empty(), "{} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

/// A later action also counts when it was carried out, and its row went, before
/// the undo was given up.
#[test]
fn an_action_after_an_undo_that_still_waits_counts() {
    for forgotten in [Forgotten::Deleted, Forgotten::Old] {
        for undone in [false, true] {
            let f = Fixture::new();
            let work = f.store.upsert_mailbox(f.account, "Work", None).unwrap();
            let spam = f.store.upsert_mailbox(f.account, "Spam", Some(MailboxRole::Junk)).unwrap();
            for mailbox in [work, spam] {
                let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(100), highestmodseq: None };
                f.store.set_sync_cursor(mailbox, cursor).unwrap();
            }
            f.store.link_copy(&at(work, 3), 1).unwrap();
            f.store.set_gmail_id(1, 77).unwrap();
            let waits = f.undone();
            // On Gmail this takes the message out of all its mailboxes.
            let moved = f.store.enqueue_move(work, 1, spam, 0, 0).unwrap();
            f.store.complete_copied_action(moved, 1, 20).unwrap();
            if undone {
                let back = f.store.reverse_action(moved, 0).unwrap().unwrap();
                f.store.complete_copied_action(back, 1, 4).unwrap();
            }
            match forgotten {
                Forgotten::Deleted => assert_eq!(f.store.retire_mailboxes(&[work]).unwrap(), [work]),
                Forgotten::Old => two_days_later(&f, 30),
                Forgotten::Renamed | Forgotten::Renumbered | Forgotten::Purged => unreachable!(),
            }
            f.store.reject_action(waits).unwrap();
            let expected = if undone { vec![f.lost()] } else { vec![] };
            assert_eq!(f.take(), expected, "{forgotten:?}, undone: {undone}");
        }
    }
}

/// The message is found nowhere after that. It is lost for the undo if the
/// opposite was never sent; otherwise nobody knows what became of it.
#[test]
fn a_message_that_is_nowhere_is_told_only_when_the_undo_was_not_sent() {
    for claimed in [false, true] {
        let f = Fixture::new();
        let opposite = f.undone();
        if claimed {
            assert!(f.store.claim_action(opposite).unwrap());
        }
        f.store.reset_mailbox(f.archive).unwrap();
        assert!(f.store.begin_mailbox_generation(f.archive, 2, true).unwrap());
        f.read();
        f.store.purge_orphans(f.account).unwrap();
        let expected = if claimed { vec![] } else { vec![LostUndo { found_in: None, ..f.lost() }] };
        assert_eq!(f.take(), expected, "claimed: {claimed}");
    }
}

/// A mailbox that is gone from the server has no id to name it by any more, but
/// still a name.
#[test]
fn a_deleted_target_is_told_by_its_name() {
    let f = Fixture::new();
    let work = f.store.upsert_mailbox(f.account, "Work/Offers", None).unwrap();
    f.store.set_sync_cursor(work, SyncCursor { uidvalidity: Some(1), uidnext: Some(2), highestmodseq: None }).unwrap();
    f.store.link_copy(&at(work, 1), 1).unwrap();
    let archived = f.store.enqueue_move(work, 1, f.trash, 0, 0).unwrap();
    f.store.complete_copied_action(archived, 1, 3).unwrap();
    let opposite = f.store.reverse_action(archived, 0).unwrap().unwrap();
    f.store.reject_action(opposite).unwrap();
    assert_eq!(f.store.retire_mailboxes(&[work]).unwrap(), [work]);
    let expected = LostUndo { found_in: Some(f.trash), target: None, target_name: "Work/Offers".into(), ..f.lost() };
    assert_eq!(f.take(), [expected]);
}

/// A mailbox, by its part in a lost undo.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Place {
    /// The Trash, from which the message was to be moved back.
    Source,
    /// The Inbox it was to go back to, or the label.
    Target,
    /// Holds the message as well and has no part in the undo.
    Work,
    /// Does not hold it and has no part either.
    Later,
    /// As `Work`, but the Spam folder.
    Spam,
}

/// What the user does with the message after an undo that is lost.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Next {
    /// Mark the copy in a mailbox as read.
    Read(Place),
    /// Move it from one mailbox to another.
    Move(Place, Place),
    /// Add a label through the copy in a mailbox.
    Label(Place, Place),
    /// Take a label off.
    Unlabel(Place),
    /// Delete the copy in a mailbox for good.
    Delete(Place),
}

/// Whether the user's next action settles what the undo was about.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Settles {
    /// It does.
    Always,
    /// Only on Gmail, where it takes the message out of every other mailbox.
    OnGmail,
    /// It leaves that as it was, so the lost undo is still told.
    Never,
}

/// What may follow a lost undo of each kind. What cannot be done is not
/// listed, such as moving the message out of a mailbox that does not hold it.
const NEXT: [(LostUndoKind, &[(Next, Settles)]); 3] = {
    use Next::{Delete, Label, Move, Read, Unlabel};
    use Place::{Later, Source, Spam, Target, Work};
    use Settles::{Always, Never, OnGmail};
    [
        (
            LostUndoKind::MoveBack,
            &[
                (Read(Source), Never),
                (Read(Work), Never),
                (Move(Source, Target), Always),
                (Move(Source, Work), Always),
                (Move(Source, Later), Always),
                (Move(Source, Spam), Always),
                (Move(Work, Source), OnGmail),
                (Move(Work, Target), Always),
                (Move(Work, Later), Never),
                (Move(Work, Spam), OnGmail),
                (Label(Source, Target), Always),
                (Label(Source, Later), Never),
                (Label(Work, Target), Always),
                (Label(Work, Later), Never),
                (Unlabel(Source), Never),
                (Unlabel(Work), Never),
                (Delete(Source), Always),
                (Delete(Spam), OnGmail),
            ],
        ),
        (
            LostUndoKind::RemoveLabel,
            &[
                (Read(Target), Never),
                (Read(Work), Never),
                (Move(Target, Work), Always),
                (Move(Target, Later), Always),
                (Move(Target, Spam), Always),
                (Move(Work, Target), Always),
                (Move(Work, Later), Never),
                (Move(Work, Spam), OnGmail),
                (Label(Target, Later), Never),
                (Label(Work, Later), Never),
                (Unlabel(Target), Always),
                (Unlabel(Work), Never),
                (Delete(Spam), OnGmail),
            ],
        ),
        (
            LostUndoKind::AddLabel,
            &[
                (Read(Work), Never),
                (Move(Work, Target), Always),
                (Move(Work, Later), Never),
                (Move(Work, Spam), OnGmail),
                (Label(Work, Target), Always),
                (Label(Work, Later), Never),
                (Unlabel(Work), Never),
                (Delete(Spam), OnGmail),
            ],
        ),
    ]
};

/// What was queued for the user's next action.
#[derive(Debug, Clone, Copy)]
enum Queued {
    /// One action.
    One(ActionId),
    /// A deletion.
    Batch(BatchId),
}

/// What becomes of the user's next action.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Fate {
    /// The server carries it out.
    Done,
    /// The server refuses it.
    Refused,
    /// The user undoes it before it is sent.
    UndoneInTime,
    /// The user undoes it while it is sent.
    UndoneWhileSent,
    /// The user undoes it once it was carried out.
    UndoneLater,
}

impl Fate {
    /// Every fate.
    const ALL: [Fate; 5] = [Fate::Done, Fate::Refused, Fate::UndoneInTime, Fate::UndoneWhileSent, Fate::UndoneLater];
}

/// An undo of one kind that is lost and not told yet.
struct Lost {
    /// The account, whose Work and Spam hold the message.
    f: Fixture,
    /// What the undo was to do.
    kind: LostUndoKind,
    /// The mailboxes that `Fixture` does not have.
    travel: MailboxId,
    work: MailboxId,
    later: MailboxId,
    spam: MailboxId,
}

impl Lost {
    /// Do something, have the server do it, undo it, and have that refused.
    ///
    /// Inputs: what the undo was to do and whether the account is on Gmail.
    fn new(kind: LostUndoKind, gmail: bool) -> Self {
        let f = Fixture::new();
        let mailbox = |name: &str, role, holds: bool| {
            let mailbox = f.store.upsert_mailbox(f.account, name, role).unwrap();
            let cursor = SyncCursor { uidvalidity: Some(1), uidnext: Some(100), highestmodseq: None };
            f.store.set_sync_cursor(mailbox, cursor).unwrap();
            if holds {
                f.store.link_copy(&at(mailbox, 3), 1).unwrap();
            }
            mailbox
        };
        let travel = mailbox("Travel", None, kind == LostUndoKind::AddLabel);
        let work = mailbox("Work", None, true);
        let later = mailbox("Later", None, false);
        let spam = mailbox("Spam", Some(MailboxRole::Junk), true);
        if gmail {
            f.store.set_gmail_id(1, 77).unwrap();
        }
        f.read();
        let undone = match kind {
            LostUndoKind::MoveBack => f.store.enqueue_move(f.inbox, 1, f.trash, 0, 0).unwrap(),
            LostUndoKind::RemoveLabel => f.store.enqueue_add_label(work, 1, travel, 0, 0).unwrap().unwrap(),
            LostUndoKind::AddLabel => f.store.enqueue_remove_label(travel, 1, 0, 0).unwrap(),
        };
        match kind {
            LostUndoKind::MoveBack | LostUndoKind::RemoveLabel => {
                f.store.complete_copied_action(undone, 1, 8).unwrap();
            }
            LostUndoKind::AddLabel => f.store.complete_action(undone, None).unwrap(),
        }
        f.store.reject_action(f.store.reverse_action(undone, 0).unwrap().unwrap()).unwrap();
        Self { f, kind, travel, work, later, spam }
    }

    /// The same once more, in a store of its own. Copying the files is much
    /// faster than making them; nothing writes to the store meanwhile.
    fn copy(&self) -> Self {
        let dir = tempfile::tempdir().unwrap();
        copy_files(self.f.dir.path(), dir.path());
        let store = Store::open(dir.path()).unwrap();
        Self { f: Fixture { dir, store, ..self.f }, ..*self }
    }

    /// The mailbox with a part in the undo.
    fn id(&self, place: Place) -> MailboxId {
        match (place, self.kind) {
            (Place::Source, _) => self.f.trash,
            (Place::Target, LostUndoKind::MoveBack) => self.f.inbox,
            (Place::Target, LostUndoKind::RemoveLabel | LostUndoKind::AddLabel) => self.travel,
            (Place::Work, _) => self.work,
            (Place::Later, _) => self.later,
            (Place::Spam, _) => self.spam,
        }
    }

    /// Do what the user does next.
    fn queue(&self, next: Next) -> Queued {
        let store = &self.f.store;
        Queued::One(match next {
            Next::Read(place) => {
                store.enqueue_set_flags(self.id(place), 1, Flags::SEEN, Flags::default(), 0, 0).unwrap().unwrap()
            }
            Next::Move(from, to) => store.enqueue_move(self.id(from), 1, self.id(to), 0, 0).unwrap(),
            Next::Label(through, label) => {
                store.enqueue_add_label(self.id(through), 1, self.id(label), 0, 0).unwrap().unwrap()
            }
            Next::Unlabel(label) => store.enqueue_remove_label(self.id(label), 1, 0, 0).unwrap(),
            Next::Delete(place) => {
                let plan = store.deletion_plan(DeletionScope::Messages(&[(self.id(place), 1)])).unwrap();
                let queued = store.enqueue_deletion(&plan.parts, 0, 0).unwrap();
                assert_eq!(queued.messages, 1);
                return Queued::Batch(queued.batch.unwrap());
            }
        })
    }

    /// The server's answer to that action, claimed or not: done, and the copy
    /// it made is named.
    fn complete(&self, next: Next, queued: Queued) {
        match (queued, next) {
            (Queued::One(action), Next::Move(..) | Next::Label(..)) => {
                self.f.store.complete_copied_action(action, 1, 20).unwrap();
            }
            (Queued::One(action), Next::Read(_) | Next::Unlabel(_) | Next::Delete(_)) => {
                self.f.store.complete_action(action, None).unwrap();
            }
            (Queued::Batch(_), _) => assert_eq!(self.f.store.complete_batch(&self.due()).unwrap(), 1),
        }
    }

    /// The actions that wait to be sent.
    fn due(&self) -> Vec<ActionId> {
        self.f.store.due_actions(self.f.account, 0).unwrap().iter().map(|action| action.id).collect()
    }

    /// Bring the user's next action to its end. Returns whether it stands.
    fn end(&self, next: Next, queued: Queued, fate: Fate) -> bool {
        let store = &self.f.store;
        let undo = || match queued {
            Queued::One(action) => store.undo_actions(&[action], 0).unwrap(),
            Queued::Batch(batch) => store.undo_batch(batch, 0).unwrap().undone == 1,
        };
        match fate {
            Fate::Done => {
                self.complete(next, queued);
                true
            }
            Fate::Refused => {
                match queued {
                    Queued::One(action) => store.reject_action(action).unwrap(),
                    Queued::Batch(_) => assert_eq!(store.reject_batch(&self.due(), "no").unwrap(), 1),
                }
                false
            }
            Fate::UndoneInTime => {
                assert!(undo());
                false
            }
            Fate::UndoneWhileSent => {
                match queued {
                    Queued::One(action) => assert!(store.claim_action(action).unwrap()),
                    Queued::Batch(_) => assert_eq!(store.claim_batch(&self.due()).unwrap().len(), 1),
                }
                let undone = undo();
                // A deletion that is being sent cannot be undone.
                assert_eq!(undone, !matches!(next, Next::Delete(_)));
                if !undone {
                    self.complete(next, queued);
                }
                !undone
            }
            Fate::UndoneLater => {
                self.complete(next, queued);
                let undone = undo();
                assert_eq!(undone, !matches!(next, Next::Delete(_)));
                !undone
            }
        }
    }

    /// What is told of the undo.
    ///
    /// Input: what the user did since that stands.
    fn told(&self, next: Option<Next>) -> Vec<LostUndo> {
        let (found_in, target_name) = match (self.kind, next) {
            // Work is the next best to say where the message is.
            (LostUndoKind::MoveBack, Some(Next::Unlabel(Place::Source))) => (Some(self.work), "INBOX"),
            (LostUndoKind::MoveBack, _) => (Some(self.f.trash), "INBOX"),
            (LostUndoKind::RemoveLabel | LostUndoKind::AddLabel, _) => (None, "Travel"),
        };
        let (subject, target) = ("Hello".into(), Some(self.id(Place::Target)));
        vec![LostUndo { message: 1, subject, kind: self.kind, found_in, target, target_name: target_name.into() }]
    }
}

/// Copy the files of a directory and of those in it into another one.
fn copy_files(from: &Path, to: &Path) {
    for entry in std::fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let to = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            std::fs::create_dir_all(&to).unwrap();
            copy_files(&entry.path(), &to);
        } else {
            std::fs::copy(entry.path(), to).unwrap();
        }
    }
}

/// Try one of the user's next actions with every fate.
///
/// Inputs: the lost undo, which is copied for each, the action and whether it
/// settles what the undo was about. Returns the cases in which something else
/// is told than expected.
fn wrongly_told(lost: &Lost, next: Next, settled: bool) -> Vec<String> {
    let mut wrong = Vec::new();
    for fate in Fate::ALL {
        let lost = lost.copy();
        let queued = lost.queue(next);
        let while_queued = lost.f.take();
        let stands = lost.end(next, queued, fate);
        let told = [while_queued, lost.f.take(), lost.f.take()];
        let expected = match (settled, stands) {
            (false, _) => [lost.told(Some(next)), vec![], vec![]],
            (true, true) => [vec![], vec![], vec![]],
            (true, false) => [vec![], lost.told(None), vec![]],
        };
        if told != expected {
            wrong.push(format!("{next:?}, {fate:?}: {told:?}"));
        }
    }
    wrong
}

/// A lost undo is not told when the user has settled since where the message
/// belongs: moved it away from where the undo left it or deleted it there, put
/// it into the target or took it out, or took it out of every mailbox. Anything
/// else they do with the message leaves the undo undone, so it is told, once.
/// An action that may still be refused or undone is waited for, and counts
/// only if it stands.
#[test]
fn only_a_later_action_that_settles_the_place_makes_a_lost_undo_pointless() {
    assert_eq!(NEXT.map(|(kind, _)| kind), LostUndoKind::ALL);
    for (kind, following) in NEXT {
        for gmail in [false, true] {
            let lost = Lost::new(kind, gmail);
            let mut wrong = Vec::new();
            for (next, settles) in following.iter().copied() {
                let settled = match settles {
                    Settles::Always => true,
                    Settles::OnGmail => gmail,
                    Settles::Never => false,
                };
                wrong.extend(wrongly_told(&lost, next, settled));
            }
            assert!(wrong.is_empty(), "{kind:?}, Gmail: {gmail}: {} are wrong\n{}", wrong.len(), wrong.join("\n"));
        }
    }
}

/// When the undo of the later action is lost as well, that action stands after
/// all: only the second undo is told.
#[test]
fn a_later_action_whose_own_undo_is_lost_makes_the_first_one_pointless() {
    let lost = Lost::new(LostUndoKind::MoveBack, false);
    let Queued::One(moved) = lost.queue(Next::Move(Place::Source, Place::Later)) else { unreachable!() };
    assert!(lost.f.store.claim_action(moved).unwrap());
    assert!(lost.f.store.undo_action(moved).unwrap());
    lost.f.store.complete_action(moved, None).unwrap();
    assert_eq!(lost.f.store.settle_undone_actions(lost.f.account).unwrap().given_up, 1);
    lost.f.store.link_copy(&at(lost.later, 20), 1).unwrap();
    lost.f.read();
    let second = LostUndo {
        found_in: Some(lost.later),
        target: Some(lost.f.trash),
        target_name: "Trash".into(),
        ..lost.f.lost()
    };
    assert_eq!([lost.f.take(), lost.f.take()], [vec![second], vec![]]);
}

/// A refusal after an attempt without an answer leaves open whether the undo
/// was done, a refusal of the only attempt does not.
#[test]
fn a_refused_undo_that_may_have_been_done_waits_for_a_reading() {
    for attempts in [1, 2] {
        let f = Fixture::new();
        let opposite = f.undone();
        for _ in 0..attempts {
            assert!(f.store.claim_action(opposite).unwrap());
        }
        f.store.reject_sent_action(opposite, Refused::First).unwrap();
        let at_once = f.take();
        f.read();
        let (first, later) = if attempts == 1 { (vec![f.lost()], vec![]) } else { (vec![], vec![f.lost()]) };
        assert_eq!((at_once, f.take()), (first, later), "attempts: {attempts}");
    }
}
