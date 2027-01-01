//! What removing an account says about the mail that waited to go out.

use std::time::Duration;

use rimu_core::{Core, Draft, OutgoingAttachment};
use rimu_model::Address;
use rimu_store::{AccountId, DraftContent, OutboxId, MAY_HAVE_BEEN_DELIVERED, NO_ACCOUNT};

/// An open core with two accounts, and the first one.
fn core() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("gleb@example.org", "Gleb").unwrap();
    core.store().add_account("other@example.org", "Other").unwrap();
    (dir, core, account)
}

/// Queue a message with a file. Returns its entry.
fn queue(core: &Core, account: AccountId, subject: &str) -> OutboxId {
    let address = |email: &str| vec![Address { name: None, email: Some(email.into()) }];
    let draft = Draft {
        account,
        from: None,
        to: address("ann@example.com"),
        cc: Vec::new(),
        bcc: address("eve@example.com"),
        subject: subject.into(),
        markdown: format!("Body of {subject}"),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: vec![OutgoingAttachment {
            filename: "notes.txt".into(),
            mime: "text/plain".into(),
            data: b"notes".to_vec(),
            inline_cid: None,
        }],
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    core.send(&draft, Duration::from_secs(60)).unwrap()
}

/// Every state a message in the outbox can be in: what surely was not sent
/// comes back whole, what the server may have is named with its reason, and
/// what it accepted is neither.
#[test]
fn every_message_of_the_outbox_is_accounted_for() {
    let (_dir, core, account) = core();
    let store = core.store();
    let waiting = queue(&core, account, "Waiting");
    let scheduled = queue(&core, account, "Scheduled");
    let deferred = queue(&core, account, "Deferred");
    store.claim_outgoing(deferred).unwrap();
    store.fail_outgoing(deferred, "Try later", false).unwrap();
    let refused = queue(&core, account, "Refused");
    store.claim_outgoing(refused).unwrap();
    store.fail_outgoing(refused, "No such user", true).unwrap();
    let doubtful = queue(&core, account, "Doubtful");
    store.claim_outgoing(doubtful).unwrap();
    store.doubt_outgoing(doubtful, "No answer.").unwrap();
    let sending = queue(&core, account, "Sending");
    store.claim_outgoing(sending).unwrap();
    store.note_handed_over(sending, 0).unwrap();
    let begun = queue(&core, account, "Begun");
    store.claim_outgoing(begun).unwrap();
    let sent = queue(&core, account, "Sent");
    store.claim_outgoing(sent).unwrap();
    store.mark_outgoing_sent(sent, true).unwrap();
    let others = store.accounts().unwrap()[1].id;
    let kept = queue(&core, others, "Of the other account");

    let removed = core.remove_account_with_outgoing(account).unwrap();
    let ids: Vec<OutboxId> = removed.unsent.iter().map(|message| message.outbox).collect();
    assert_eq!(ids, [waiting, scheduled, deferred, refused, begun]);
    for draft in removed.unsent.iter().map(|message| &message.content) {
        assert!(draft.markdown.contains(&format!("Body of {}", draft.subject)), "{draft:?}");
        assert_eq!((draft.to.as_slice(), draft.bcc.len()), (&["ann@example.com".to_string()][..], 1));
        assert_eq!(
            (draft.attachments[0].filename.as_str(), draft.attachments[0].data.as_slice()),
            ("notes.txt", &b"notes"[..])
        );
    }
    let named: Vec<(OutboxId, &str)> = removed.undelivered.iter().map(|m| (m.id, m.subject.as_str())).collect();
    assert_eq!(named, [(doubtful, "Doubtful"), (sending, "Sending")]);
    assert!(removed.undelivered.iter().all(|m| m.error.starts_with(MAY_HAVE_BEEN_DELIVERED)));
    assert!(store.outgoing(kept).unwrap().is_some());
    assert_eq!(store.drafts().unwrap().len(), 0, "no account has them");
    let left: Vec<_> = store.left_drafts().unwrap().into_iter().map(|left| (left.id, left.content)).collect();
    let unsent = removed.unsent.into_iter();
    let expected: Vec<_> =
        unsent.map(|m| (m.draft, DraftContent { account: NO_ACCOUNT, from: None, ..m.content })).collect();
    assert_eq!(left, expected);
}

/// A message whose stored file is gone does not keep the account, and is named.
#[test]
fn a_message_that_cannot_be_read_is_named() {
    let (dir, core, account) = core();
    let id = queue(&core, account, "Unreadable");
    let mut files = vec![dir.path().join("store").join("messages")];
    while let Some(path) = files.pop() {
        if path.is_dir() {
            files.extend(std::fs::read_dir(&path).unwrap().map(|entry| entry.unwrap().path()));
        } else {
            std::fs::remove_file(path).unwrap();
        }
    }
    let removed = core.remove_account_with_outgoing(account).unwrap();
    assert!(removed.unsent.is_empty());
    assert_eq!((removed.undelivered[0].id, removed.undelivered[0].subject.as_str()), (id, "Unreadable"));
    assert!(core.store().account(account).is_err());
}

/// The saved drafts that do not go, and the messages that were not sent, are
/// there again after the program ended right after the removal, and one that
/// is saved in another account then is in that account only.
#[test]
fn what_was_kept_is_there_after_a_restart() {
    let (dir, core, account) = core();
    let other = core.store().accounts().unwrap()[1].id;
    let content = |account, subject: &str| DraftContent {
        account,
        from: None,
        to: vec!["ann@example.com".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: subject.into(),
        markdown: "Words".into(),
        in_reply_to: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let open = core.save_draft(None, &content(account, "Open"), 1).unwrap();
    core.save_draft(None, &content(account, "Closed"), 1).unwrap();
    queue(&core, account, "Waiting");
    let going = core.store().drafts_going_with(account, &[open], &[]).unwrap();
    let removed = core.remove_account_keeping(account, Some(&going)).unwrap();
    assert_eq!((removed.drafts.as_slice(), removed.unsent.len()), (&[open][..], 1));
    drop(core);

    let core = Core::open(dir.path()).unwrap();
    let subjects = || -> Vec<String> {
        core.store().left_drafts().unwrap().into_iter().map(|draft| draft.content.subject).collect()
    };
    assert_eq!(subjects(), ["Open", "Waiting"]);
    core.save_draft(Some(open), &content(other, "Open"), 2).unwrap();
    assert_eq!(subjects(), ["Waiting"]);
    assert_eq!(
        core.drafts().unwrap().into_iter().map(|draft| (draft.account, draft.subject)).collect::<Vec<_>>(),
        [(other, "Open".to_string())]
    );
}
