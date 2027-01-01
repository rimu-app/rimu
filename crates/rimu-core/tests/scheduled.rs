//! "Send Later": a draft queued for a time the user chose, sent then, and
//! still taken back, cancelled or sent at once like any queued message.

use std::io::Write;
use std::path::{Path, PathBuf};

use rimu_core::{Core, CoreError, Draft, OutgoingAttachment};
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
        encrypt: false,
        may_hold_original: false,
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
                encrypt: false,
                may_hold_original: false,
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

/// What a read of a queued message, or of a part of it, gives.
type Shown = Result<Option<Vec<u8>>, CoreError>;

/// Reads a queued message, or a part of it, to show it.
type Show = fn(&Core, rimu_store::OutboxId) -> Shown;

/// The reads that show a queued message: its text, an inline image and an
/// attachment.
const SHOWN: [(&str, Show); 3] = [
    ("the view", |core, id| Ok(core.outgoing_view(id)?.map(|view| view.document.into_bytes()))),
    ("an inline image", |core, id| Ok(core.outgoing_inline_image(id, "c1")?.map(|image| image.data))),
    ("an attachment", |core, id| Ok(core.outgoing_attachment(id, 0)?.map(|file| file.data))),
];

/// The one file under a directory.
fn only_file(dir: &Path) -> PathBuf {
    let entries: Vec<PathBuf> = std::fs::read_dir(dir).unwrap().map(|entry| entry.unwrap().path()).collect();
    assert_eq!(entries.len(), 1, "{entries:?}");
    if entries[0].is_dir() {
        only_file(&entries[0])
    } else {
        entries[0].clone()
    }
}

/// Show a scheduled message while it is dated for sending, which replaces
/// its file after the read has looked up the old one.
///
/// The old file is a named pipe, so the read stops when it opens it, and
/// what the pipe gives is no message.
///
/// Inputs: the read, and whether the new file is lost too. Returns what
/// it gave before, and what it gives meanwhile.
fn shown_while_dated(show: Show, new_file_is_lost: bool) -> (Option<Vec<u8>>, Shown) {
    let (dir, core, account) = fixture();
    let file = |filename: &str, mime: &str, data: &[u8], inline_cid: Option<&str>| OutgoingAttachment {
        filename: filename.into(),
        mime: mime.into(),
        data: data.to_vec(),
        inline_cid: inline_cid.map(Into::into),
    };
    let message = Draft {
        markdown: "See ![chart](cid:c1).".into(),
        attachments: vec![
            file("menu.txt", "text/plain", b"margherita", None),
            file("c.png", "image/png", &[1, 2, 3], Some("c1")),
        ],
        ..draft(account, "Later")
    };
    let id = core.send_at(&message, None, 2_000_000_000, 1_000).unwrap();
    let before = show(&core, id).unwrap();
    let raw = core.store().outgoing_raw(id).unwrap();
    assert!(core.send_now(id).unwrap());
    assert!(core.store().claim_outgoing(id).unwrap());

    let messages = dir.path().join("store").join("messages");
    let old = only_file(&messages);
    std::fs::remove_file(&old).unwrap();
    assert!(std::process::Command::new("mkfifo").arg(&old).status().unwrap().success());
    let meanwhile = std::thread::scope(|scope| {
        let reading = scope.spawn(|| show(&core, id));
        // Opens once the read has the old file open.
        let mut pipe = std::fs::OpenOptions::new().write(true).open(&old).unwrap();
        assert!(core.date_for_sending(id, &raw, 1_900_000_000).unwrap().is_some());
        assert!(!old.exists(), "the old file is gone");
        if new_file_is_lost {
            std::fs::remove_dir_all(&messages).unwrap();
        }
        pipe.write_all(b"no message").unwrap();
        drop(pipe);
        reading.join().unwrap()
    });
    (before, meanwhile)
}

/// A message is shown while it is dated for sending: the read goes on
/// with the new file.
#[test]
fn a_message_can_be_shown_while_it_is_dated() {
    for (what, show) in SHOWN {
        let (before, meanwhile) = shown_while_dated(show, false);
        assert!(before.is_some(), "{what}");
        assert_eq!(meanwhile.unwrap(), before, "{what}");
    }
}

/// The new file cannot be read either: that is a failure.
#[test]
fn a_message_whose_file_is_lost_cannot_be_shown() {
    for (what, show) in SHOWN {
        let (_, meanwhile) = shown_while_dated(show, true);
        assert!(matches!(meanwhile, Err(CoreError::Store(_))), "{what}: {meanwhile:?}");
    }
}
