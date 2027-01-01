//! Tests of what a recovery makes of drafts and unsent messages: which of
//! them there are, and which file belongs to which.

use super::fixture::NOW;
use super::omissions::{LostFile, LostFiles, LostParts};
use super::recovery::tests::{places, spoil_middle, spoil_tables};
use super::recovery::{recover, RecoveryPlaces, RecoveryReport};
use crate::{
    AccountId, AttachedFile, DraftAttachment, DraftContent, DraftId, NewOutgoing, OutboxId, Store, NO_ACCOUNT,
};

/// What a recovery is to put back.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    /// A draft of an account.
    Saved,
    /// A draft without an account.
    Left,
    /// A message in the outbox, whose file is a picture it has smaller.
    Outgoing,
}

impl Kind {
    /// The table of its rows and that of its files.
    fn tables(self) -> [&'static str; 2] {
        match self {
            Kind::Saved => ["draft", "draft_attachment"],
            Kind::Left => ["left_draft", "left_draft_attachment"],
            Kind::Outgoing => ["outbox", "outbox_file"],
        }
    }
}

/// One of them, with its row id.
#[derive(Debug, Clone, Copy)]
enum Entry {
    /// A draft, in an account or without one.
    Draft(DraftId),
    /// A message in the outbox.
    Outgoing(OutboxId),
}

/// A file: its name, its bytes and its content id.
type File = (&'static str, &'static str, Option<&'static str>);

/// What is compared of an entry: its text (of a message, whom it is for) and
/// its files in order, each as name, bytes and content id.
type Seen = (String, Vec<(String, String, Option<String>)>);

/// A store with two accounts, `me@example.com` and `me@work.example`.
pub(super) fn store_of(places: &RecoveryPlaces) -> (Store, [AccountId; 2]) {
    let store = Store::open(&places.store).unwrap();
    let accounts = ["me@example.com", "me@work.example"].map(|email| store.add_account(email, "Me").unwrap());
    (store, accounts)
}

/// Write an entry.
///
/// Inputs: the store, what it is, its account, the entry it replaces (a
/// draft only), its text or whom it is for, its files and the time. Two with the same
/// text are equal but for their files; every message is the same.
fn write(
    store: &Store,
    (kind, account): (Kind, AccountId),
    old: Option<DraftId>,
    text: &str,
    files: &[File],
    now: i64,
) -> Entry {
    let content = DraftContent {
        account: if kind == Kind::Left { NO_ACCOUNT } else { account },
        from: None,
        to: vec!["friend@example.org".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Plans".into(),
        markdown: text.into(),
        in_reply_to: None,
        quoted: None,
        attachments: files
            .iter()
            .map(|(filename, data, cid)| DraftAttachment {
                filename: filename.to_string(),
                mime: "text/plain".into(),
                data: data.as_bytes().to_vec(),
                inline_cid: cid.map(String::from),
                ..DraftAttachment::default()
            })
            .collect(),
        adds_signature: None,
        encrypt: true,
        may_hold_original: false,
    };
    match kind {
        Kind::Saved => Entry::Draft(store.save_draft(old, &content, now).unwrap()),
        Kind::Left => Entry::Draft(store.keep_left_draft(old, &content, None, now).unwrap()),
        Kind::Outgoing => {
            let files: Vec<AttachedFile> = files
                .iter()
                .zip(0..)
                .map(|((filename, data, cid), place)| AttachedFile {
                    inline_cid: cid.map(String::from),
                    place,
                    filename: filename.to_string(),
                    mime: "image/png".into(),
                    reduce_file_size: true,
                    data: Some(data.as_bytes().to_vec()),
                })
                .collect();
            let message = NewOutgoing {
                account,
                raw: b"Message-ID: <plans@x.example>\r\nSubject: Plans\r\n\r\nPlans\r\n",
                mail_from: "me@example.com",
                rcpt_to: &[format!("{text}@example.org")],
                subject: "Plans",
                thread_anchor: None,
                preview: "",
                encrypt: None,
                sign: None,
                footer: None,
                marks: None,
                files: &files,
            };
            Entry::Outgoing(store.enqueue_outgoing(&message, now, 0).unwrap())
        }
    }
}

/// Throw an entry away.
fn delete(store: &Store, entry: Entry) {
    match entry {
        Entry::Draft(id) => {
            store.delete_draft(id).unwrap();
        }
        Entry::Outgoing(id) => {
            store.cancel_outgoing(id).unwrap();
        }
    }
}

/// The entries of a kind and an account, in the order they are stored.
fn seen(store: &Store, kind: Kind, account: AccountId) -> Vec<Seen> {
    let of_draft = |content: DraftContent| {
        let files = content.attachments.into_iter();
        let files = files.map(|file| (file.filename, String::from_utf8(file.data).unwrap(), file.inline_cid));
        (content.markdown, files.collect())
    };
    match kind {
        Kind::Saved => {
            let mut ids: Vec<DraftId> = store.drafts().unwrap().into_iter().map(|draft| draft.id).collect();
            ids.sort_by_key(|id| id.0);
            let drafts = ids.into_iter().map(|id| store.draft(id).unwrap());
            drafts.filter(|draft| draft.account == account).map(of_draft).collect()
        }
        Kind::Left => store.left_drafts().unwrap().into_iter().map(|draft| of_draft(draft.content)).collect(),
        Kind::Outgoing => {
            let mut messages = store.outbox(account).unwrap();
            messages.sort_by_key(|message| message.id.0);
            let files = |id| {
                let files = store.outgoing_files(id).unwrap().into_iter();
                files.map(|file| (file.filename, String::from_utf8(file.data.unwrap()).unwrap(), file.inline_cid))
            };
            let name = |message: &crate::OutboxItem| message.rcpt_to[0].split('@').next().unwrap().to_string();
            messages.iter().map(|message| (name(message), files(message.id).collect())).collect()
        }
    }
}

/// What [`seen`] returns. Input: texts with their files.
fn list(expected: &[(&str, &[File])]) -> Vec<Seen> {
    let file = |(name, data, cid): &File| (name.to_string(), data.to_string(), cid.map(String::from));
    expected.iter().map(|(text, files)| (text.to_string(), files.iter().map(file).collect())).collect()
}

/// Damage tables, recover and open the store again.
pub(super) fn recovered(places: &RecoveryPlaces, store: Store, tables: &[&str]) -> (Store, RecoveryReport) {
    spoil_tables(store, &places.store, tables);
    let report = recover(places, NOW).unwrap();
    (Store::open(&places.store).unwrap(), report)
}

/// The kinds that are drafts.
const DRAFTS: [Kind; 2] = [Kind::Saved, Kind::Left];
/// All kinds.
const ALL: [Kind; 3] = [Kind::Saved, Kind::Left, Kind::Outgoing];

/// Two that differ only in their files, or in nothing, are two: read from
/// one database, both come back, in either order.
#[test]
fn equal_ones_of_one_database_stay_apart() {
    let (left, right): (File, File) = (("left.txt", "left", None), ("right.txt", "right", None));
    for kind in ALL {
        for files in [[&[left][..], &[right]], [&[right], &[left]], [&[left], &[left]], [&[], &[right]], [&[], &[]]] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let (store, [me, _]) = store_of(&places);
            for files in files {
                write(&store, (kind, me), None, "same", files, NOW - 50);
            }
            let (store, report) = recovered(&places, store, &["mailbox_message"]);
            assert!(report.salvaged_all && report.lost.is_empty(), "{kind:?} {files:?}: {report:?}");
            assert_eq!(seen(&store, kind, me), list(&[("same", files[0]), ("same", files[1])]), "{kind:?}");
        }
    }
}

/// One file attached twice is there twice, each with its content id and in
/// its place: read from the database and completed from a backup.
#[test]
fn a_file_attached_twice_comes_back_twice() {
    let pictures: [&[File]; 3] = [
        &[("same.png", "p", Some("a@x")), ("other.txt", "o", None), ("same.png", "p", Some("b@x"))],
        &[("same.txt", "p", None), ("same.txt", "p", None)],
        &[("b.txt", "p", None), ("a.txt", "p", None), ("b.txt", "p", None)],
    ];
    for kind in DRAFTS {
        for table in ["mailbox_message", kind.tables()[0], kind.tables()[1]] {
            for files in pictures {
                let dir = tempfile::tempdir().unwrap();
                let places = places(dir.path());
                let (store, [me, _]) = store_of(&places);
                write(&store, (kind, me), None, "![](cid:a@x) ![](cid:b@x)", files, NOW - 50);
                store.back_up_now(&places.backups, NOW - 40).unwrap();
                let (store, report) = recovered(&places, store, &[table]);
                assert!(report.lost.is_empty(), "{kind:?} {table} {files:?}: {report:?}");
                assert_eq!(seen(&store, kind, me), list(&[("![](cid:a@x) ![](cid:b@x)", files)]), "{kind:?} {table}");
            }
        }
    }
}

/// A message queued in two accounts, whose copy in one was cancelled since the
/// backup: only the files cannot be read, so that one stays away and the
/// other gets its files back.
#[test]
fn a_cancelled_message_stays_away_whoever_else_queued_it() {
    for keys in [true, false] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let (store, [me, work]) = store_of(&places);
        let photo: &[File] = &[("photo.heic", "whole", None)];
        write(&store, (Kind::Outgoing, me), None, "friend", photo, NOW - 50);
        let cancelled = write(&store, (Kind::Outgoing, work), None, "colleague", photo, NOW - 50);
        if !keys {
            forget_keys(&store);
        }
        store.back_up_now(&places.backups, NOW - 40).unwrap();
        delete(&store, cancelled);
        let (store, report) = recovered(&places, store, &["outbox_file"]);
        assert!(report.lost.is_empty(), "{report:?}");
        assert_eq!(seen(&store, Kind::Outgoing, me), list(&[("friend", photo)]), "keys: {keys}");
        assert_eq!(seen(&store, Kind::Outgoing, work), [], "keys: {keys}");
    }
}

/// Set the permanent keys to nothing, as before there were any.
fn forget_keys(store: &Store) {
    let sql = "UPDATE draft SET key = ''; UPDATE left_draft SET key = ''; UPDATE outbox SET key = '';";
    store.write(|tx| Ok(tx.execute_batch(sql)?)).unwrap();
}

/// What happened to an entry after the backup.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Since {
    /// Nothing.
    Nothing,
    /// It was thrown away.
    Deleted,
    /// It was thrown away, and one of the same text was made without files.
    Replaced,
    /// Another of the same text was made, with another file.
    Doubled,
    /// Its text was changed.
    Edited,
    /// Its file was taken out.
    FileRemoved,
}

/// Which of the database and the backup have permanent keys.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Keys {
    /// Both.
    Both,
    /// The database only: the backup is from before the keys.
    Database,
    /// None: the database is from before the keys too, and before a draft's
    /// row listed its files.
    None,
}

/// Which tables could not be read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Damaged {
    /// One of mail only.
    Mail,
    /// That of the rows.
    Rows,
    /// That of the files.
    Files,
    /// Both of these.
    Both,
}

/// Whether the database is from before a draft's row had the list of its
/// files.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Lists {
    /// Every row has it.
    There,
    /// None has.
    Unknown,
}

/// What there is to recover from: which tables cannot be read, the backup,
/// if any, and whether the drafts list their files.
const WAYS: [(Damaged, Option<Keys>, Lists); 12] = [
    (Damaged::Rows, None, Lists::There),
    (Damaged::Files, None, Lists::There),
    (Damaged::Files, None, Lists::Unknown),
    (Damaged::Mail, Some(Keys::Both), Lists::There),
    (Damaged::Rows, Some(Keys::Both), Lists::There),
    (Damaged::Files, Some(Keys::Both), Lists::There),
    (Damaged::Files, Some(Keys::Both), Lists::Unknown),
    (Damaged::Both, Some(Keys::Both), Lists::There),
    (Damaged::Rows, Some(Keys::Database), Lists::There),
    (Damaged::Files, Some(Keys::Database), Lists::There),
    (Damaged::Rows, Some(Keys::None), Lists::Unknown),
    (Damaged::Files, Some(Keys::None), Lists::Unknown),
];

impl Since {
    /// The text of the entry it happened to, its file, and the file of the
    /// other one that was made since. No two have the same.
    fn made_of(self) -> (&'static str, File, File) {
        let parts = match self {
            Since::Nothing => ["kept", "kept.txt", "bytes of kept", "", ""],
            Since::Deleted => ["deleted", "deleted.txt", "bytes of deleted", "", ""],
            Since::Replaced => ["replaced", "replaced.txt", "bytes of replaced", "", ""],
            Since::Doubled => ["doubled", "doubled.txt", "bytes of doubled", "other.txt", "bytes of other"],
            Since::Edited => ["edited", "edited.txt", "bytes of edited", "", ""],
            Since::FileRemoved => ["bare", "bare.txt", "bytes of bare", "", ""],
        };
        let [text, name, bytes, other, other_bytes] = parts;
        (text, (name, bytes, None), (other, other_bytes, None))
    }

    /// Whether it can have happened to one of a kind: a queued message never
    /// changes.
    fn happens_to(self, kind: Kind) -> bool {
        match self {
            Since::Nothing | Since::Deleted | Since::Replaced | Since::Doubled => true,
            Since::Edited | Since::FileRemoved => kind != Kind::Outgoing,
        }
    }

    /// Do it.
    ///
    /// Inputs: the store, the kind with the account, and the entry. Returns
    /// what is there of it then.
    fn happen(self, store: &Store, (kind, account): (Kind, AccountId), entry: Entry) -> Vec<(&'static str, Vec<File>)> {
        let (text, file, other) = self.made_of();
        let old = match entry {
            Entry::Draft(id) => Some(id),
            Entry::Outgoing(_) => None,
        };
        let again = |old, text, files: &[File]| {
            write(store, (kind, account), old, text, files, NOW - 30);
        };
        match self {
            Since::Nothing => vec![(text, vec![file])],
            Since::Deleted => {
                delete(store, entry);
                vec![]
            }
            Since::Replaced => {
                delete(store, entry);
                again(None, text, &[]);
                vec![(text, vec![])]
            }
            Since::Doubled => {
                again(None, text, &[other]);
                vec![(text, vec![file]), (text, vec![other])]
            }
            Since::Edited => {
                again(old, "new text", &[file]);
                vec![("new text", vec![file])]
            }
            Since::FileRemoved => {
                again(old, text, &[]);
                vec![(text, vec![])]
            }
        }
    }

    /// What a recovery makes of it.
    ///
    /// Inputs: the kind, what is damaged and what there is of a backup, and
    /// what was there of the entry. Returns what is there after it, and how
    /// many files are told as lost.
    fn expected(
        self,
        kind: Kind,
        (damaged, backup, lists): (Damaged, Option<Keys>, Lists),
        now: Vec<(&'static str, Vec<File>)>,
    ) -> (Vec<(&'static str, Vec<File>)>, usize) {
        let (text, file, _) = self.made_of();
        let without_files: Vec<(&str, Vec<File>)> = now.iter().map(|(text, _)| (*text, vec![])).collect();
        match (damaged, backup) {
            (Damaged::Mail, _) => (now, 0),
            (Damaged::Rows | Damaged::Both, Some(_)) => (vec![(text, vec![file])], 0),
            (Damaged::Rows | Damaged::Both, None) => (vec![], 0),
            (Damaged::Files, _) if kind != Kind::Outgoing && lists == Lists::There => (now, 0),
            (Damaged::Files, None) => (without_files, 0),
            (Damaged::Files, Some(keys)) => {
                // Without keys a saved draft is known by its `Message-ID`, a
                // message by its bytes, and a draft without an account by nothing.
                let is_known = keys == Keys::Both || kind != Kind::Left;
                if !is_known {
                    return (without_files, 1);
                }
                match self {
                    Since::Nothing | Since::Deleted => (now, 0),
                    // The same bytes to the same people: it has the same files.
                    Since::Replaced if keys != Keys::Both && kind == Kind::Outgoing => (vec![(text, vec![file])], 0),
                    Since::Replaced => (without_files, 0),
                    // What the other had was made after the backup.
                    Since::Doubled => (vec![(text, vec![file]), (text, vec![])], 0),
                    Since::Edited | Since::FileRemoved => (without_files, 1),
                }
            }
        }
    }
}

/// Entries of a kind with their rows, their files or both unreadable, with
/// and without a backup, with keys and from before them, after everything that
/// can have become of them since the backup. What was thrown away stays away
/// wherever the rows can be read, no file goes to an entry it is not of, and
/// one of which nobody can tell is told as lost.
fn check_every_way(kind: Kind) {
    use Since::*;
    let mut wrong = Vec::new();
    // Beside a new one nobody can tell without keys that another is gone.
    for together in [&[Nothing, Deleted, Replaced, FileRemoved][..], &[Doubled, Edited]] {
        let together: Vec<Since> = together.iter().copied().filter(|since| since.happens_to(kind)).collect();
        for way in WAYS.into_iter().filter(|_| !together.is_empty()) {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let (store, [me, _]) = store_of(&places);
            let write = |since: &Since| {
                let (text, file, _) = since.made_of();
                write(&store, (kind, me), None, text, &[file], NOW - 50)
            };
            let entries: Vec<Entry> = together.iter().map(write).collect();
            let known = keys_of(&store, kind);
            if let Some(keys) = way.1 {
                if keys != Keys::Both {
                    forget_keys(&store);
                }
                store.back_up_now(&places.backups, NOW - 40).unwrap();
                if keys == Keys::Database {
                    let sql = format!("UPDATE {} SET key = ?2 WHERE id = ?1", kind.tables()[0]);
                    let set = |(id, key): &(i64, String)| store.write(|tx| Ok(tx.execute(&sql, (id, key))?)).unwrap();
                    known.iter().for_each(|row| assert_eq!(set(row), 1));
                }
            }
            let (mut expected, mut lost) = (Vec::new(), 0);
            for (since, entry) in together.iter().zip(entries) {
                let now = since.happen(&store, (kind, me), entry);
                let (there, lost_with_it) = since.expected(kind, way, now);
                expected.extend(there.iter().flat_map(|(text, files)| list(&[(text, files)])));
                lost += lost_with_it;
            }
            if way.1 == Some(Keys::None) {
                forget_keys(&store);
            }
            if way.2 == Lists::Unknown {
                forget_lists(&store);
            }
            let [rows, files] = kind.tables();
            let tables = match way.0 {
                Damaged::Mail => vec!["mailbox_message"],
                Damaged::Rows => vec![rows],
                Damaged::Files => vec![files],
                Damaged::Both => vec![rows, files],
            };
            let (store, report) = recovered(&places, store, &tables);
            let mut found = seen(&store, kind, me);
            // Those of one text stay in their order.
            found.sort_by(|a, b| a.0.cmp(&b.0));
            expected.sort_by(|a, b| a.0.cmp(&b.0));
            let told = LostParts::of(&report.lost).draft_attachments;
            if (&found, told) != (&expected, lost) {
                wrong
                    .push(format!("{way:?}:\n  found    {told} lost, {found:?}\n  expected {lost} lost, {expected:?}"));
            }
        }
    }
    assert!(wrong.is_empty(), "{kind:?}: {} are wrong\n{}", wrong.len(), wrong.join("\n"));
}

#[test]
fn saved_drafts_are_put_together_with_their_files() {
    check_every_way(Kind::Saved);
}

#[test]
fn drafts_without_an_account_are_put_together_with_their_files() {
    check_every_way(Kind::Left);
}

#[test]
fn unsent_messages_are_put_together_with_their_files() {
    check_every_way(Kind::Outgoing);
}

/// The permanent keys of the entries of a kind, each with its row id.
fn keys_of(store: &Store, kind: Kind) -> Vec<(i64, String)> {
    let sql = format!("SELECT id, key FROM {} ORDER BY id", kind.tables()[0]);
    store
        .read(|conn| {
            let mut stmt = conn.prepare(&sql)?;
            let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        })
        .unwrap()
}

/// A draft is the same one after the user gave it an account or its account
/// was removed: it does not come back beside itself, and gets its file back
/// where it is now.
#[test]
fn a_draft_that_moved_since_the_backup_is_known() {
    let file: File = ("plan.txt", "the plan", None);
    for kind in DRAFTS {
        for damaged in [Damaged::Rows, Damaged::Files] {
            let case = format!("{kind:?}, {damaged:?}");
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let (store, [me, work]) = store_of(&places);
            let Entry::Draft(draft) = write(&store, (kind, work), None, "text", &[file], NOW - 50) else { panic!() };
            store.back_up_now(&places.backups, NOW - 40).unwrap();
            // Where it was cannot be read, or the files where it is now.
            let (now, account) = match kind {
                Kind::Saved => {
                    let going = store.drafts_going_with(work, &[draft], &[]).unwrap();
                    store.remove_account_with_outgoing(work, Some(&going), &mut |_| None).unwrap();
                    (Kind::Left, NO_ACCOUNT)
                }
                Kind::Left => {
                    write(&store, (Kind::Saved, me), Some(draft), "given an account", &[file], NOW - 30);
                    (Kind::Saved, me)
                }
                Kind::Outgoing => panic!("{case}"),
            };
            let table = match damaged {
                Damaged::Rows => kind.tables()[0],
                Damaged::Files => now.tables()[1],
                Damaged::Mail | Damaged::Both => panic!("{case}"),
            };
            let (store, report) = recovered(&places, store, &[table]);
            assert!(report.lost.is_empty(), "{case}: {report:?}");
            let text = if now == Kind::Left { "text" } else { "given an account" };
            assert_eq!(seen(&store, now, account), list(&[(text, &[file])]), "{case}");
            assert_eq!(seen(&store, kind, me).len(), 0, "{case}");
        }
    }
}

/// A draft was written on since the backup, and its files cannot be read: one
/// that was taken out stays out, also when another draft still has it.
#[test]
fn a_file_that_was_taken_out_stays_out() {
    let (shared, own): (File, File) = (("shared.txt", "shared", None), ("own.txt", "own", None));
    let pictures: [File; 2] = [("a.png", "a", Some("a@x")), ("b.png", "b", Some("b@x"))];
    for kind in DRAFTS {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let (store, [me, _]) = store_of(&places);
        let files = [shared, own, pictures[0], pictures[1]];
        let Entry::Draft(draft) = write(&store, (kind, me), None, "![](cid:a@x) ![](cid:b@x)", &files, NOW - 50) else {
            panic!()
        };
        write(&store, (kind, me), None, "another", &[shared], NOW - 50);
        store.back_up_now(&places.backups, NOW - 40).unwrap();
        write(&store, (kind, me), Some(draft), "only ![](cid:b@x)", &[own, pictures[1]], NOW - 30);
        let (store, report) = recovered(&places, store, &[kind.tables()[1]]);
        let expected = list(&[("only ![](cid:b@x)", &[own, pictures[1]]), ("another", &[shared])]);
        assert_eq!(seen(&store, kind, me), expected, "{kind:?}");
        assert!(report.lost.is_empty(), "{kind:?}: {report:?}");
    }
}

/// The list of accounts cannot be read, and that of drafts and of the outbox
/// can: with the accounts from the backup there is what was there, not
/// what the backup has.
#[test]
fn drafts_and_messages_of_an_account_that_cannot_be_read_are_as_they_were() {
    let file: File = ("plan.txt", "the plan", None);
    for kind in [Kind::Saved, Kind::Outgoing] {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let (store, [me, work]) = store_of(&places);
        for account in [me, work] {
            write(&store, (kind, account), None, "kept", &[file], NOW - 50);
        }
        let deleted = write(&store, (kind, me), None, "deleted", &[file], NOW - 50);
        store.back_up_now(&places.backups, NOW - 40).unwrap();
        delete(&store, deleted);
        write(&store, (kind, me), None, "newer", &[file], NOW - 30);
        let (store, report) = recovered(&places, store, &["account"]);
        assert!(!report.salvaged_all && report.lost.is_empty(), "{kind:?}: {report:?}");
        assert_eq!(seen(&store, kind, me), list(&[("kept", &[file]), ("newer", &[file])]), "{kind:?}");
        assert_eq!(seen(&store, kind, work), list(&[("kept", &[file])]), "{kind:?}");
    }
}

/// One draft lost its file since the backup and another, for somebody else,
/// has the same one: that the bytes are still there says nothing. Each has
/// the files it had.
#[test]
fn a_file_that_moved_to_another_draft_stays_there() {
    let file: File = ("plan.txt", "the plan", None);
    for kind in DRAFTS {
        for lists in [Lists::There, Lists::Unknown] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let (store, [me, _]) = store_of(&places);
            let Entry::Draft(first) = write(&store, (kind, me), None, "first", &[file], NOW - 50) else { panic!() };
            store.back_up_now(&places.backups, NOW - 40).unwrap();
            write(&store, (kind, me), None, "second", &[file], NOW - 35);
            write(&store, (kind, me), Some(first), "first", &[], NOW - 30);
            if lists == Lists::Unknown {
                forget_lists(&store);
            }
            let (store, report) = recovered(&places, store, &[kind.tables()[1]]);
            // Without the lists nothing knows of the file of the second.
            let (second, lost): (&[File], usize) = match lists {
                Lists::There => (&[file], 0),
                Lists::Unknown => (&[], 1),
            };
            let mut found = seen(&store, kind, me);
            found.sort();
            assert_eq!(found, list(&[("first", &[]), ("second", second)]), "{kind:?}, {lists:?}");
            assert_eq!(LostParts::of(&report.lost).draft_attachments, lost, "{kind:?}, {lists:?}");
        }
    }
}

/// A draft is saved again in the second it was saved and backed up in, with
/// the same text and other files: it has those of the last save.
#[test]
fn a_change_of_files_in_the_second_of_the_backup_counts() {
    let (file, other): (File, File) = (("plan.txt", "the plan", None), ("plan.txt", "another plan", None));
    for kind in DRAFTS {
        for files in [&[][..], &[other], &[other, file]] {
            for lists in [Lists::There, Lists::Unknown] {
                let case = format!("{kind:?}, {files:?}, {lists:?}");
                let dir = tempfile::tempdir().unwrap();
                let places = places(dir.path());
                let (store, [me, _]) = store_of(&places);
                let Entry::Draft(draft) = write(&store, (kind, me), None, "text", &[file], NOW) else { panic!() };
                store.back_up_now(&places.backups, NOW).unwrap();
                write(&store, (kind, me), Some(draft), "text", files, NOW);
                if lists == Lists::Unknown {
                    forget_lists(&store);
                }
                let (store, report) = recovered(&places, store, &[kind.tables()[1]]);
                let (expected, lost) = match lists {
                    Lists::There => (files, 0),
                    Lists::Unknown => (&[][..], 1),
                };
                assert_eq!(seen(&store, kind, me), list(&[("text", expected)]), "{case}");
                assert_eq!(LostParts::of(&report.lost).draft_attachments, lost, "{case}");
            }
        }
    }
}

/// From before the keys and the lists: a draft was thrown away, and one of
/// the same text and time was made in another account, without its file, which
/// a third draft still has. The file goes to neither and is told as lost.
#[test]
fn a_draft_of_another_account_with_the_same_text_gets_no_file() {
    let file: File = ("plan.txt", "the plan", None);
    let dir = tempfile::tempdir().unwrap();
    let places = places(dir.path());
    let (store, [me, work]) = store_of(&places);
    let old = write(&store, (Kind::Saved, me), None, "text", &[file], NOW - 50);
    forget_keys(&store);
    store.back_up_now(&places.backups, NOW - 40).unwrap();
    write(&store, (Kind::Saved, me), None, "another title", &[file], NOW - 35);
    delete(&store, old);
    write(&store, (Kind::Saved, work), None, "text", &[], NOW - 50);
    forget_lists(&store);
    let (store, report) = recovered(&places, store, &["draft_attachment"]);
    assert_eq!(seen(&store, Kind::Saved, work), list(&[("text", &[])]));
    assert_eq!(seen(&store, Kind::Saved, me), list(&[("another title", &[])]));
    let hash = crate::ContentHash::of(b"the plan").to_hex();
    let lost = LostFile::DraftAttachment { draft: None, filename: "plan.txt".into(), file: hash };
    assert_eq!(report.lost, LostFiles::from_iter([lost]));
}

/// The row of a draft names its files: they are all there without any backup,
/// and one whose bytes are nowhere is told as lost by that draft.
#[test]
fn the_files_a_draft_lists_need_no_backup() {
    let (file, gone): (File, File) = (("plan.txt", "the plan", None), ("gone.txt", "gone", Some("c@x")));
    for kind in DRAFTS {
        let dir = tempfile::tempdir().unwrap();
        let places = places(dir.path());
        let (store, [me, _]) = store_of(&places);
        write(&store, (kind, me), None, "text", &[file, gone, file], NOW - 50);
        let hash = crate::ContentHash::of(b"gone");
        store.blobs.remove(&hash).unwrap();
        let (store, report) = recovered(&places, store, &[kind.tables()[1]]);
        assert_eq!(seen(&store, kind, me), list(&[("text", &[file, file])]), "{kind:?}");
        let draft = if kind == Kind::Left { store.left_drafts().unwrap()[0].id } else { store.drafts().unwrap()[0].id };
        let lost = LostFile::DraftAttachment { draft: Some(draft), filename: "gone.txt".into(), file: hash.to_hex() };
        assert_eq!(report.lost, LostFiles::from_iter([lost]), "{kind:?}");
    }
}

/// Put the list in the row of a draft back to what it was before a change.
///
/// Inputs: the store, the kind and the draft, and the change. The table of the
/// files stays as the change leaves it.
fn with_old_list(store: &Store, kind: Kind, draft: DraftId, change: impl FnOnce()) {
    let table = kind.tables()[0];
    let sql = format!("SELECT files FROM {table} WHERE id = ?1");
    let list: String = store.read(|conn| Ok(conn.query_row(&sql, [draft.0], |row| row.get(0))?)).unwrap();
    change();
    let sql = format!("UPDATE {table} SET files = ?2 WHERE id = ?1");
    store.write(|tx| Ok(tx.execute(&sql, rusqlite::params![draft.0, list])?)).unwrap();
}

/// The list in the row of a draft names a file that went to another draft, for
/// somebody else. The table of the files can be read whole, so it decides.
#[test]
fn a_list_that_is_out_of_date_gives_no_file_back() {
    let file: File = ("plan.txt", "the plan", None);
    for kind in DRAFTS {
        for has_backup in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let (store, [me, _]) = store_of(&places);
            let Entry::Draft(first) = write(&store, (kind, me), None, "first", &[file], NOW - 50) else { panic!() };
            if has_backup {
                store.back_up_now(&places.backups, NOW - 40).unwrap();
            }
            write(&store, (kind, me), None, "second", &[file], NOW - 35);
            with_old_list(&store, kind, first, || {
                write(&store, (kind, me), Some(first), "first", &[], NOW - 30);
            });
            let mut before = seen(&store, kind, me);
            before.sort();
            assert_eq!(before, list(&[("first", &[]), ("second", &[file])]), "{kind:?}");
            let (store, report) = recovered(&places, store, &["mailbox_message"]);
            assert!(report.salvaged_all && report.lost.is_empty(), "{kind:?}: {report:?}");
            let mut found = seen(&store, kind, me);
            found.sort();
            assert_eq!(found, before, "{kind:?}, backup: {has_backup}");
        }
    }
}

/// A page in the middle of the table of the files is bad. The list in the row
/// of a draft fills in what cannot be read. Where the table says something else
/// of a draft, only what both say is in it, and the rest is told as lost.
#[test]
fn files_in_dispute_are_in_no_draft() {
    let old: File = ("plan.txt", "the plan", None);
    let (new, both): (File, File) = (("new.txt", "new", None), ("both.txt", "both", None));
    /// What the list says, what the table says, what is certain and how many are not.
    type Dispute<'a> = (&'a [File], &'a [File], &'a [File], usize);
    let cases: [Dispute; 5] = [
        (&[old], &[], &[], 1),
        (&[old], &[new], &[], 2),
        (&[old, both], &[both], &[both], 1),
        (&[both], &[both, new], &[both], 1),
        (&[both, old], &[both, old], &[both, old], 0),
    ];
    for kind in DRAFTS {
        for (listed, stored, certain, disputed) in cases {
            for has_backup in [false, true] {
                let case = format!("{kind:?}, {listed:?}, {stored:?}, backup: {has_backup}");
                let dir = tempfile::tempdir().unwrap();
                let places = places(dir.path());
                let (store, [me, _]) = store_of(&places);
                let Entry::Draft(first) = write(&store, (kind, me), None, "1", listed, NOW - 50) else { panic!() };
                let many = vec![("many.txt", "many", None); 300];
                write(&store, (kind, me), None, "2", &many, NOW - 50);
                write(&store, (kind, me), None, "3", &[old], NOW - 50);
                if has_backup {
                    store.back_up_now(&places.backups, NOW - 40).unwrap();
                }
                with_old_list(&store, kind, first, || {
                    // In place, so that the drafts and their files stay in this order.
                    let table = kind.tables()[1];
                    let sql = format!("DELETE FROM {table} WHERE draft_id = {}", first.0);
                    store.write(|tx| Ok(tx.execute(&sql, [])?)).unwrap();
                    for (ord, (name, data, _)) in stored.iter().enumerate() {
                        let hash = store.blobs.put(data.as_bytes()).unwrap();
                        let sql = format!(
                            "INSERT INTO {table} (draft_id, ord, filename, mime, content_hash)
                             VALUES (?1, ?2, ?3, 'text/plain', ?4)"
                        );
                        let row = rusqlite::params![first.0, ord as i64, name, &hash.0[..]];
                        store.write(|tx| Ok(tx.execute(&sql, row)?)).unwrap();
                    }
                });
                spoil_middle(store, &places.store, kind.tables()[1]);
                let report = recover(&places, NOW).unwrap();
                let store = Store::open(&places.store).unwrap();
                assert!(!report.salvaged_all, "{case}");
                assert_eq!(LostParts::of(&report.lost).draft_attachments, disputed, "{case}");
                let mut found = seen(&store, kind, me);
                found.sort();
                assert!(found == list(&[("1", certain), ("2", &many), ("3", &[old])]), "{case}: {:?}", found[0]);
            }
        }
    }
}

/// The first of many files was replaced since the list in the row of a draft was
/// written, and a page in the middle of their table is bad. The first row says
/// what is there now, so the file it had before does not come back; it is told as
/// lost with those of which only the list tells.
#[test]
fn a_file_is_not_put_back_in_the_place_of_one_that_was_read() {
    let (old, new): (File, File) = (("plan.txt", "the plan", None), ("ordinary.txt", "ordinary", None));
    let mut listed = vec![new; 300];
    listed[0] = old;
    for kind in DRAFTS {
        for has_backup in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            let places = places(dir.path());
            let (store, [me, _]) = store_of(&places);
            let Entry::Draft(draft) = write(&store, (kind, me), None, "1", &listed, NOW - 50) else { panic!() };
            if has_backup {
                store.back_up_now(&places.backups, NOW - 40).unwrap();
            }
            with_old_list(&store, kind, draft, || {
                let table = kind.tables()[1];
                let hash = store.blobs.put(b"ordinary").unwrap();
                let sql = format!(
                    "UPDATE {table} SET filename = 'ordinary.txt', content_hash = ?2 WHERE draft_id = ?1 AND ord = 0"
                );
                store.write(|tx| Ok(tx.execute(&sql, rusqlite::params![draft.0, &hash.0[..]])?)).unwrap();
            });
            spoil_middle(store, &places.store, kind.tables()[1]);
            let report = recover(&places, NOW).unwrap();
            let store = Store::open(&places.store).unwrap();
            let case = format!("{kind:?}, backup: {has_backup}");
            let found = seen(&store, kind, me);
            let files = &found[0].1;
            assert!(!files.is_empty() && files.len() < 300, "{case}: {} files", files.len());
            assert!(files.iter().all(|file| file.0 == "ordinary.txt"), "{case}: {:?}", files[0]);
            let lost = |(name, data, _): File| LostFile::DraftAttachment {
                draft: None,
                filename: name.into(),
                file: crate::ContentHash::of(data.as_bytes()).to_hex(),
            };
            let expected = std::iter::once(old).chain(vec![new; 299 - files.len()]).map(lost);
            assert_eq!(report.lost, LostFiles::from_iter(expected), "{case}");
        }
    }
}

/// Set the lists of files of the drafts to unknown, as in a database that was
/// damaged before there were any.
fn forget_lists(store: &Store) {
    let sql = "UPDATE draft SET files = NULL; UPDATE left_draft SET files = NULL;";
    store.write(|tx| Ok(tx.execute_batch(sql)?)).unwrap();
}
