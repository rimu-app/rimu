//! An account's "Sign outgoing mail" choice and what a queued message
//! still waits for.

use rimu_store::{AccountId, NewOutgoing, OutgoingSigning, Store, StoreError};

/// A store with one account.
fn fixture() -> (tempfile::TempDir, Store, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    let account = store.add_account("me@example.com", "Me").unwrap();
    (dir, store, account)
}

/// An outgoing message from the test account.
fn mail<'a>(
    account: AccountId,
    raw: &'a [u8],
    rcpt_to: &'a [String],
    sign: Option<OutgoingSigning>,
) -> NewOutgoing<'a> {
    NewOutgoing {
        account,
        raw,
        mail_from: "me@example.com",
        rcpt_to,
        subject: "Hi",
        thread_anchor: None,
        preview: "",
        encrypt: None,
        sign,
        footer: None,
        marks: None,
        files: &[],
    }
}

#[test]
fn every_way_round_trips() {
    for way in OutgoingSigning::ALL {
        assert_eq!(OutgoingSigning::parse(way.as_str()).unwrap(), way);
    }
    assert!(OutgoingSigning::parse("rot13").is_err());
}

#[test]
fn an_account_signs_nothing_until_it_is_told_to() {
    let (_dir, store, account) = fixture();
    assert_eq!(store.sign_outgoing(account).unwrap(), None);
    for way in OutgoingSigning::ALL {
        store.set_sign_outgoing(account, Some(way)).unwrap();
        assert_eq!(store.sign_outgoing(account).unwrap(), Some(way));
    }
    store.set_sign_outgoing(account, None).unwrap();
    assert_eq!(store.sign_outgoing(account).unwrap(), None);
    let nobody = AccountId(account.0 + 100);
    assert!(matches!(store.sign_outgoing(nobody), Err(StoreError::NotFound(_))));
    assert!(matches!(store.set_sign_outgoing(nobody, None), Err(StoreError::NotFound(_))));
}

#[test]
fn a_queued_message_waits_for_its_signature_once() {
    let (_dir, store, account) = fixture();
    let rcpt = vec!["you@example.com".to_string()];
    let plain = store.enqueue_outgoing(&mail(account, b"Subject: a\r\n\r\nplain", &rcpt, None), 100, 0).unwrap();
    let id = store
        .enqueue_outgoing(&mail(account, b"Subject: b\r\n\r\nto sign", &rcpt, Some(OutgoingSigning::Smime)), 100, 0)
        .unwrap();
    assert_eq!(store.outgoing_signing(plain).unwrap(), None);
    assert_eq!(store.outgoing_signing(id).unwrap(), Some(OutgoingSigning::Smime));

    // Only a message being sent is replaced.
    assert!(!store.replace_outgoing_signed(id, b"signed").unwrap());
    assert_eq!(store.outgoing_raw(id).unwrap(), b"Subject: b\r\n\r\nto sign");
    assert_eq!(store.outgoing_signing(id).unwrap(), Some(OutgoingSigning::Smime));

    assert!(store.claim_outgoing(id).unwrap());
    assert!(store.replace_outgoing_signed(id, b"signed").unwrap());
    assert_eq!(store.outgoing_raw(id).unwrap(), b"signed");
    assert_eq!(store.outgoing_signing(id).unwrap(), None, "signed already");

    // A deferred message that is tried again is still signed once.
    assert!(store.fail_outgoing(id, "try later", false).unwrap());
    assert_eq!(store.outgoing_signing(id).unwrap(), None);
    assert_eq!(store.outgoing_raw(id).unwrap(), b"signed");
}
