//! Integration tests for the outbox.

use rimu_store::{AccountId, NewOutgoing, OutboxState, Store, StoreError};

/// A store with one account.
fn fixture() -> (tempfile::TempDir, Store, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    (dir, store, account)
}

/// An outgoing message from the test account.
fn mail<'a>(account: AccountId, raw: &'a [u8], rcpt_to: &'a [String], subject: &'a str) -> NewOutgoing<'a> {
    NewOutgoing { account, raw, mail_from: "me@example.com", rcpt_to, subject, thread_anchor: None, preview: "" }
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
    store.mark_outgoing_sent(gmail_like, false).unwrap();
    assert!(store.outbox(account).unwrap().is_empty());

    let other = store.enqueue_outgoing(&mail(account, b"two", &to(&["a@x.io"]), "Two"), 0, 0).unwrap();
    store.mark_outgoing_sent(other, true).unwrap();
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
    store.fail_outgoing(id, "connection reset", false).unwrap();
    let due = store.due_outgoing(account, 0).unwrap();
    assert_eq!((due[0].attempts, due[0].last_error.as_deref()), (1, Some("connection reset")));

    store.fail_outgoing(id, "550 no such user", true).unwrap();
    assert!(store.due_outgoing(account, 0).unwrap().is_empty());
    let parked = &store.outbox(account).unwrap()[0];
    assert_eq!((parked.state, parked.attempts), (OutboxState::Failed, 2));
    assert!(store.cancel_outgoing(id).unwrap(), "a failed message can be discarded");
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
