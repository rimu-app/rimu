//! Which message a sent one marks as answered or forwarded.

use std::time::Duration;

use rimu_core::{Core, Draft};
use rimu_model::{Address, DocId};
use rimu_store::{Flags, Location, MailboxId, MailboxRole, OriginalMark, OutboxId, Scope, SentMark};

/// When the test mail goes out, Unix seconds.
const NOW: i64 = 1_800_000_000;

/// A core with an inbox holding one message from Anna.
///
/// Returns the directory that must stay, the core, the inbox and the
/// message.
fn fixture() -> (tempfile::TempDir, Core, MailboxId, DocId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    core.store().upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    let raw = b"Message-ID: <p@x>\r\nFrom: Anna <anna@x.org>\r\nTo: me@example.com\r\nSubject: Plans\r\n\
        Date: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nLunch on Friday?\r\n";
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::SEEN, modseq: None };
    let doc = core.ingest(&location, raw).unwrap().doc_id;
    (dir, core, inbox, doc)
}

/// Queue `draft`, addressed to Bob. Returns its outbox id.
fn queue(core: &Core, draft: Draft) -> OutboxId {
    let to = vec![Address { name: None, email: Some("bob@x.org".into()) }];
    core.send(&Draft { to, ..draft }, Duration::ZERO).unwrap()
}

/// The answered and forwarded marks of the inbox's only row.
fn marks(core: &Core, inbox: MailboxId) -> (bool, bool) {
    let rows = core.store().list_conversations(Scope::Mailbox(inbox), 0, 10).unwrap();
    let flags = rows[0].newest.flags;
    (flags.contains(Flags::ANSWERED), flags.contains(Flags::FORWARDED))
}

/// A reply, a reply to all and a forward name their original; new mail
/// names none. Queueing alone marks nothing.
#[test]
fn a_reply_and_a_forward_name_what_they_mark() {
    let (_dir, core, inbox, doc) = fixture();
    let new_mail = Draft { in_reply_to: None, ..core.reply_draft(doc, false).unwrap() };
    let cases = [
        (core.reply_draft(doc, false).unwrap(), Some(SentMark::Answered)),
        (core.reply_draft(doc, true).unwrap(), Some(SentMark::Answered)),
        (core.forward_draft(doc).unwrap(), Some(SentMark::Forwarded)),
        (new_mail, None),
    ];
    for (draft, mark) in cases {
        let id = queue(&core, draft);
        let expected = mark.map(|mark| OriginalMark { original: Some(doc), mark });
        assert_eq!(core.store().outgoing(id).unwrap().unwrap().marks, expected);
        assert_eq!(marks(&core, inbox), (false, false));
    }
}

/// Once sent, the original shows the mark in the list; a reply taken back
/// leaves none.
#[test]
fn only_sent_mail_marks_its_original() {
    let (_dir, core, inbox, doc) = fixture();
    let undone = queue(&core, core.reply_draft(doc, false).unwrap());
    assert!(core.cancel_send(undone).unwrap());
    assert_eq!(marks(&core, inbox), (false, false));

    for (draft, expected) in
        [(core.forward_draft(doc).unwrap(), (false, true)), (core.reply_draft(doc, false).unwrap(), (true, true))]
    {
        let id = queue(&core, draft);
        let sent = core.store().outgoing(id).unwrap().unwrap();
        core.store().mark_original(&sent, NOW).unwrap();
        assert_eq!(marks(&core, inbox), expected);
    }
}
