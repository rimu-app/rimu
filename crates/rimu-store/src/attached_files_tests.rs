//! What becomes of the files a message or a draft keeps beside its own: they
//! go with it, whatever ends it, and never before.

use super::*;
use crate::{AccountId, DraftAttachment, DraftContent, NewOutgoing, TakenDraft};

/// The raw message of the tests.
const RAW: &[u8] = b"Subject: x\r\n\r\nthe smaller copy";
/// The picture as it was attached.
const ORIGINAL: &[u8] = b"the original";
/// The picture as it was sent.
const COPY: &[u8] = b"the smaller copy";

/// A name, the files that are left, and what happens to the message or draft.
type End<'a, Id> = (&'a str, &'a [&'a [u8]], fn(&Store, AccountId, Id));

/// A store with an account, and the message of the tests in its outbox.
fn queued() -> (tempfile::TempDir, Store, AccountId, OutboxId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    let id = store.enqueue_outgoing(&outgoing(account, &["a@x.example".into()], &attached()), 0, 0).unwrap();
    (dir, store, account, id)
}

/// The files of the message: the picture, and another that is in it whole.
fn attached() -> Vec<AttachedFile> {
    let file = |place, data| AttachedFile {
        inline_cid: None,
        place,
        filename: format!("{place}.png"),
        mime: "image/png".into(),
        reduce_file_size: true,
        data,
    };
    vec![file(0, Some(ORIGINAL.to_vec())), file(1, None)]
}

/// The message of the tests. Inputs: its account, recipients and files.
fn outgoing<'a>(account: AccountId, rcpt_to: &'a [String], files: &'a [AttachedFile]) -> NewOutgoing<'a> {
    NewOutgoing {
        account,
        raw: RAW,
        mail_from: "me@example.com",
        rcpt_to,
        subject: "x",
        thread_anchor: None,
        preview: "x",
        encrypt: None,
        sign: None,
        footer: None,
        marks: None,
        files,
    }
}

/// The draft the message becomes, with the original.
fn content(account: AccountId) -> DraftContent {
    let file = DraftAttachment { data: ORIGINAL.to_vec(), reduce_file_size: true, ..DraftAttachment::default() };
    DraftContent {
        account,
        from: None,
        to: vec!["a@x.example".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "x".into(),
        markdown: "x".into(),
        in_reply_to: None,
        quoted: None,
        attachments: vec![file],
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

/// Take the message back. Returns its draft.
fn take_back(store: &Store, account: AccountId, id: OutboxId) -> DraftId {
    let copy = SentCopy { attachment: 0, filename: "0.jpg".into(), mime: "image/jpeg".into(), data: COPY.to_vec() };
    let content = content(account);
    let draft = TakenDraft { content: &content, answers: None, signed: None, footer: None, sent_copies: &[copy] };
    store.take_outgoing_as_draft(id, &draft, 1).unwrap().unwrap()
}

/// Check that exactly these files are on the disk.
fn assert_files(store: &Store, wanted: &[&[u8]], what: &str) {
    let mut stored: Vec<String> = store.blobs.stored_hashes().unwrap().iter().map(ContentHash::to_hex).collect();
    let mut wanted: Vec<String> = wanted.iter().map(|data| ContentHash::of(data).to_hex()).collect();
    stored.sort();
    wanted.sort();
    assert_eq!(stored, wanted, "{what}");
}

/// While a message can still be taken back its original stays, also when the
/// store is asked whether the file is used; it goes with whatever ends that.
#[test]
fn the_original_stays_until_the_message_cannot_come_back() {
    let ends: [End<'_, OutboxId>; 7] = [
        ("deferred", &[RAW, ORIGINAL], |store, _, id| {
            assert!(store.claim_outgoing(id).unwrap());
            store.fail_outgoing(id, "Try later", false).unwrap();
        }),
        ("refused", &[RAW, ORIGINAL], |store, _, id| {
            assert!(store.claim_outgoing(id).unwrap());
            store.fail_outgoing(id, "No such user", true).unwrap();
        }),
        ("sent, still to be filed", &[RAW], |store, _, id| {
            assert!(store.claim_outgoing(id).unwrap());
            assert!(store.mark_outgoing_sent(id, true).unwrap());
        }),
        ("sent", &[], |store, _, id| {
            assert!(store.claim_outgoing(id).unwrap());
            assert!(store.mark_outgoing_sent(id, false).unwrap());
        }),
        ("discarded", &[], |store, _, id| assert!(store.cancel_outgoing(id).unwrap())),
        ("finished", &[], |store, _, id| store.finish_outgoing(id).unwrap()),
        ("without its account", &[], |store, account, _| {
            store.remove_account(account).unwrap();
        }),
    ];
    for (what, left, end) in ends {
        let (_dir, store, account, id) = queued();
        assert_eq!(store.outgoing_files(id).unwrap(), attached());
        store.discard_blob_if_unused(&ContentHash::of(ORIGINAL));
        assert_files(&store, &[RAW, ORIGINAL], what);
        end(&store, account, id);
        assert_files(&store, left, what);
        let kept = if left.contains(&ORIGINAL) { attached() } else { Vec::new() };
        assert_eq!(store.outgoing_files(id).unwrap(), kept, "{what}");
    }
}

/// A message that is not queued leaves no file, one that is keeps them.
#[test]
fn a_message_that_is_not_queued_leaves_no_file() {
    let (_dir, store, account, id) = queued();
    store.cancel_outgoing(id).unwrap();
    assert!(store.enqueue_outgoing(&outgoing(account, &[], &attached()), 0, 0).is_err());
    assert_files(&store, &[], "no recipient");
    let refuse = "CREATE TEMP TRIGGER t BEFORE INSERT ON outbox_file BEGIN SELECT raise(ABORT, 'x'); END";
    store.write(|tx| Ok(tx.execute_batch(refuse)?)).unwrap();
    assert!(store.enqueue_outgoing(&outgoing(account, &["a@x.example".into()], &attached()), 0, 0).is_err());
    assert!(store.outbox(account).unwrap().is_empty());
    assert_files(&store, &[], "the files could not be noted");
}

/// The draft has the original, and the smaller copy only while it is the
/// message that was taken back.
#[test]
fn the_smaller_copy_stays_until_the_draft_changes_or_goes() {
    let ends: [End<'_, DraftId>; 6] = [
        ("saved as it is", &[ORIGINAL, COPY], |store, account, draft| {
            store.save_draft(Some(draft), &content(account), 2).unwrap();
        }),
        ("changed", &[ORIGINAL], |store, account, draft| {
            let changed = DraftContent { markdown: "y".into(), ..content(account) };
            store.save_draft(Some(draft), &changed, 2).unwrap();
        }),
        ("deleted", &[], |store, _, draft| assert!(store.delete_draft(draft).unwrap())),
        ("dropped by a sync", &[], |store, _, draft| {
            let upload = store.drafts_to_upload(AccountId(1)).unwrap().remove(0);
            assert!(store.mark_draft_uploaded(draft, upload.revision).unwrap());
            let unchanged =
                crate::UnchangedDraft { id: draft, revision: upload.revision, message_id: upload.message_id };
            assert!(store.drop_unchanged_draft(&unchanged).unwrap());
        }),
        ("without its account", &[ORIGINAL], |store, account, draft| {
            let going = store.drafts_going_with(account, &[draft], &[]).unwrap();
            store.remove_account_with_outgoing(account, Some(&going), &mut |_| None).unwrap();
        }),
        ("queued with another text", &[RAW], |store, account, draft| {
            let to = ["a@x.example".into()];
            store.enqueue_outgoing_replacing(&outgoing(account, &to, &[]), Some(draft), 2, 0).unwrap();
        }),
    ];
    for (what, left, end) in ends {
        let (_dir, store, account, id) = queued();
        let draft = take_back(&store, account, id);
        store.discard_blob_if_unused(&ContentHash::of(COPY));
        assert_files(&store, &[ORIGINAL, COPY], what);
        assert_eq!(store.draft_version(draft).unwrap().unwrap().sent_copies.len(), 1);
        end(&store, account, draft);
        assert_files(&store, left, what);
    }
}

/// An original whose file is gone does not keep the message from coming
/// back: that file is left out, and the others are given.
#[test]
fn an_original_that_cannot_be_read_is_left_out() {
    let (_dir, store, _, id) = queued();
    store.blobs.remove(&ContentHash::of(ORIGINAL)).unwrap();
    assert_eq!(store.outgoing_files(id).unwrap(), attached()[1..]);
}
