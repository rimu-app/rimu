//! A sent reply or forward shows in its conversation at once: anchoring at
//! send, the conversation row while it waits, and the revert on undo.

use std::time::Duration;

use rimu_core::{Core, Draft};
use rimu_model::Address;
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole, Scope, ThreadId};

/// A core with an inbox holding Anna's unread "Plans" (an older read
/// message from Bob sits in it too) and a Sent mailbox.
fn fixture() -> (tempfile::TempDir, Core, AccountId, MailboxId, u64, ThreadId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    core.store().upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    let raw = |id: &str, from: &str, subject: &str, date: &str| {
        format!(
            "Message-ID: <{id}>\r\nFrom: {from}\r\nTo: me@example.com\r\nSubject: {subject}\r\nDate: {date}\r\n\
             Content-Type: text/plain; charset=utf-8\r\n\r\nBody of {subject}.\r\n"
        )
        .into_bytes()
    };
    let location = |uid: u32, flags: Flags| Location { mailbox: inbox, uid, flags, modseq: None };
    let plans = core
        .ingest(
            &location(1, Flags::default()),
            &raw("p@x", "Anna <anna@x.org>", "Plans", "Mon, 16 Nov 2026 10:00:00 +0000"),
        )
        .unwrap();
    core.ingest(&location(2, Flags::SEEN), &raw("b@x", "Bob <bob@x.org>", "Lunch", "Tue, 17 Nov 2026 10:00:00 +0000"))
        .unwrap();
    (dir, core, account, inbox, plans.doc_id, plans.thread)
}

/// A draft to Anna with a text.
fn draft(account: AccountId, text: &str) -> Draft {
    Draft {
        account,
        from: None,
        to: vec![Address { name: None, email: Some("anna@x.org".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Re: Plans".into(),
        markdown: text.into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

#[test]
fn a_reply_waits_in_its_thread_and_tops_the_list_until_undone() {
    let (_dir, core, account, inbox, plans, thread) = fixture();
    let before = core.store().list_conversations(Scope::Mailbox(inbox), 0, 10).unwrap();
    assert_eq!(before[0].newest.subject, "Lunch");

    let reply = Draft { in_reply_to: Some(plans), ..draft(account, "Friday works.\n\nSee you.") };
    let id = core.send(&reply, Duration::from_secs(5)).unwrap();

    let waiting = core.store().outgoing_in_thread(thread).unwrap();
    assert_eq!(waiting.iter().map(|w| w.id).collect::<Vec<_>>(), vec![id]);
    assert!(waiting[0].preview.starts_with("Friday works."), "{:?}", waiting[0].preview);
    let rows = core.store().list_conversations(Scope::Mailbox(inbox), 0, 10).unwrap();
    assert_eq!(rows[0].newest.thread, thread, "moves to the top");
    assert_eq!(rows[0].newest.date, Some(waiting[0].queued_at), "shows the send time");
    assert_eq!(rows[0].newest.preview, waiting[0].preview);
    assert_eq!(rows[0].count, 2);
    assert!(!rows[0].newest.flags.contains(Flags::SEEN), "its unread state is unchanged");

    assert!(core.cancel_send(id).unwrap());
    assert!(core.store().outgoing_in_thread(thread).unwrap().is_empty());
    assert_eq!(core.store().list_conversations(Scope::Mailbox(inbox), 0, 10).unwrap(), before);
}

#[test]
fn a_forward_waits_in_the_thread_it_was_started_from_and_new_mail_in_none() {
    let (_dir, core, account, _inbox, plans, thread) = fixture();
    let forward = Draft { forward_of: Some(plans), subject: "Fwd: Plans".into(), ..draft(account, "FYI") };
    let id = core.send(&forward, Duration::from_secs(5)).unwrap();
    assert_eq!(core.store().outgoing_thread(id).unwrap(), Some(thread));
    let raw = String::from_utf8(core.store().outgoing_raw(id).unwrap()).unwrap();
    assert!(!raw.contains("In-Reply-To"), "a forward sets no threading headers");

    let fresh = core.send(&draft(account, "Hello"), Duration::from_secs(5)).unwrap();
    assert_eq!(core.store().outgoing_thread(fresh).unwrap(), None);
    assert_eq!(core.store().outgoing_in_thread(thread).unwrap().len(), 1);
}

#[test]
fn delivered_mail_settles_into_the_thread_once() {
    let (_dir, core, account, inbox, plans, thread) = fixture();
    let reply = Draft { in_reply_to: Some(plans), ..draft(account, "Friday works.") };
    let id = core.send(&reply, Duration::ZERO).unwrap();
    let raw = core.store().outgoing_raw(id).unwrap();

    // What a delivery pass does once the server accepts it.
    assert!(core.file_sent_locally(account, id, &raw).unwrap());
    assert!(core.store().claim_outgoing(id).unwrap());
    assert!(core.store().mark_outgoing_sent(id, true).unwrap());

    assert!(core.store().outgoing_in_thread(thread).unwrap().is_empty());
    let messages = core.store().thread_messages(thread, None, None).unwrap();
    assert_eq!(messages.len(), 2);
    assert_eq!(messages[1].from_email.as_deref(), Some("me@example.com"));
    let rows = core.store().list_conversations(Scope::Mailbox(inbox), 0, 10).unwrap();
    let row = rows.iter().find(|r| r.newest.thread == thread).unwrap();
    assert_eq!(row.count, 2, "no duplicate while the outbox entry awaits its Sent copy");
}

/// Everybody a sent message went to is counted once, the blind copy too,
/// which the message itself does not name.
#[test]
fn a_sent_message_counts_once_for_each_recipient() {
    let (_dir, core, account, _inbox, _plans, _thread) = fixture();
    let to = |email: &str| vec![Address { name: None, email: Some(email.into()) }];
    let sent = Draft { cc: to("Olga@x.org"), bcc: to("hidden@x.org"), to: to("olga@x.org"), ..draft(account, "Hi") };
    let id = core.send(&sent, Duration::ZERO).unwrap();
    let raw = core.store().outgoing_raw(id).unwrap();
    assert!(!String::from_utf8_lossy(&raw).contains("hidden@x.org"));
    assert_eq!(core.contact("olga@x.org").unwrap(), None, "not before it is sent");

    assert!(core.file_sent_locally(account, id, &raw).unwrap());
    for email in ["olga@x.org", "hidden@x.org"] {
        let contact = core.contact(email).unwrap().unwrap();
        assert_eq!((contact.received, contact.sent), (0, 1), "{email}");
    }
}

/// The server's copy can be stored before the one filed here: then only the
/// blind copy is still to be counted.
#[test]
fn a_blind_copy_counts_when_the_server_was_first() {
    let (_dir, core, account, _inbox, _plans, _thread) = fixture();
    let bcc = vec![Address { name: None, email: Some("hidden@x.org".into()) }];
    let id = core.send(&Draft { bcc, ..draft(account, "Hi") }, Duration::ZERO).unwrap();
    let raw = core.store().outgoing_raw(id).unwrap();
    let sent = core.store().upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    let before = core.contact("anna@x.org").unwrap().unwrap();
    core.ingest(&Location { mailbox: sent, uid: 9, flags: Flags::SEEN, modseq: None }, &raw).unwrap();
    for _ in 0..2 {
        assert!(core.file_sent_locally(account, id, &raw).unwrap());
        let anna = core.contact("anna@x.org").unwrap().unwrap();
        assert_eq!((anna.received, anna.sent), (before.received, before.sent + 1));
        assert_eq!(core.contact("hidden@x.org").unwrap().unwrap().sent, 1);
    }
}

/// Mail queued from an address that is removed before it is sent is still
/// mail the user sent, also when the server's copy was stored first.
#[test]
fn mail_from_a_removed_address_counts_as_sent() {
    for server_first in [false, true] {
        let (_dir, core, account, _inbox, _plans, _thread) = fixture();
        core.store().add_sender_address(account, "sales@example.com", "Sales").unwrap();
        let to = vec![Address { name: None, email: Some("olga@x.org".into()) }];
        let queued = Draft { from: Some("sales@example.com".into()), to, ..draft(account, "Hi") };
        let id = core.send(&queued, Duration::ZERO).unwrap();
        let raw = core.store().outgoing_raw(id).unwrap();
        core.store().remove_sender_address(account, "sales@example.com").unwrap().unwrap();
        if server_first {
            let sent = core.store().upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
            core.ingest(&Location { mailbox: sent, uid: 9, flags: Flags::SEEN, modseq: None }, &raw).unwrap();
        }
        assert!(core.file_sent_locally(account, id, &raw).unwrap());
        let olga = core.contact("olga@x.org").unwrap().unwrap();
        assert_eq!((olga.received, olga.sent), (0, 1));
        assert_eq!(core.contact("sales@example.com").unwrap(), None);
    }
}
