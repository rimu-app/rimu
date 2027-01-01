//! What becomes of the user's drafts when their account goes, and that each
//! is in one place at any moment, with its files and none too many.

use super::*;
use crate::NewOutgoing;

/// A store with two accounts.
struct Fixture {
    dir: tempfile::TempDir,
    store: Store,
    /// The one that is removed.
    gone: AccountId,
    /// The one that stays.
    other: AccountId,
}

impl Fixture {
    /// Make one.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let gone = store.add_account("gone@example.com", "Gone").unwrap();
        let other = store.add_account("other@example.com", "Other").unwrap();
        Self { dir, store, gone, other }
    }

    /// End the program and start it again.
    fn restart(self) -> Self {
        let Self { dir, store, gone, other } = self;
        drop(store);
        let store = Store::open(dir.path()).unwrap();
        Self { dir, store, gone, other }
    }

    /// Save a draft with a file of its own in an account.
    fn save(&self, account: AccountId, subject: &str) -> DraftId {
        self.store.save_draft(None, &content(account, subject), 1).unwrap()
    }

    /// Remove the first account, where only `delete` was chosen to go.
    fn remove(&self, delete: &[DraftId]) -> Vec<DraftId> {
        let all: Vec<DraftId> = self.store.drafts().unwrap().iter().map(|draft| draft.id).collect();
        let going = self.store.drafts_going_with(self.gone, &all, delete).unwrap();
        self.store.remove_account_with_outgoing(self.gone, Some(&going), &mut |_| None).unwrap().drafts
    }

    /// The subjects of the drafts of accounts, and of those without one.
    fn subjects(&self) -> (Vec<String>, Vec<String>) {
        let mut saved: Vec<String> = self.store.drafts().unwrap().into_iter().map(|draft| draft.subject).collect();
        saved.sort();
        (saved, self.store.left_drafts().unwrap().into_iter().map(|draft| draft.content.subject).collect())
    }

    /// Check that exactly the files of these drafts are on the disk.
    fn assert_files(&self, subjects: &[&str]) {
        let mut stored: Vec<String> =
            self.store.blobs.stored_hashes().unwrap().iter().map(ContentHash::to_hex).collect();
        let mut wanted: Vec<String> = subjects.iter().map(|s| ContentHash::of(file(s).as_bytes()).to_hex()).collect();
        stored.sort();
        wanted.sort();
        assert_eq!(stored, wanted, "{subjects:?}");
    }
}

/// What the file of a draft holds.
fn file(subject: &str) -> String {
    format!("file of {subject}")
}

/// A draft with every field in use.
fn content(account: AccountId, subject: &str) -> DraftContent {
    DraftContent {
        account,
        from: None,
        to: vec!["a@x.example".into()],
        cc: vec!["b@x.example".into(), "c@x.example".into()],
        bcc: vec!["d@x.example".into()],
        subject: subject.into(),
        markdown: format!("Text of {subject}"),
        in_reply_to: None,
        quoted: Some(QuotedOriginal { html: "<p>Before</p>".into(), text: "Before".into() }),
        attachments: vec![DraftAttachment {
            filename: "a.png".into(),
            mime: "image/png".into(),
            inline_cid: Some("cid".into()),
            reduce_file_size: true,
            data: file(subject).into_bytes(),
        }],
        encrypt: false,
        may_hold_original: false,
        adds_signature: Some(false),
    }
}

/// A message to queue that carries nothing.
fn outgoing(account: AccountId) -> NewOutgoing<'static> {
    static TO: [String; 1] = [String::new()];
    NewOutgoing {
        account,
        raw: b"Subject: x\r\n\r\nx",
        mail_from: "other@example.com",
        rcpt_to: &TO,
        subject: "x",
        thread_anchor: None,
        preview: "x",
        encrypt: None,
        sign: None,
        footer: None,
        marks: None,
        files: &[],
    }
}

/// The removal keeps every draft that was not chosen to go, whole and under
/// its id, and nothing that works for an account sees it.
#[test]
fn a_removal_keeps_the_drafts_that_were_not_chosen_to_go() {
    let f = Fixture::new();
    let (kept, deleted) = (f.save(f.gone, "Kept"), f.save(f.gone, "Deleted"));
    f.save(f.other, "Of the other");
    assert_eq!(f.remove(&[deleted]), [kept]);
    f.assert_files(&["Kept", "Of the other"]);

    let f = f.restart();
    let left = f.store.left_drafts().unwrap();
    assert_eq!(left, [LeftDraft { id: kept, content: content(NO_ACCOUNT, "Kept"), forward_of: None }]);
    assert_eq!(f.subjects().0, ["Of the other"]);
    assert!(f.store.draft(kept).is_err());
    assert!(f.store.drafts_to_upload(f.gone).unwrap().is_empty());
    assert_ne!(f.save(f.other, "Later"), kept);
}

/// Without a choice all drafts of the account go, as before.
#[test]
fn a_plain_removal_keeps_no_draft() {
    let f = Fixture::new();
    f.save(f.gone, "Gone");
    f.store.remove_account(f.gone).unwrap();
    assert_eq!(f.subjects(), (vec![], vec![]));
    f.assert_files(&[]);
}

/// A draft that goes because it was closed stays when it was written in
/// after that, and so does one made after that; one the user chose to
/// delete goes all the same.
#[test]
fn what_is_written_while_the_removal_waits_stays() {
    let f = Fixture::new();
    let ids = ["Closed", "Written", "Chosen"].map(|subject| f.save(f.gone, subject));
    let going = f.store.drafts_going_with(f.gone, &[], &ids[2..]).unwrap();
    f.store.save_draft(Some(ids[1]), &content(f.gone, "Written again"), 2).unwrap();
    f.store.save_draft(Some(ids[2]), &content(f.gone, "Chosen again"), 2).unwrap();
    f.save(f.gone, "New");
    f.store.remove_account_with_outgoing(f.gone, Some(&going), &mut |_| None).unwrap();
    assert_eq!(f.subjects().1, ["Written again", "New"]);
    f.assert_files(&["Written again", "New"]);
}

/// Each way a draft leaves takes it out in the same step, and only once.
#[test]
fn a_kept_draft_leaves_when_it_is_saved_sent_or_thrown_away() {
    for way in ["save", "send", "send later", "throw away"] {
        let f = Fixture::new();
        let id = f.save(f.gone, "Kept");
        f.remove(&[]);
        let f = f.restart();
        match way {
            "save" => {
                let saved = f.store.save_draft(Some(id), &content(f.other, "Kept"), 5).unwrap();
                assert_ne!(saved, id);
                assert_eq!(f.store.draft(saved).unwrap(), content(f.other, "Kept"));
                assert_eq!(f.store.drafts_to_upload(f.other).unwrap().len(), 1);
            }
            "send" => drop(f.store.enqueue_outgoing_replacing(&outgoing(f.other), Some(id), 5, 0).unwrap()),
            "send later" => drop(f.store.enqueue_outgoing_scheduled(&outgoing(f.other), Some(id), 5, 9).unwrap()),
            _ => assert!(f.store.delete_draft(id).unwrap()),
        }
        let f = f.restart();
        assert_eq!(f.subjects().1, Vec::<String>::new(), "{way}");
        // A second try finds it nowhere, and does not bring it back.
        assert!(f.store.save_draft(Some(id), &content(f.other, "Kept"), 6).is_err(), "{way}");
        assert!(f.store.keep_left_draft(Some(id), &content(NO_ACCOUNT, "Kept"), None, 6).is_err(), "{way}");
        assert!(!f.store.delete_draft(id).unwrap(), "{way}");
        match way {
            "save" => f.assert_files(&["Kept"]),
            "throw away" => f.assert_files(&[]),
            _ => assert_eq!(f.store.blobs.stored_hashes().unwrap().len(), 1, "{way}: the queued message"),
        }
    }
}

/// A save or a send that fails leaves the draft where it is, with its files.
#[test]
fn a_kept_draft_stays_when_the_step_that_takes_it_fails() {
    let f = Fixture::new();
    let id = f.save(f.gone, "Kept");
    f.remove(&[]);
    assert!(f.store.save_draft(Some(id), &content(f.gone, "Newer"), 5).is_err());
    assert!(f.store.enqueue_outgoing_replacing(&outgoing(f.gone), Some(id), 5, 0).is_err());
    let f = f.restart();
    assert_eq!(f.subjects().1, ["Kept"]);
    f.assert_files(&["Kept"]);
}

/// What is written in a draft without an account is kept too, also in one
/// that was never saved; the removal of another account leaves them alone.
#[test]
fn text_written_without_an_account_is_kept() {
    let f = Fixture::new();
    let id = f.save(f.gone, "Kept");
    f.remove(&[]);
    assert_eq!(f.store.keep_left_draft(Some(id), &content(f.gone, "Newer"), None, 5).unwrap(), id);
    let new = f.store.keep_left_draft(None, &content(f.gone, "New"), None, 6).unwrap();
    assert!(new > id);
    f.assert_files(&["Newer", "New"]);
    f.store.remove_account(f.other).unwrap();
    let f = f.restart();
    assert_eq!(f.subjects().1, ["Newer", "New"]);
    f.assert_files(&["Newer", "New"]);
    let account = f.store.add_account("third@example.com", "Third").unwrap();
    assert!(f.save(account, "Later") > new);
}

/// A message of the outbox becomes a draft in the removal, one that is not
/// wanted back goes, and a removal that fails after that leaves everything.
#[test]
fn the_outbox_is_kept_with_the_removal_or_not_at_all() {
    let f = Fixture::new();
    f.save(f.gone, "Saved");
    let entry = f.store.enqueue_outgoing_replacing(&outgoing(f.gone), None, 3, 60).unwrap();
    let refused = f.store.enqueue_outgoing_replacing(&outgoing(f.gone), None, 4, 60).unwrap();
    let going = f.store.drafts_going_with(f.gone, &[], &[]).unwrap();
    let mut back = |message: &crate::RemovedOutgoing| (message.item.id == entry).then(|| content(f.gone, "Unsent"));

    f.store
        .write(|tx| {
            Ok(tx.execute_batch("CREATE TRIGGER no BEFORE DELETE ON account BEGIN SELECT raise(ABORT, 'no'); END")?)
        })
        .unwrap();
    assert!(f.store.remove_account_with_outgoing(f.gone, Some(&going), &mut back).is_err());
    assert_eq!(f.subjects(), (vec!["Saved".into()], vec![]));
    assert!(f.store.outgoing(entry).unwrap().is_some() && f.store.outgoing(refused).unwrap().is_some());
    assert_eq!(f.store.blobs.stored_hashes().unwrap().len(), 2, "the draft's file and the messages'");

    f.store.write(|tx| Ok(tx.execute_batch("DROP TRIGGER no")?)).unwrap();
    let removed = f.store.remove_account_with_outgoing(f.gone, Some(&going), &mut back).unwrap();
    assert_eq!(removed.unsent.iter().map(|message| message.outbox).collect::<Vec<_>>(), [entry]);
    let left = f.store.left_drafts().unwrap();
    assert_eq!((left.len(), left[0].id), (1, removed.unsent[0].draft));
    f.assert_files(&["Unsent"]);
}

/// A draft that has no account already goes with the next one when the user
/// chose that, in the same step, and stays when that removal fails.
#[test]
fn a_draft_without_an_account_can_go_with_the_next_one() {
    let fixture = Fixture::new();
    let (chosen, other) = (fixture.save(fixture.gone, "chosen"), fixture.save(fixture.gone, "other"));
    assert_eq!(fixture.remove(&[]), [chosen, other]);
    let going = fixture.store.drafts_going_with(fixture.other, &[], &[chosen]).unwrap();
    let remove = |account| fixture.store.remove_account_with_outgoing(account, Some(&going), &mut |_| None);
    assert!(remove(fixture.gone).is_err());
    assert_eq!(fixture.subjects().1, ["chosen", "other"]);
    assert!(remove(fixture.other).unwrap().drafts.is_empty());
    let fixture = fixture.restart();
    assert_eq!(fixture.subjects(), (vec![], vec!["other".to_string()]));
    fixture.assert_files(&["other"]);
}

/// A draft has one permanent key from its first save on, whatever it goes
/// through: edits, a sync that drops it while its window is open, the removal of its
/// account, and another account. No two have the same.
#[test]
fn a_draft_keeps_its_key_wherever_it_goes() {
    let f = Fixture::new();
    let key = |table: &str, id: DraftId| -> String {
        let sql = format!("SELECT key FROM {table} WHERE id = ?1");
        f.store.read(|conn| Ok(conn.query_row(&sql, [id.0], |row| row.get(0))?)).unwrap()
    };
    let draft = f.save(f.gone, "one");
    let first = key("draft", draft);
    assert_eq!(first.len(), 32);
    assert_ne!(key("draft", f.save(f.gone, "one")), first);
    f.store.save_draft(Some(draft), &content(f.gone, "edited"), 2).unwrap();
    assert_eq!(key("draft", draft), first);

    let upload = f.store.drafts_to_upload(f.gone).unwrap().into_iter().find(|upload| upload.id == draft).unwrap();
    assert!(f.store.mark_draft_uploaded(draft, upload.revision).unwrap());
    let unchanged = crate::UnchangedDraft { id: draft, revision: upload.revision, message_id: upload.message_id };
    assert!(f.store.drop_unchanged_draft(&unchanged).unwrap());
    f.store.save_draft(Some(draft), &content(f.gone, "dropped"), 3).unwrap();
    assert_eq!(key("draft", draft), first);

    f.remove(&[]);
    assert_eq!(key("left_draft", draft), first);
    f.store.keep_left_draft(Some(draft), &content(NO_ACCOUNT, "left"), None, 4).unwrap();
    assert_eq!(key("left_draft", draft), first);
    let saved = f.store.save_draft(Some(draft), &content(f.other, "saved"), 5).unwrap();
    assert_eq!(key("draft", saved), first);
}
