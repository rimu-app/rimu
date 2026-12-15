//! "Send Later": a draft queued for a time the user chose, sent then, and
//! still taken back, cancelled or sent at once like any queued message.

use rimu_core::{Core, CoreError, Draft};
use rimu_mime::{no_extract, parse_message};
use rimu_model::Address;
use rimu_store::{AccountId, DraftContent, OutboxState};

/// A core with one account.
fn fixture() -> (tempfile::TempDir, Core, AccountId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    (dir, core, account)
}

/// A draft to Anna with a subject.
fn draft(account: AccountId, subject: &str) -> Draft {
    Draft {
        account,
        from: None,
        to: vec![Address { name: None, email: Some("anna@x.org".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: subject.into(),
        markdown: "See you **then**.".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        adds_signature: None,
    }
}

/// The `Date` of a queued message, Unix seconds.
fn date_of(core: &Core, id: rimu_store::OutboxId) -> Option<i64> {
    parse_message(&core.store().outgoing_raw(id).unwrap(), &no_extract).unwrap().date
}

#[test]
fn a_scheduled_draft_waits_for_its_time_marked_and_dated_then() {
    let (_dir, core, account) = fixture();
    let saved = core
        .store()
        .save_draft(
            None,
            &DraftContent {
                account,
                from: None,
                to: vec!["anna@x.org".into()],
                cc: Vec::new(),
                bcc: Vec::new(),
                subject: "Later".into(),
                markdown: "See you then.".into(),
                in_reply_to: None,
                quoted: None,
                attachments: Vec::new(),
                adds_signature: None,
            },
            1,
        )
        .unwrap();
    let id = core.send_at(&draft(account, "Later"), Some(saved), 1_900_000_000, 1_800_000_000).unwrap();
    assert!(core.store().draft(saved).is_err(), "the saved draft is gone in the same step");
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!((item.state, item.scheduled, item.not_before), (OutboxState::Queued, true, 1_900_000_000));
    assert_eq!(item.queued_at, 1_800_000_000);
    assert_eq!(date_of(&core, id), Some(1_900_000_000), "dated with its send time");
    assert_eq!(core.next_outgoing_due(1_800_000_000).unwrap(), Some(1_900_000_000));
    assert!(core.store().due_outgoing(account, 1_899_999_999).unwrap().is_empty());
    assert_eq!(core.store().due_outgoing(account, 1_900_000_000).unwrap()[0].id, id);

    assert!(matches!(
        core.send_at(&Draft { to: Vec::new(), ..draft(account, "Nobody") }, None, 0, 0),
        Err(CoreError::NoRecipients)
    ));
}

#[test]
fn a_time_in_the_past_is_due_at_once_and_dated_now() {
    let (_dir, core, account) = fixture();
    let id = core.send_at(&draft(account, "Past"), None, 1_000, 1_800_000_000).unwrap();
    assert_eq!(core.store().due_outgoing(account, 1_800_000_000).unwrap()[0].id, id);
    assert_eq!(date_of(&core, id), Some(1_800_000_000));
    assert_eq!(core.next_outgoing_due(1_800_000_000).unwrap(), None);
}

#[test]
fn a_scheduled_message_can_be_sent_now_edited_or_cancelled() {
    let (_dir, core, account) = fixture();
    let now = 1_800_000_000;
    let at = now + 3_600;

    let sent_now = core.send_at(&draft(account, "Now"), None, at, now).unwrap();
    assert!(core.send_now(sent_now).unwrap());
    let item = core.store().outgoing(sent_now).unwrap().unwrap();
    assert_eq!((item.scheduled, item.state), (false, OutboxState::Queued));
    assert_eq!(core.store().due_outgoing(account, now).unwrap()[0].id, sent_now);

    let edited = core.send_at(&draft(account, "Edit me"), None, at, now).unwrap();
    let back = core.outgoing_to_draft(edited).unwrap().expect("taken back as a draft");
    assert_eq!(core.store().draft(back).unwrap().subject, "Edit me");
    assert!(core.store().outgoing(edited).unwrap().is_none());
    assert!(!core.send_now(edited).unwrap(), "gone");

    let cancelled = core.send_at(&draft(account, "Cancel me"), None, at, now).unwrap();
    assert!(core.cancel_send(cancelled).unwrap());
    assert!(core.store().outgoing(cancelled).unwrap().is_none());
    assert_eq!(core.next_outgoing_due(now).unwrap(), None);
}

#[test]
fn a_failed_scheduled_message_reads_as_any_failed_one() {
    let (_dir, core, account) = fixture();
    let id = core.send_at(&draft(account, "Fails"), None, 100, 50).unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());
    assert!(core.store().fail_outgoing(id, "550 no such user", true).unwrap());
    let item = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!((item.state, item.scheduled), (OutboxState::Failed, false));
    assert!(!core.send_now(id).unwrap(), "Retry, not Send now");
    assert!(core.store().retry_outgoing(id).unwrap());
    assert_eq!(core.store().outgoing(id).unwrap().unwrap().state, OutboxState::Queued);
}
