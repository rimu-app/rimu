//! Messages opened from a file: read, rendered, answered and forwarded like
//! stored mail, without anything being added to the store.

use std::time::Duration;

use rimu_core::{file_thread_id, Core, CoreError, Draft, RemoteState, SenderTrust, FILE_MESSAGE_BASE};
use rimu_model::Address;
use rimu_store::{AccountId, DraftAttachment, DraftContent, Flags, Location, MailboxRole, StoreError};

/// A multipart message from Anna to the work address, with Carl in Cc: an
/// HTML body with an inline logo and a remote banner, and a PDF.
const FILE: &[u8] = b"Received: from mx.example.com\r\n\tby mail.example.org; Mon, 16 Nov 2026 10:00:01 +0000\r\n\
Message-ID: <file-1@example.com>\r\nReferences: <older@example.com>\r\n\
From: Anna <anna@example.com>\r\nTo: Work <work@example.org>\r\nCc: carl@example.net\r\n\
Subject: =?UTF-8?Q?Quarterly_r=C3=A9port?=\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\nMIME-Version: 1.0\r\n\
List-Unsubscribe: <https://list.example.com/u>\r\nList-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n\
Content-Type: multipart/mixed; boundary=\"m\"\r\n\r\n\
--m\r\nContent-Type: multipart/related; boundary=\"r\"\r\n\r\n\
--r\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<html><body><p>The numbers are in.</p><img src=\"cid:logo@example.com\" width=\"40\" height=\"40\">\
<img src=\"https://cdn.example.com/banner.png\" width=\"600\" height=\"120\"></body></html>\r\n\
--r\r\nContent-Type: image/png\r\nContent-ID: <logo@example.com>\r\nContent-Disposition: inline; filename=\"logo.png\"\r\n\
Content-Transfer-Encoding: base64\r\n\r\niVBORw0KGgo=\r\n\
--r--\r\n\
--m\r\nContent-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"report.pdf\"\r\n\
Content-Transfer-Encoding: base64\r\n\r\nJVBERi0xLjcK\r\n\
--m--\r\n";

/// A plain message stored in the inbox.
const STORED: &[u8] = b"Message-ID: <stored@example.com>\r\nFrom: Bob <bob@example.com>\r\nTo: me@example.com\r\n\
Subject: Lunch\r\nDate: Tue, 17 Nov 2026 10:00:00 +0000\r\n\r\nNoon?\r\n";

/// A core with two accounts (`me@example.com` first, then
/// `work@example.org`) and one stored message in the first one's inbox.
fn fixture() -> (tempfile::TempDir, Core, AccountId, AccountId, u64) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let me = core.store().add_account("me@example.com", "Me").unwrap();
    let work = core.store().add_account("work@example.org", "Me at work").unwrap();
    let inbox = core.store().upsert_mailbox(me, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    let stored = core.ingest(&location, STORED).unwrap().doc_id;
    (dir, core, me, work, stored)
}

/// The e-mail addresses of a list.
fn emails(list: &[Address]) -> Vec<String> {
    list.iter().filter_map(|address| address.email.clone()).collect()
}

/// A core draft as the store saves it.
fn content_of(draft: &Draft) -> DraftContent {
    DraftContent {
        account: draft.account,
        from: draft.from.clone(),
        to: emails(&draft.to),
        cc: emails(&draft.cc),
        bcc: emails(&draft.bcc),
        subject: draft.subject.clone(),
        markdown: draft.markdown.clone(),
        in_reply_to: draft.in_reply_to,
        quoted: draft.quoted.clone(),
        attachments: draft
            .attachments
            .iter()
            .map(|file| DraftAttachment {
                filename: file.filename.clone(),
                mime: file.mime.clone(),
                inline_cid: file.inline_cid.clone(),
                reduce_file_size: false,
                data: file.data.clone(),
            })
            .collect(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

/// A core draft read back from the store.
fn draft_of(content: DraftContent) -> Draft {
    let addresses =
        |list: Vec<String>| list.into_iter().map(|email| Address { name: None, email: Some(email) }).collect();
    Draft {
        account: content.account,
        from: content.from,
        to: addresses(content.to),
        cc: addresses(content.cc),
        bcc: addresses(content.bcc),
        subject: content.subject,
        markdown: content.markdown,
        in_reply_to: content.in_reply_to,
        forward_of: None,
        quoted: content.quoted,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    }
}

#[test]
fn opening_a_file_gives_a_row_and_adds_nothing_to_the_store() {
    let (_dir, core, _me, _work, stored) = fixture();
    let before = core.store().all_message_ids().unwrap();
    let opened = core.open_message_file(FILE.to_vec()).unwrap();
    assert!(opened.doc_id >= FILE_MESSAGE_BASE);
    assert!(opened.doc_id <= i64::MAX as u64);
    assert_eq!(opened.date, Some(1_794_823_200));
    assert_eq!(opened.subject, "Quarterly réport");
    assert_eq!((opened.from_name.as_deref(), opened.from_email.as_deref()), (Some("Anna"), Some("anna@example.com")));
    assert_eq!(opened.preview, "The numbers are in.");
    assert!(opened.has_attachments);
    assert_eq!(core.store().all_message_ids().unwrap(), before);

    let second = core.open_message_file(FILE.to_vec()).unwrap();
    assert_ne!(second.doc_id, opened.doc_id, "each opening has its own id");
    assert!(core.is_file_message(opened.doc_id));
    assert!(!core.is_file_message(stored));
    assert_eq!(file_thread_id(opened.doc_id), -(opened.doc_id as i64));
}

#[test]
fn raw_bytes_and_headers_come_from_the_file_or_the_store() {
    let (_dir, core, _me, _work, stored) = fixture();
    let file = core.open_message_file(FILE.to_vec()).unwrap().doc_id;
    assert_eq!(core.raw_message(stored).unwrap(), STORED);
    assert_eq!(core.raw_message(file).unwrap(), FILE);

    let headers = core.message_headers(file).unwrap();
    assert_eq!(headers[0].name, "Received");
    assert_eq!(headers[0].value, "from mx.example.com by mail.example.org; Mon, 16 Nov 2026 10:00:01 +0000");
    let subject = headers.iter().find(|field| field.name == "Subject").unwrap();
    assert_eq!(subject.value, "Quarterly réport");
    let names: Vec<String> = core.message_headers(stored).unwrap().into_iter().map(|field| field.name).collect();
    assert_eq!(names, ["Message-ID", "From", "To", "Subject", "Date"]);

    core.close_message_file(file);
    assert!(matches!(core.raw_message(file), Err(CoreError::Store(StoreError::NotFound(_)))));
    assert!(core.message_headers(file).is_err());
    assert!(matches!(core.raw_message(FILE_MESSAGE_BASE + 1_000), Err(CoreError::Store(StoreError::NotFound(_)))));
    core.close_message_file(file);
    core.close_message_file(stored);
    assert_eq!(core.raw_message(stored).unwrap(), STORED, "closing a store id does nothing");
}

#[test]
fn files_that_are_not_messages_are_refused() {
    let (_dir, core, _me, _work, _stored) = fixture();
    let pdf = b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n".to_vec();
    let png = b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR\0\0\0\x01\0\0\0\x01\x08\x06\0\0\0\x1f\x15\xc4\x89".to_vec();
    let text = b"Shopping list\nmilk\neggs: a dozen\n\nbread\n".to_vec();
    for (what, bytes) in [("empty", Vec::new()), ("text", text), ("pdf", pdf), ("png", png)] {
        assert!(matches!(core.open_message_file(bytes), Err(CoreError::NotAMessage)), "{what}");
    }
    let minimal = b"subject: just this\n\nhello\n".to_vec();
    assert!(core.open_message_file(minimal).is_ok(), "one known field in any case is enough");
}

#[test]
fn a_file_message_is_read_like_stored_mail() {
    let (_dir, core, _me, _work, _stored) = fixture();
    let file = core.open_message_file(FILE.to_vec()).unwrap().doc_id;

    let details = core.message_details(file).unwrap();
    assert_eq!(emails(&details.from), ["anna@example.com"]);
    assert_eq!(emails(&details.to), ["work@example.org"]);
    assert_eq!(emails(&details.cc), ["carl@example.net"]);
    assert_eq!(details.subject, "Quarterly réport");
    assert_eq!(details.mailbox, None);
    assert_eq!(details.attachments.len(), 1);
    assert_eq!(details.attachments[0].filename.as_deref(), Some("report.pdf"));

    let rendered = core.render_message(file, false).unwrap();
    assert!(rendered.document.contains("The numbers are in."));
    assert!(rendered.document.contains("rimu-cid:"), "the inline logo is served by id");
    assert!(rendered.has_remote_content);

    let pdf = core.attachment(file, 0).unwrap().unwrap();
    assert_eq!((pdf.filename.as_str(), pdf.mime.as_str()), ("report.pdf", "application/pdf"));
    assert_eq!(pdf.data, b"%PDF-1.7\n");
    assert!(core.attachment(file, 1).unwrap().is_none());
    let logo = core.inline_image(file, "logo@example.com").unwrap().unwrap();
    assert_eq!(logo.mime, "image/png");
    assert!(core.inline_image(file, "missing@example.com").unwrap().is_none());

    let text = core.message_text(file).unwrap();
    assert_eq!(text.subject, "Quarterly réport");
    assert_eq!(core.invite_card(file).unwrap(), None);
    assert_eq!(core.invite_ics(file).unwrap(), None);
    assert_eq!(core.unsubscribe_offer(file).unwrap(), None);
    assert_eq!(core.edit_draft_message(file).unwrap(), None);
    assert_eq!(core.default_mailbox(file).unwrap(), None);
}

#[test]
fn remote_content_of_a_file_loads_only_once_even_for_an_always_sender() {
    let (_dir, core, _me, _work, _stored) = fixture();
    let file = core.open_message_file(FILE.to_vec()).unwrap().doc_id;
    core.set_remote_sender("anna@example.com", true).unwrap();

    let blocked = core.render_message(file, false).unwrap();
    assert_eq!(blocked.remote, RemoteState::Blocked);
    assert_eq!(blocked.sender_trust, SenderTrust::NotVerified);
    assert_eq!(blocked.sender.as_deref(), Some("anna@example.com"));
    assert!(!blocked.document.contains("https://cdn.example.com/banner.png"));

    let once = core.render_message(file, true).unwrap();
    assert_eq!(once.remote, RemoteState::LoadedOnce);
    assert!(once.document.contains("https://cdn.example.com/banner.png"));

    let quoted = core.render_quoted("<p>x</p><img src=\"https://cdn.example.com/banner.png\">", Some(file)).unwrap();
    assert!(!quoted.document.contains("https://cdn.example.com/banner.png"), "{}", quoted.document);

    let anonymous =
        core.open_message_file(b"Subject: nobody\r\nContent-Type: text/html\r\n\r\n<p>hi</p>".to_vec()).unwrap();
    assert_eq!(core.render_message(anonymous.doc_id, false).unwrap().sender_trust, SenderTrust::NoSender);
}

#[test]
fn a_reply_to_a_file_is_sent_from_the_account_it_was_addressed_to() {
    let (_dir, core, me, work, _stored) = fixture();
    let file = core.open_message_file(FILE.to_vec()).unwrap().doc_id;

    let reply = core.reply_draft(file, false).unwrap();
    assert_eq!(reply.account, work);
    assert_eq!(reply.from.as_deref(), Some("work@example.org"));
    assert_eq!(emails(&reply.to), ["anna@example.com"]);
    assert!(reply.cc.is_empty());
    assert_eq!(reply.subject, "Re: Quarterly réport");
    assert_eq!(reply.in_reply_to, Some(file));

    let all = core.reply_draft(file, true).unwrap();
    assert_eq!(emails(&all.to), ["anna@example.com"]);
    assert_eq!(emails(&all.cc), ["carl@example.net"]);

    // Sent to nobody the user is: the first account answers.
    let elsewhere = core
        .open_message_file(b"From: anna@example.com\r\nTo: list@example.net\r\nSubject: Hi\r\n\r\nHi\r\n".to_vec())
        .unwrap();
    let reply = core.reply_draft(elsewhere.doc_id, false).unwrap();
    assert_eq!((reply.account, reply.from), (me, None));
}

#[test]
fn a_file_cannot_be_answered_without_an_account() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let file = core.open_message_file(FILE.to_vec()).unwrap().doc_id;
    assert!(matches!(core.reply_draft(file, false), Err(CoreError::Store(StoreError::NotFound("account")))));
    assert!(matches!(core.forward_draft(file), Err(CoreError::Store(StoreError::NotFound("account")))));
    assert!(core.render_message(file, false).is_ok(), "reading needs no account");
}

#[test]
fn a_forward_of_a_file_carries_its_attachments() {
    let (_dir, core, _me, work, _stored) = fixture();
    let file = core.open_message_file(FILE.to_vec()).unwrap().doc_id;
    let forward = core.forward_draft(file).unwrap();
    assert_eq!((forward.account, forward.from.as_deref()), (work, Some("work@example.org")));
    assert_eq!(forward.subject, "Fwd: Quarterly réport");
    assert_eq!(forward.forward_of, Some(file));
    let names: Vec<(&str, Option<&str>)> =
        forward.attachments.iter().map(|file| (file.filename.as_str(), file.inline_cid.as_deref())).collect();
    assert_eq!(names, [("report.pdf", None), ("logo.png", Some("logo@example.com"))]);
    assert!(forward.quoted.unwrap().html.contains("The numbers are in."));

    let draft = Draft {
        to: vec![Address { name: None, email: Some("bob@example.com".into()) }],
        ..core.forward_draft(file).unwrap()
    };
    let id = core.send(&draft, Duration::from_secs(5)).unwrap();
    let raw = String::from_utf8_lossy(&core.store().outgoing_raw(id).unwrap()).into_owned();
    assert!(raw.contains("report.pdf"));
}

#[test]
fn a_saved_reply_to_a_file_is_queued_with_its_threading_headers() {
    let (_dir, core, _me, work, _stored) = fixture();
    let file = core.open_message_file(FILE.to_vec()).unwrap().doc_id;
    let reply = core.reply_draft(file, false).unwrap();

    let saved = core.save_draft(None, &content_of(&reply), 1_000).unwrap();
    assert_eq!(core.store().draft(saved).unwrap().in_reply_to, None, "the store names stored messages only");
    let loaded = core.draft(saved).unwrap();
    assert_eq!((loaded.account, loaded.in_reply_to), (work, Some(file)));
    let listed = core.drafts().unwrap().into_iter().find(|draft| draft.id == saved).unwrap();
    assert_eq!((listed.in_reply_to, listed.reply_thread), (Some(file), Some(file_thread_id(file))));

    core.set_draft_forward_of(saved, Some(file)).unwrap();
    assert_eq!(core.draft_forward_of_file(saved), Some(file));
    let listed = core.drafts().unwrap().into_iter().find(|draft| draft.id == saved).unwrap();
    assert_eq!((listed.forward_of, listed.forward_thread), (Some(file), Some(file_thread_id(file))));
    core.set_draft_forward_of(saved, None).unwrap();
    assert_eq!(core.draft_forward_of_file(saved), None);

    let id = core.send_replacing(&draft_of(loaded), Duration::from_secs(5), Some(saved)).unwrap();
    let raw = String::from_utf8_lossy(&core.store().outgoing_raw(id).unwrap()).into_owned();
    assert!(raw.contains("In-Reply-To: <file-1@example.com>"), "{raw}");
    assert!(raw.contains("<older@example.com> <file-1@example.com>"), "{raw}");
    assert!(core.store().draft(saved).is_err(), "the saved draft went with the send");
}

#[test]
fn a_reply_to_a_closed_file_goes_out_unthreaded() {
    let (_dir, core, _me, _work, _stored) = fixture();
    let file = core.open_message_file(FILE.to_vec()).unwrap().doc_id;
    let reply = core.reply_draft(file, false).unwrap();
    let saved = core.save_draft(None, &content_of(&reply), 1_000).unwrap();
    core.close_message_file(file);

    assert_eq!(core.draft(saved).unwrap().in_reply_to, None);
    let listed = core.drafts().unwrap().into_iter().find(|draft| draft.id == saved).unwrap();
    assert_eq!((listed.in_reply_to, listed.reply_thread), (None, None));
    let id = core.send(&reply, Duration::from_secs(5)).unwrap();
    let raw = String::from_utf8_lossy(&core.store().outgoing_raw(id).unwrap()).into_owned();
    assert!(!raw.contains("In-Reply-To"), "{raw}");

    let gone = Draft { in_reply_to: Some(999_999), ..reply };
    assert!(core.send(&gone, Duration::from_secs(5)).is_err(), "a missing stored original still fails");
}
