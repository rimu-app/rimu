//! Integration tests for the outbox.

use rimu_store::{
    AccountId, DraftAttachment, DraftContent, NewOutgoing, OutboxState, Store, StoreError, TakenDraft,
    MAY_HAVE_BEEN_DELIVERED,
};

/// A store with one account.
fn fixture() -> (tempfile::TempDir, Store, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    (dir, store, account)
}

/// An outgoing message from the test account.
fn mail<'a>(account: AccountId, raw: &'a [u8], rcpt_to: &'a [String], subject: &'a str) -> NewOutgoing<'a> {
    NewOutgoing {
        account,
        raw,
        mail_from: "me@example.com",
        rcpt_to,
        subject,
        thread_anchor: None,
        preview: "",
        encrypt: None,
        sign: None,
        footer: None,
        marks: None,
        files: &[],
    }
}

/// Recipients as owned strings.
fn to(addresses: &[&str]) -> Vec<String> {
    addresses.iter().map(|a| a.to_string()).collect()
}

#[test]
fn every_state_round_trips() {
    for state in OutboxState::ALL {
        assert_eq!(OutboxState::parse(state.as_str()).unwrap(), state);
    }
    assert!(OutboxState::parse("nope").is_err());
}

#[test]
fn queued_mail_waits_out_its_delay_and_can_be_cancelled() {
    let (_dir, store, account) = fixture();
    let id = store.enqueue_outgoing(&mail(account, b"raw mail", &to(&["a@x.io", "b@x.io"]), "Hi"), 100, 10).unwrap();
    assert!(store.due_outgoing(account, 109).unwrap().is_empty());
    let due = store.due_outgoing(account, 110).unwrap();
    assert_eq!(due.len(), 1);
    assert_eq!((due[0].id, due[0].state, due[0].subject.as_str()), (id, OutboxState::Queued, "Hi"));
    assert_eq!(due[0].rcpt_to, to(&["a@x.io", "b@x.io"]));
    assert_eq!(store.outgoing_raw(id).unwrap(), b"raw mail");

    assert!(store.cancel_outgoing(id).unwrap());
    assert!(!store.cancel_outgoing(id).unwrap());
    assert!(store.outbox(account).unwrap().is_empty());
    assert!(matches!(store.outgoing_raw(id), Err(StoreError::NotFound(_))));
}

#[test]
fn sent_mail_leaves_the_outbox_or_waits_for_its_copy() {
    let (_dir, store, account) = fixture();
    let gmail_like = store.enqueue_outgoing(&mail(account, b"one", &to(&["a@x.io"]), "One"), 0, 0).unwrap();
    assert!(!store.mark_outgoing_sent(gmail_like, false).unwrap(), "only a claimed message is marked");
    assert!(store.claim_outgoing(gmail_like).unwrap());
    assert!(store.mark_outgoing_sent(gmail_like, false).unwrap());
    assert!(store.outbox(account).unwrap().is_empty());

    let other = store.enqueue_outgoing(&mail(account, b"two", &to(&["a@x.io"]), "Two"), 0, 0).unwrap();
    assert!(store.claim_outgoing(other).unwrap());
    assert!(store.mark_outgoing_sent(other, true).unwrap());
    assert!(!store.mark_outgoing_sent(other, true).unwrap(), "a second report changes nothing");
    assert!(store.due_outgoing(account, 99).unwrap().is_empty(), "never sent twice");
    assert!(!store.cancel_outgoing(other).unwrap(), "too late to cancel");
    assert_eq!(store.outgoing_awaiting_copy(account).unwrap()[0].id, other);
    assert_eq!(store.outgoing_raw(other).unwrap(), b"two");
    store.finish_outgoing(other).unwrap();
    assert!(store.outbox(account).unwrap().is_empty());
}

#[test]
fn failures_are_retried_or_parked() {
    let (_dir, store, account) = fixture();
    let id = store.enqueue_outgoing(&mail(account, b"raw", &to(&["a@x.io"]), "Hi"), 0, 0).unwrap();
    assert!(!store.fail_outgoing(id, "connection reset", false).unwrap(), "only a claimed message is failed");
    assert!(store.claim_outgoing(id).unwrap());
    assert!(store.fail_outgoing(id, "connection reset", false).unwrap());
    let due = store.due_outgoing(account, 0).unwrap();
    assert_eq!((due[0].attempts, due[0].last_error.as_deref()), (1, Some("connection reset")));

    assert!(store.claim_outgoing(id).unwrap());
    assert!(store.fail_outgoing(id, "550 no such user", true).unwrap());
    assert!(store.due_outgoing(account, 0).unwrap().is_empty());
    let parked = &store.outbox(account).unwrap()[0];
    assert_eq!((parked.state, parked.attempts), (OutboxState::Failed, 2));
    assert!(store.cancel_outgoing(id).unwrap(), "a failed message can be discarded");
}

#[test]
fn a_connection_failure_before_the_claim_is_recorded_on_the_queued_message() {
    let (_dir, store, account) = fixture();
    let id = store.enqueue_outgoing(&mail(account, b"raw", &to(&["a@x.io"]), "Hi"), 0, 0).unwrap();
    assert!(store.defer_outgoing(id, "no route to host").unwrap());
    let due = store.due_outgoing(account, 0).unwrap();
    assert_eq!(
        (due[0].state, due[0].attempts, due[0].last_error.as_deref()),
        (OutboxState::Queued, 1, Some("no route to host"))
    );
    assert!(store.claim_outgoing(id).unwrap());
    assert!(!store.defer_outgoing(id, "late").unwrap(), "a message being sent is left alone");
}

#[test]
fn a_message_is_claimed_for_sending_once_and_then_cannot_be_cancelled_or_retried() {
    let (_dir, store, account) = fixture();
    let id = store.enqueue_outgoing(&mail(account, b"raw", &to(&["a@x.io"]), "Hi"), 0, 0).unwrap();
    // Two senders race for the same message: exactly one wins.
    let barrier = std::sync::Barrier::new(2);
    let wins: Vec<bool> = std::thread::scope(|scope| {
        let claimers: Vec<_> = (0..2)
            .map(|_| {
                scope.spawn(|| {
                    barrier.wait();
                    store.claim_outgoing(id).unwrap()
                })
            })
            .collect();
        claimers.into_iter().map(|claimer| claimer.join().unwrap()).collect()
    });
    assert_eq!(wins.iter().filter(|won| **won).count(), 1, "{wins:?}");

    let item = store.outgoing(id).unwrap().unwrap();
    assert_eq!(item.state, OutboxState::Sending);
    assert!(store.due_outgoing(account, 0).unwrap().is_empty(), "not handed to another pass");
    assert!(!store.cancel_outgoing(id).unwrap(), "too late to cancel");
    assert!(!store.retry_outgoing(id).unwrap());
    assert_eq!(store.waiting_outgoing().unwrap().len(), 1, "still listed as waiting");
}

#[test]
fn a_message_left_sending_is_recovered_as_possibly_delivered() {
    let (_dir, store, account) = fixture();
    let other_account = store.add_account("you@example.com", "You").unwrap();
    let id = store.enqueue_outgoing(&mail(account, b"raw", &to(&["a@x.io"]), "Hi"), 0, 0).unwrap();
    let queued = store.enqueue_outgoing(&mail(account, b"raw2", &to(&["a@x.io"]), "Later"), 0, 0).unwrap();
    let elsewhere = store.enqueue_outgoing(&mail(other_account, b"raw3", &to(&["a@x.io"]), "Else"), 0, 0).unwrap();
    let begun = store.enqueue_outgoing(&mail(account, b"raw4", &to(&["a@x.io"]), "Begun"), 0, 5).unwrap();
    assert!(!store.note_handed_over(id, 0).unwrap(), "only a claimed message");
    for claimed in [id, elsewhere, begun] {
        assert!(store.claim_outgoing(claimed).unwrap());
    }
    assert!(!store.note_handed_over(id, 1).unwrap(), "not by an earlier claim");
    assert!(store.note_handed_over(id, 0).unwrap());

    assert_eq!(store.recover_interrupted_outgoing(account).unwrap(), 1);
    let item = store.outgoing(id).unwrap().unwrap();
    assert_eq!((item.state, item.attempts), (OutboxState::Failed, 1));
    assert!(item.last_error.as_deref().unwrap().starts_with(MAY_HAVE_BEEN_DELIVERED), "{:?}", item.last_error);
    assert_eq!(store.due_outgoing(account, 0).unwrap().iter().map(|i| i.id).collect::<Vec<_>>(), vec![queued]);
    assert_eq!(store.outgoing(elsewhere).unwrap().unwrap().state, OutboxState::Sending, "other accounts untouched");
    assert!(!store.mark_outgoing_sent(id, true).unwrap(), "a late report of the lost send changes nothing");
    let item = store.outgoing(begun).unwrap().unwrap();
    assert_eq!((item.state, item.attempts, item.delivery_doubt()), (OutboxState::Queued, 1, None));
    assert!(store.claim_outgoing(begun).unwrap());
    assert!(!store.note_handed_over(begun, 0).unwrap(), "the claim before the crash is over");
    assert!(store.note_handed_over(begun, 1).unwrap());
    assert!(store.fail_outgoing(begun, "552 too big", true).unwrap(), "the server's answer settles it");
    assert_eq!(store.outgoing(begun).unwrap().unwrap().delivery_doubt(), None);
    assert_eq!(store.recover_interrupted_outgoing(account).unwrap(), 0);
}

/// Whether the server may have a message is a fact of its own: what later
/// attempts end with does not take it back, and their reason never hides it.
#[test]
fn a_message_in_doubt_stays_so_until_the_server_accepts_it() {
    let (_dir, store, account) = fixture();
    let id = store.enqueue_outgoing(&mail(account, b"raw", &to(&["a@x.io"]), "Hi"), 0, 0).unwrap();
    let item = || store.outgoing(id).unwrap().unwrap();
    assert!(!store.doubt_outgoing(id, "No answer.").unwrap(), "only a claimed message");
    assert!(store.claim_outgoing(id).unwrap());
    store.fail_outgoing(id, "451 later", false).unwrap();
    assert_eq!((item().last_error.as_deref(), item().delivery_doubt()), (Some("451 later"), None));

    assert!(store.claim_outgoing(id).unwrap());
    assert!(store.doubt_outgoing(id, "No answer.").unwrap());
    let doubt = Some(format!("{MAY_HAVE_BEEN_DELIVERED} No answer."));
    assert_eq!(
        (item().state, item().last_error, item().delivery_doubt()),
        (OutboxState::Failed, doubt.clone(), doubt.clone())
    );

    assert!(store.retry_outgoing(id).unwrap());
    assert_eq!((item().state, item().delivery_doubt()), (OutboxState::Queued, doubt));
    for (reason, permanent) in [("451 later", false), ("550 no such user", true)] {
        store.retry_outgoing(id).unwrap();
        assert!(store.claim_outgoing(id).unwrap());
        store.fail_outgoing(id, reason, permanent).unwrap();
        assert_eq!(item().delivery_doubt(), Some(format!("{MAY_HAVE_BEEN_DELIVERED} {reason}")));
        assert_eq!(item().last_error, item().delivery_doubt());
    }
    store.retry_outgoing(id).unwrap();
    store.defer_outgoing(id, "no connection").unwrap();
    assert_eq!(item().delivery_doubt(), Some(format!("{MAY_HAVE_BEEN_DELIVERED} no connection")));

    assert!(store.claim_outgoing(id).unwrap());
    assert!(store.mark_outgoing_sent(id, true).unwrap());
    assert_eq!((item().in_doubt, item().delivery_doubt()), (false, None));
}

/// The draft a message becomes. Inputs: its content and the signature the
/// message had after its original.
fn taken<'a>(content: &'a DraftContent, footer: Option<&'a str>) -> TakenDraft<'a> {
    TakenDraft { content, answers: None, signed: None, footer, sent_copies: &[] }
}

/// A draft with one attachment.
fn draft_content(account: AccountId) -> DraftContent {
    DraftContent {
        account,
        from: None,
        to: to(&["a@x.io"]),
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Hi".into(),
        markdown: "Hello".into(),
        in_reply_to: None,
        quoted: None,
        attachments: vec![DraftAttachment {
            filename: "a.txt".into(),
            mime: "text/plain".into(),
            inline_cid: None,
            reduce_file_size: false,
            data: b"attached bytes".to_vec(),
        }],
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

#[test]
fn queuing_a_saved_draft_deletes_it_in_the_same_step() {
    let (_dir, store, account) = fixture();
    let draft = store.save_draft(None, &draft_content(account), 1).unwrap();
    let id =
        store.enqueue_outgoing_replacing(&mail(account, b"raw", &to(&["a@x.io"]), "Hi"), Some(draft), 0, 0).unwrap();
    assert!(store.drafts().unwrap().is_empty());
    assert!(matches!(store.draft(draft), Err(StoreError::NotFound(_))));
    assert_eq!(store.outgoing(id).unwrap().unwrap().state, OutboxState::Queued);

    // Nothing is queued when it cannot be (no recipients); the draft stays.
    let kept = store.save_draft(None, &draft_content(account), 2).unwrap();
    assert!(store.enqueue_outgoing_replacing(&mail(account, b"raw", &[], "Hi"), Some(kept), 0, 0).is_err());
    assert_eq!(store.drafts().unwrap().len(), 1);
    // A queue into a missing account fails as a whole too.
    let missing = AccountId(account.0 + 100);
    assert!(store
        .enqueue_outgoing_replacing(&mail(missing, b"raw", &to(&["a@x.io"]), "Hi"), Some(kept), 0, 0)
        .is_err());
    assert_eq!(store.drafts().unwrap().len(), 1);
    assert_eq!(store.outbox(account).unwrap().len(), 1);
}

#[test]
fn a_waiting_message_becomes_a_draft_in_one_step_but_not_while_it_is_sent() {
    let (_dir, store, account) = fixture();
    let id = store.enqueue_outgoing(&mail(account, b"raw", &to(&["a@x.io"]), "Hi"), 0, 0).unwrap();
    assert!(store.claim_outgoing(id).unwrap());
    assert_eq!(store.take_outgoing_as_draft(id, &taken(&draft_content(account), None), 1).unwrap(), None);
    assert!(store.drafts().unwrap().is_empty(), "no draft is left behind");
    assert_eq!(store.outgoing(id).unwrap().unwrap().state, OutboxState::Sending);

    let waiting = store.enqueue_outgoing(&mail(account, b"raw2", &to(&["a@x.io"]), "Hi"), 0, 0).unwrap();
    let draft =
        store.take_outgoing_as_draft(waiting, &taken(&draft_content(account), None), 1).unwrap().expect("taken");
    assert_eq!(store.draft(draft).unwrap().attachments[0].data, b"attached bytes");
    assert_eq!(store.outgoing(waiting).unwrap(), None);
    assert_eq!(store.take_outgoing_as_draft(waiting, &taken(&draft_content(account), None), 1).unwrap(), None);
    assert_eq!(store.drafts().unwrap().len(), 1);
}

#[test]
fn mail_without_recipients_is_refused() {
    let (_dir, store, account) = fixture();
    assert!(matches!(store.enqueue_outgoing(&mail(account, b"raw", &[], "Hi"), 0, 0), Err(StoreError::NotFound(_))));
}

#[test]
fn smtp_settings_are_stored() {
    let (_dir, store, account) = fixture();
    assert_eq!(store.account(account).unwrap().smtp, None);
    store.set_smtp_server(account, "smtp.example.com", 465).unwrap();
    assert_eq!(store.account(account).unwrap().smtp, Some(("smtp.example.com".to_string(), 465)));
    assert_eq!(store.account(account).unwrap().signature, "");
    assert_eq!(store.account(account).unwrap().auth, rimu_store::AuthKind::Password);
    store.set_account_auth(account, rimu_store::AuthKind::Google).unwrap();
    assert_eq!(store.account(account).unwrap().auth, rimu_store::AuthKind::Google);
    // Every kind is stored under its own name and read back.
    for kind in rimu_store::AuthKind::ALL {
        store.set_account_auth(account, kind).unwrap();
        assert_eq!(store.account(account).unwrap().auth, kind);
        assert_eq!(rimu_store::AuthKind::parse(kind.as_str()).unwrap(), kind);
    }
    assert_eq!(rimu_store::AuthKind::Microsoft.as_str(), "microsoft");
    store.set_signature(account, "Best,\nMe").unwrap();
    assert_eq!(store.account(account).unwrap().signature, "Best,\nMe");
}

#[test]
fn signature_options_start_as_sign_everything_after_the_text_and_are_stored() {
    use rimu_store::{MailKind, SignatureOptions, SignaturePlacement};
    let (_dir, store, account) = fixture();
    let options = store.account(account).unwrap().signature_options;
    assert_eq!(options, SignatureOptions::default());
    assert_eq!(options.placement, SignaturePlacement::AfterText);
    assert!(MailKind::ALL.into_iter().all(|kind| options.signs(kind)));

    let chosen =
        SignatureOptions { on_new: true, on_replies: false, on_forwards: true, placement: SignaturePlacement::AtEnd };
    store.set_signature_options(account, &chosen).unwrap();
    assert_eq!(store.account(account).unwrap().signature_options, chosen);
    assert_eq!(store.accounts().unwrap()[0].signature_options, chosen);
    let signed: Vec<bool> = MailKind::ALL.into_iter().map(|kind| chosen.signs(kind)).collect();
    assert_eq!(signed, [true, false, true]);

    let missing = rimu_store::AccountId(account.0 + 100);
    assert!(matches!(store.set_signature_options(missing, &chosen), Err(StoreError::NotFound(_))));
}

/// The directory a stored file with these bytes lives in.
///
/// Inputs: the store directory and the bytes. Returns `messages/ab/cd`.
fn blob_dir(store_dir: &std::path::Path, bytes: &[u8]) -> std::path::PathBuf {
    let hex = rimu_store::ContentHash::of(bytes).to_hex();
    store_dir.join("messages").join(&hex[0..2]).join(&hex[2..4])
}

/// Make a directory read-only (so the files in it cannot be deleted) or
/// writable again.
///
/// Inputs: the directory and whether it may be written. Panics on failure.
fn set_writable(dir: &std::path::Path, writable: bool) {
    use std::os::unix::fs::PermissionsExt;
    let mode = if writable { 0o700 } else { 0o500 };
    std::fs::set_permissions(dir, std::fs::Permissions::from_mode(mode)).unwrap();
}

/// Once the step that queues a message, cancels it or deletes a draft has
/// committed, a file that cannot be deleted afterwards does not turn it
/// into an error: the caller would otherwise try again and queue the
/// message twice. The file just stays behind.
#[test]
fn a_cleanup_failure_after_the_commit_does_not_undo_the_reported_outcome() {
    let (dir, store, account) = fixture();
    let attachment_dir = blob_dir(dir.path(), b"attached bytes");
    let raw = b"queued once, whatever the cleanup does";
    assert_ne!(blob_dir(dir.path(), raw), attachment_dir, "the files are in different directories");

    let draft = store.save_draft(None, &draft_content(account), 1).unwrap();
    set_writable(&attachment_dir, false);
    let queued = store.enqueue_outgoing_replacing(&mail(account, raw, &to(&["a@x.io"]), "Hi"), Some(draft), 0, 60);
    set_writable(&attachment_dir, true);
    let id = queued.expect("the message is queued although its draft's file could not be deleted");
    assert_eq!(store.outbox(account).unwrap().len(), 1);
    assert!(store.drafts().unwrap().is_empty());
    assert!(attachment_dir.read_dir().unwrap().next().is_some(), "the unused file is left behind");

    let raw_dir = blob_dir(dir.path(), raw);
    set_writable(&raw_dir, false);
    let cancelled = store.cancel_outgoing(id);
    set_writable(&raw_dir, true);
    assert!(cancelled.expect("the message is cancelled although its file could not be deleted"));
    assert!(store.outbox(account).unwrap().is_empty());

    let draft = store.save_draft(None, &draft_content(account), 2).unwrap();
    set_writable(&attachment_dir, false);
    let deleted = store.delete_draft(draft);
    set_writable(&attachment_dir, true);
    assert!(deleted.expect("the draft is deleted although its file could not be deleted"));
    assert!(store.drafts().unwrap().is_empty());
}

#[test]
fn a_scheduled_message_waits_for_its_time_and_is_marked_until_claimed() {
    let (_dir, store, account) = fixture();
    let draft = store.save_draft(None, &draft_content(account), 1).unwrap();
    let later = store
        .enqueue_outgoing_scheduled(&mail(account, b"later", &to(&["a@x.io"]), "Later"), Some(draft), 100, 5_000)
        .unwrap();
    assert!(store.draft(draft).is_err(), "the saved draft goes in the same step");
    let undoable = store.enqueue_outgoing(&mail(account, b"soon", &to(&["a@x.io"]), "Soon"), 100, 10).unwrap();
    let item = store.outgoing(later).unwrap().unwrap();
    assert_eq!((item.state, item.not_before, item.queued_at, item.scheduled), (OutboxState::Queued, 5_000, 100, true));
    assert!(!store.outgoing(undoable).unwrap().unwrap().scheduled, "inside its undo delay only");

    assert_eq!(store.next_outgoing_due(100).unwrap(), Some(110));
    assert_eq!(store.next_outgoing_due(110).unwrap(), Some(5_000), "due ones do not count");
    assert!(store.due_outgoing(account, 4_999).unwrap().iter().all(|i| i.id != later), "not sent early");
    // Time passed (the app was closed): due on the next look.
    let due: Vec<_> = store.due_outgoing(account, 90_000).unwrap().into_iter().map(|i| i.id).collect();
    assert_eq!(due, vec![later, undoable]);

    assert!(store.claim_outgoing(later).unwrap());
    assert!(!store.outgoing(later).unwrap().unwrap().scheduled, "its time has come");
    assert!(store.fail_outgoing(later, "mailbox full", true).unwrap());
    let failed = store.outgoing(later).unwrap().unwrap();
    assert_eq!((failed.state, failed.scheduled), (OutboxState::Failed, false), "fails as any other");
    assert!(!store.send_outgoing_now(later).unwrap(), "a failed message is retried, not sent now");
    assert!(store.retry_outgoing(later).unwrap());
    assert_eq!(store.due_outgoing(account, 0).unwrap()[0].id, later);
}

#[test]
fn a_scheduled_message_can_be_sent_now_edited_or_cancelled() {
    let (_dir, store, account) = fixture();
    let schedule = |raw: &'static [u8]| {
        store.enqueue_outgoing_scheduled(&mail(account, raw, &to(&["a@x.io"]), "Later"), None, 100, 5_000).unwrap()
    };
    let now = schedule(b"one");
    assert!(store.send_outgoing_now(now).unwrap());
    let item = store.outgoing(now).unwrap().unwrap();
    assert_eq!((item.not_before, item.scheduled, item.state), (0, false, OutboxState::Queued));
    assert_eq!(store.due_outgoing(account, 100).unwrap()[0].id, now);
    assert_eq!(store.next_outgoing_due(100).unwrap(), None);
    assert!(store.claim_outgoing(now).unwrap());
    assert!(!store.send_outgoing_now(now).unwrap(), "being sent");

    let edited = schedule(b"two");
    assert!(store.take_outgoing_as_draft(edited, &taken(&draft_content(account), None), 200).unwrap().is_some());
    assert!(store.outgoing(edited).unwrap().is_none());

    let cancelled = schedule(b"three");
    assert!(store.cancel_outgoing(cancelled).unwrap());
    assert!(store.outgoing(cancelled).unwrap().is_none());
    assert!(!store.send_outgoing_now(cancelled).unwrap(), "gone");

    let past =
        store.enqueue_outgoing_scheduled(&mail(account, b"four", &to(&["a@x.io"]), "Past"), None, 100, 50).unwrap();
    assert!(store.due_outgoing(account, 100).unwrap().iter().any(|i| i.id == past), "a time in the past is due now");
}

/// A message built from one version of a saved draft is queued, and the
/// draft deleted, only while the draft is still at that version: a draft
/// saved again meanwhile stays, with nothing queued.
#[test]
fn a_message_is_queued_from_the_version_of_the_draft_it_was_built_from() {
    let (_dir, store, account) = fixture();
    let rcpt = to(&["a@x.io"]);
    let draft = store.save_draft(None, &draft_content(account), 1).unwrap();
    let read = store.draft_version(draft).unwrap().expect("the draft");
    assert_eq!(read.content, draft_content(account));
    assert_eq!((read.cancelled_sign, read.cancelled_footer.clone(), read.forward_of), (None, None, None));

    // Saved again after it was read, with other text.
    let newer = DraftContent { markdown: "Hello again".into(), ..draft_content(account) };
    store.save_draft(Some(draft), &newer, 2).unwrap();
    let stale = mail(account, b"built from the first version", &rcpt, "Hi");
    assert_eq!(store.enqueue_outgoing_replacing_version(&stale, draft, (read.revision, None), 3, 0).unwrap(), None);
    assert!(store.outbox(account).unwrap().is_empty(), "nothing is queued");
    assert_eq!(store.draft(draft).unwrap(), newer, "the newer draft stays");

    // A save that changes nothing moves the draft on as well.
    let current = store.draft_version(draft).unwrap().expect("the draft");
    assert_ne!(current.revision, read.revision);
    store.save_draft(Some(draft), &newer, 4).unwrap();
    assert_eq!(store.enqueue_outgoing_replacing_version(&stale, draft, (current.revision, None), 5, 0).unwrap(), None);

    // Linked to a message as a forward after it was read: a link that
    // changes is a new version of the draft, one set to what it was is
    // not, and the message built before the change is not queued either.
    let current = store.draft_version(draft).unwrap().expect("the draft");
    let original = store_message(&store, account);
    store.set_draft_forward_of(draft, None).unwrap();
    assert_eq!(store.draft_version(draft).unwrap().expect("the draft").revision, current.revision);
    store.set_draft_forward_of(draft, Some(original)).unwrap();
    let linked = store.draft_version(draft).unwrap().expect("the draft");
    assert_eq!(linked.revision, current.revision + 1);
    assert_eq!(store.enqueue_outgoing_replacing_version(&stale, draft, (current.revision, None), 5, 0).unwrap(), None);
    // The revision alone is not taken for the version either.
    assert_eq!(store.enqueue_outgoing_replacing_version(&stale, draft, (linked.revision, None), 5, 0).unwrap(), None);
    store.set_draft_forward_of(draft, None).unwrap();
    assert_eq!(
        store.enqueue_outgoing_replacing_version(&stale, draft, (linked.revision, Some(original)), 5, 0).unwrap(),
        None
    );
    assert!(store.outbox(account).unwrap().is_empty(), "nothing is queued");

    // At the version it was read at: queued, and the draft is gone.
    let current = store.draft_version(draft).unwrap().expect("the draft");
    let fresh = mail(account, b"built from the last version", &rcpt, "Hi");
    let id = store
        .enqueue_outgoing_replacing_version(&fresh, draft, (current.revision, None), 6, 0)
        .unwrap()
        .expect("queued");
    assert_eq!(store.outgoing_raw(id).unwrap(), b"built from the last version");
    assert_eq!(store.draft_version(draft).unwrap(), None);
    // A draft that is gone holds no version to queue from.
    assert_eq!(store.enqueue_outgoing_replacing_version(&fresh, draft, (current.revision, None), 7, 0).unwrap(), None);
    assert_eq!(store.outbox(account).unwrap().len(), 1);
}

/// The signature a message was built with stays with it in the outbox
/// and, once the message is cancelled, with its draft, as one version
/// with the draft's content.
#[test]
fn the_signature_a_message_was_built_with_is_kept_with_it() {
    let (_dir, store, account) = fixture();
    let rcpt = to(&["a@x.io"]);
    for footer in [None, Some(""), Some("-- \nReader")] {
        let message = NewOutgoing { footer, ..mail(account, b"queued", &rcpt, "Hi") };
        let id = store.enqueue_outgoing(&message, 0, 600).unwrap();
        assert_eq!(store.outgoing_footer(id).unwrap().as_deref(), footer);
        let draft = store.take_outgoing_as_draft(id, &taken(&draft_content(account), footer), 1).unwrap().unwrap();
        let version = store.draft_version(draft).unwrap().expect("the draft");
        assert_eq!(version.cancelled_footer.as_deref(), footer);
        assert_eq!(version.cancelled_sign, Some(None), "queued unsigned");
        assert!(store.delete_draft(draft).unwrap());
    }
}

/// A stored message of the account, for a draft to be linked to.
///
/// Inputs: the store and the account. Returns the message's id.
fn store_message(store: &Store, account: AccountId) -> rimu_model::DocId {
    use rimu_store::{Flags, Location, MailboxRole};
    let inbox = store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    let parsed = rimu_model::ParsedMessage { message_id: "a@x".into(), ..Default::default() };
    store.ingest(&location, b"anna's mail", &parsed).unwrap().doc_id
}
