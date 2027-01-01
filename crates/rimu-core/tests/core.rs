//! End-to-end tests: ingest raw mail, index it, search it.

use std::time::Duration;

use rimu_core::{Core, CoreError, DarkModeBody, Layout, RemoteState, SenderTrust, DEFAULT_UNDO_WINDOW};
use rimu_store::{Flags, Location, MailboxId, MailboxRole};

/// Build a small raw message.
fn raw(id: &str, from: &str, subject: &str, body: &str) -> Vec<u8> {
    format!(
        "Message-ID: <{id}>\r\nFrom: {from}\r\nTo: me@example.com\r\nSubject: {subject}\r\n\
         Date: Mon, 16 Nov 2026 10:00:00 +0000\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n{body}\r\n"
    )
    .into_bytes()
}

/// Build a location with the given flags.
fn at(mailbox: MailboxId, uid: u32, flags: Flags) -> Location {
    Location { mailbox, uid, flags, modseq: None }
}

/// A core with an inbox, an archive and a trash, holding four messages.
fn fixture() -> (tempfile::TempDir, Core, MailboxId, MailboxId, MailboxId) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let archive = core.store().upsert_mailbox(account, "Archive", Some(MailboxRole::Archive)).unwrap();
    let trash = core.store().upsert_mailbox(account, "Deleted Items", Some(MailboxRole::Trash)).unwrap();

    let anna = "Anna <anna@example.com>";
    core.ingest(&at(inbox, 1, Flags::default()), &raw("1@x", anna, "Invoice for November", "Please pay the invoice."))
        .unwrap();
    core.ingest(&at(archive, 1, Flags::SEEN), &raw("2@x", anna, "Old invoice", "The invoice from last year.")).unwrap();
    core.ingest(&at(trash, 1, Flags::SEEN), &raw("3@x", "spam@example.com", "Invoice scam", "Fake invoice.")).unwrap();
    core.ingest(&at(inbox, 2, Flags::SEEN.with(Flags::FLAGGED)), &raw("4@x", "bob@example.com", "Lunch", "Pizza?"))
        .unwrap();
    while core.index_pending(2).unwrap() > 0 {}
    (dir, core, inbox, archive, trash)
}

/// Subjects of a search, in result order.
fn subjects(core: &Core, query: &str) -> Vec<String> {
    core.search(query, 10, 0).unwrap().rows.into_iter().map(|row| row.summary.subject).collect()
}

/// Subjects of a search, sorted, for order-independent comparison.
fn subject_set(core: &Core, query: &str) -> Vec<String> {
    let mut found = subjects(core, query);
    found.sort();
    found
}

#[test]
fn search_finds_typos_and_hides_trash_by_default() {
    let (_dir, core, ..) = fixture();
    assert_eq!(subject_set(&core, "invoce"), vec!["Invoice for November", "Old invoice"]);
    assert_eq!(subject_set(&core, "invoice in:all").len(), 3);
    assert_eq!(subjects(&core, "invoice in:trash"), vec!["Invoice scam"]);
    let page = core.search("invoice", 10, 0).unwrap();
    assert_eq!(page.total, 2);
    assert!(page.rows[0].snippet.iter().any(|f| f.hl), "snippet highlights the match");
}

#[test]
fn folder_and_flag_filters_use_the_store() {
    let (_dir, core, inbox, ..) = fixture();
    assert_eq!(subjects(&core, "invoice in:inbox"), vec!["Invoice for November"]);
    assert_eq!(subjects(&core, "invoice -in:inbox"), vec!["Old invoice"]);
    assert_eq!(subjects(&core, "is:unread"), vec!["Invoice for November"]);
    assert_eq!(subjects(&core, "is:starred"), vec!["Lunch"]);
    assert_eq!(subject_set(&core, "is:read"), vec!["Lunch", "Old invoice"]);
    assert_eq!(subjects(&core, "from:anna is:read"), vec!["Old invoice"]);

    // Reading a message changes results without touching the index.
    core.store().set_flags(inbox, 1, Flags::SEEN, None).unwrap();
    assert!(subjects(&core, "is:unread").is_empty());
}

#[test]
fn moved_mail_is_found_in_its_new_folder_and_deleted_mail_is_gone() {
    let (_dir, core, inbox, archive, _) = fixture();
    // Move message 1 from the inbox to the archive; delete message 4.
    core.store().remove_copy(inbox, 1).unwrap();
    core.ingest(
        &at(archive, 2, Flags::SEEN),
        &raw("1@x", "Anna <anna@example.com>", "Invoice for November", "Please pay the invoice."),
    )
    .unwrap();
    core.store().remove_copy(inbox, 2).unwrap();
    assert_eq!(core.purge_deleted(core.store().mailbox(inbox).unwrap().account).unwrap().len(), 1);
    assert_eq!(core.index_pending(10).unwrap(), 0, "a move re-indexes nothing");

    assert!(subjects(&core, "invoice in:inbox").is_empty());
    assert_eq!(subject_set(&core, "invoice in:archive"), vec!["Invoice for November", "Old invoice"]);
    assert!(subjects(&core, "pizza").is_empty());
}

#[test]
fn a_lost_index_is_rebuilt_from_the_store() {
    let (dir, core, ..) = fixture();
    drop(core);
    std::fs::remove_dir_all(dir.path().join("index")).unwrap();
    let core = Core::open(dir.path()).unwrap();
    assert!(subjects(&core, "invoice").is_empty());
    assert_eq!(core.index_pending(100).unwrap(), 4);
    assert_eq!(subject_set(&core, "invoice").len(), 2);
}

#[test]
fn garbage_is_rejected() {
    let (_dir, core, inbox, ..) = fixture();
    assert!(matches!(core.ingest(&at(inbox, 9, Flags::default()), b""), Err(CoreError::NotAMessage)));
}

#[test]
fn actions_update_lists_and_search_at_once_and_can_be_undone() {
    let (_dir, core, inbox, archive, trash) = fixture();
    let invoice = core
        .store()
        .list_mailbox(inbox, 0, 10)
        .unwrap()
        .into_iter()
        .find(|m| m.subject.starts_with("Invoice"))
        .unwrap();

    let read =
        core.set_flags(inbox, invoice.doc_id, Flags::SEEN, Flags::default(), DEFAULT_UNDO_WINDOW).unwrap().unwrap();
    assert!(subjects(&core, "is:unread").is_empty());
    assert!(core.undo(read).unwrap());
    assert_eq!(subjects(&core, "is:unread"), vec!["Invoice for November"]);

    let archived = core.move_to_role(inbox, invoice.doc_id, MailboxRole::Archive, Duration::ZERO).unwrap();
    assert_eq!(subject_set(&core, "invoice in:archive").len(), 2);
    assert!(subjects(&core, "invoice in:inbox").is_empty());
    assert!(core.undo(archived).unwrap());
    assert!(!core.undo(archived).unwrap());

    core.move_to(inbox, invoice.doc_id, trash, Duration::ZERO).unwrap();
    assert_eq!(subjects(&core, "invoice"), vec!["Old invoice"], "deleted mail leaves default search");
    assert_eq!(core.store().list_mailbox(archive, 0, 10).unwrap().len(), 1);
}

#[test]
fn a_plain_search_finds_archived_mail_at_once_but_not_trashed_mail() {
    let (_dir, core, inbox, archive, _) = fixture();
    let invoice = core.search("invoice in:inbox", 10, 0).unwrap().rows[0].summary.doc_id;

    let archived = core.move_to_role(inbox, invoice, MailboxRole::Archive, Duration::ZERO).unwrap();
    assert_eq!(core.default_mailbox(invoice).unwrap(), None, "the server has not confirmed the move");
    assert_eq!(subject_set(&core, "invoice"), vec!["Invoice for November", "Old invoice"]);
    assert_eq!(core.search("invoice", 10, 0).unwrap().total, 2);
    assert!(subjects(&core, "invoice in:inbox").is_empty());
    assert_eq!(core.store().list_mailbox(archive, 0, 10).unwrap().len(), 2);

    assert!(core.undo(archived).unwrap());
    core.move_to_role(inbox, invoice, MailboxRole::Trash, Duration::ZERO).unwrap();
    assert_eq!(subjects(&core, "invoice"), vec!["Old invoice"]);
    assert_eq!(subject_set(&core, "invoice in:all").len(), 3);
}

#[test]
fn a_missing_role_is_reported() {
    let (_dir, core, inbox, ..) = fixture();
    let err = core.move_to_role(inbox, 1, MailboxRole::Junk, Duration::ZERO);
    assert!(matches!(err, Err(CoreError::NoSuchRole("junk"))), "{err:?}");
}

#[test]
fn a_reply_is_queued_as_markdown_plus_html_with_threading_headers() {
    use rimu_model::Address;
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().accounts().unwrap()[0].id;
    let original = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    let draft = rimu_core::Draft {
        account,
        from: None,
        to: vec![Address { name: Some("Bob".into()), email: Some("bob@example.com".into()) }],
        cc: Vec::new(),
        bcc: vec![Address { name: None, email: Some("boss@example.com".into()) }],
        subject: "Re: Lunch".into(),
        markdown: "Yes, **pizza**.".into(),
        in_reply_to: Some(original.doc_id),
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = core.send(&draft, DEFAULT_UNDO_WINDOW).unwrap();

    let item = &core.store().outbox(account).unwrap()[0];
    assert_eq!((item.id, item.mail_from.as_str()), (id, "me@example.com"));
    assert_eq!(item.rcpt_to, vec!["bob@example.com", "boss@example.com"]);
    let raw = String::from_utf8(core.store().outgoing_raw(id).unwrap()).unwrap();
    assert!(raw.contains("In-Reply-To: <4@x>") && raw.contains("References: <4@x>"), "{raw}");
    assert!(raw.contains("Yes, **pizza**.") && raw.contains("<strong>pizza</strong>"), "{raw}");
    assert!(!raw.contains("boss@example.com"));

    assert!(core.cancel_send(id).unwrap());
    assert!(core.store().outbox(account).unwrap().is_empty());

    let nobody = rimu_core::Draft { to: Vec::new(), bcc: Vec::new(), ..draft };
    assert!(matches!(core.send(&nobody, DEFAULT_UNDO_WINDOW), Err(CoreError::NoRecipients)));
}

#[test]
fn an_inline_image_is_referenced_from_the_html_and_carried_in_the_message() {
    use rimu_core::OutgoingAttachment;
    use rimu_model::Address;
    let (_dir, core, ..) = fixture();
    let account = core.store().accounts().unwrap()[0].id;
    let draft = rimu_core::Draft {
        account,
        from: None,
        to: vec![Address { name: None, email: Some("bob@example.com".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Chart".into(),
        markdown: "Look:\n\n![Sales](cid:chart1)".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: vec![OutgoingAttachment {
            filename: "chart.png".into(),
            mime: "image/png".into(),
            data: vec![0x89, b'P', b'N', b'G'],
            inline_cid: Some("chart1".into()),
        }],
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = core.send(&draft, Duration::ZERO).unwrap();
    let raw = String::from_utf8_lossy(&core.store().outgoing_raw(id).unwrap()).into_owned();
    assert!(raw.contains("multipart/related"), "{raw}");
    assert!(raw.contains("src=\"cid:chart1\""), "the HTML part points at the image: {raw}");
    assert!(raw.contains("![Sales](cid:chart1)"), "the text part keeps the Markdown: {raw}");
    assert!(raw.contains("Content-ID: <chart1>"), "{raw}");
}

#[test]
fn semantic_search_finds_what_keywords_miss_and_respects_folders() {
    use rimu_embed::{Embedder, HashEmbedder};
    let dir = tempfile::tempdir().unwrap();
    let embedder: Box<dyn Embedder> = Box::new(HashEmbedder::new(64));
    let core = Core::open_with_embedder(dir.path(), embedder).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let trash = core.store().upsert_mailbox(account, "Trash", Some(MailboxRole::Trash)).unwrap();
    let body = "your itinerary for the flight to Oslo departs at noon";
    core.ingest(&at(inbox, 1, Flags::default()), &raw("1@x", "a@x.io", "Trip", body)).unwrap();
    core.ingest(&at(trash, 1, Flags::default()), &raw("2@x", "a@x.io", "Trip copy", &format!("{body} again"))).unwrap();
    core.ingest(&at(inbox, 2, Flags::default()), &raw("3@x", "a@x.io", "Lunch", "pizza on friday")).unwrap();
    while core.index_pending(10).unwrap() > 0 {}

    // The hash embedder scores shared words, so a query sharing most words
    // with the body ranks first even though the keyword query alone (all
    // words required) would not match.
    let query = "itinerary flight Oslo noon departs zzzunknownword";
    assert!(subjects(&core, query).is_empty(), "no vectors yet, and keywords alone do not match");
    assert_eq!(core.embed_pending(None).unwrap(), 3);
    assert_eq!(core.embed_pending(None).unwrap(), 0);
    assert_eq!(subjects(&core, query).first().map(String::as_str), Some("Trip"));
    assert!(!subjects(&core, query).contains(&"Trip copy".to_string()), "Trash stays hidden from semantic hits");
    assert!(subjects(&core, &format!("{query} in:trash")).contains(&"Trip copy".to_string()));

    // Deleting a message removes its vector.
    core.store().remove_copy(inbox, 1).unwrap();
    assert_eq!(core.purge_deleted(account).unwrap().len(), 1);
    assert!(!subjects(&core, query).contains(&"Trip".to_string()));
}

/// Background embedding runs in steps that report the backlog; without
/// semantic search a step does nothing.
#[test]
fn embedding_steps_report_what_is_left() {
    use rimu_embed::{Embedder, HashEmbedder};
    let dir = tempfile::tempdir().unwrap();
    let embedder: Box<dyn Embedder> = Box::new(HashEmbedder::new(64));
    let core = Core::open_with_embedder(dir.path(), embedder).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    for uid in 1..=3 {
        let body = format!("note number {uid}");
        core.ingest(&at(inbox, uid, Flags::default()), &raw(&format!("{uid}@x"), "a@x.io", "Note", &body)).unwrap();
    }
    assert_eq!(core.embed_step(2).unwrap(), rimu_core::EmbedStep { embedded: 0, remaining: 0, indexed: 0 });
    while core.index_pending(10).unwrap() > 0 {}

    assert_eq!(core.embed_step(2).unwrap(), rimu_core::EmbedStep { embedded: 2, remaining: 1, indexed: 3 });
    assert_eq!(core.embed_step(2).unwrap(), rimu_core::EmbedStep { embedded: 1, remaining: 0, indexed: 3 });
    assert_eq!(core.embed_step(2).unwrap(), rimu_core::EmbedStep { embedded: 0, remaining: 0, indexed: 3 });

    drop(core);
    let plain = Core::open(dir.path()).unwrap();
    assert_eq!(plain.embed_step(2).unwrap(), rimu_core::EmbedStep { embedded: 0, remaining: 0, indexed: 0 });
}

/// Semantic search can be switched off and on while the core is open: off,
/// nothing is embedded and searches match by words only; vectors are kept.
#[test]
fn semantic_search_switches_off_and_on() {
    use rimu_embed::{Embedder, HashEmbedder};
    let dir = tempfile::tempdir().unwrap();
    let embedder: Box<dyn Embedder> = Box::new(HashEmbedder::new(64));
    let core = Core::open_with_embedder(dir.path(), embedder).unwrap();
    assert!(core.semantic_active(), "on after opening with an embedder");
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let body = "your itinerary for the flight to Oslo departs at noon";
    core.ingest(&at(inbox, 1, Flags::default()), &raw("1@x", "a@x.io", "Trip", body)).unwrap();
    while core.index_pending(10).unwrap() > 0 {}
    let query = "itinerary flight Oslo noon departs zzzunknownword";

    assert!(!core.set_semantic_active(false));
    assert!(!core.semantic_active());
    assert_eq!(core.embed_step(5).unwrap(), rimu_core::EmbedStep::default(), "nothing is embedded while off");
    assert!(subjects(&core, query).is_empty());

    assert!(core.set_semantic_active(true));
    assert_eq!(core.embed_step(5).unwrap().embedded, 1);
    assert_eq!(subjects(&core, query), vec!["Trip".to_string()]);

    assert!(!core.set_semantic_active(false));
    assert!(subjects(&core, query).is_empty(), "words only while off");
    assert!(core.set_semantic_active(true));
    assert_eq!(subjects(&core, query), vec!["Trip".to_string()], "the vectors were kept");

    drop(core);
    let plain = Core::open(dir.path()).unwrap();
    assert!(!plain.semantic_active());
    assert!(!plain.set_semantic_active(true), "a core opened without a model cannot switch it on");
}

#[test]
fn messages_render_as_safe_documents() {
    let (_dir, core, inbox, ..) = fixture();
    let html_mail = b"Message-ID: <h@x>\r\nSubject: News\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<p onclick=\"evil()\">Hello<script>alert(1)</script> <img src=\"https://tracker.example/p.gif\"> <img src=\"cid:logo\"></p>\r\n";
    let news = core.ingest(&at(inbox, 50, Flags::default()), html_mail).unwrap();

    let blocked = core.render_message(news.doc_id, false).unwrap();
    assert!(blocked.has_remote_content);
    assert!(!blocked.document.contains("<script") && !blocked.document.contains("onclick"), "{}", blocked.document);
    assert!(blocked.document.contains("rimu-cid:logo"));
    assert!(blocked.document.contains("img-src data: rimu-cid:\""), "blocking policy: {}", blocked.document);
    let allowed = core.render_message(news.doc_id, true).unwrap();
    assert!(allowed.document.contains("https:"), "{}", allowed.document);
    assert_eq!(blocked.remote, RemoteState::Blocked);
    assert_eq!(allowed.remote, RemoteState::LoadedOnce);

    let plain = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    let text = core.render_message(plain.doc_id, false).unwrap();
    assert!(text.document.contains("Pizza?") && !text.has_remote_content);
    assert_eq!(core.inline_image(plain.doc_id, "logo").unwrap(), None);
}

#[test]
fn a_translated_render_changes_the_words_and_nothing_else() {
    let (_dir, core, inbox, ..) = fixture();
    let html_mail = "Message-ID: <t@x>\r\nSubject: Привет\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<p onclick=\"evil()\">Доброе <b>утро</b></p><img src=\"https://tracker.example/p.gif\">\r\n";
    let news = core.ingest(&at(inbox, 60, Flags::default()), html_mail.as_bytes()).unwrap();
    let upper = |fragments: &[&str]| -> Vec<String> {
        fragments.iter().map(|f| f.replace("Доброе", "Good").replace("утро", "morning")).collect()
    };

    let translated = core.render_message_translated(news.doc_id, false, &[], Layout::AsSent, &upper).unwrap();
    assert!(translated.document.contains("Good <b>morning</b>"), "{}", translated.document);
    assert!(!translated.document.contains("onclick"));
    let original = core.render_message(news.doc_id, false).unwrap();
    assert!(original.document.contains("Доброе <b>утро</b>"));
    assert_eq!(translated.has_remote_content, original.has_remote_content);
    assert_eq!(translated.remote, original.remote);

    let marked =
        core.render_message_translated(news.doc_id, false, &["morning".to_string()], Layout::AsSent, &upper).unwrap();
    assert!(marked.document.contains("<mark class=\"rimu-match\">morning</mark>"), "{}", marked.document);

    let text = core.message_text(news.doc_id).unwrap();
    assert_eq!(text.subject, "Привет");
    assert!(text.body.contains("Доброе"));

    let plain = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    let pizza =
        |fragments: &[&str]| -> Vec<String> { fragments.iter().map(|f| f.replace("Pizza", "Пицца")).collect() };
    let lunch = core.render_message_translated(plain.doc_id, false, &[], Layout::AsSent, &pizza).unwrap();
    assert!(lunch.document.contains("Пицца?"), "{}", lunch.document);
}

#[test]
fn the_text_that_tells_the_language_is_the_one_shown() {
    let (_dir, core, inbox, ..) = fixture();
    let html =
        "<html><head><title>Notice</title></head><body>親愛的客戶：<br>閣下的服務計劃期限即將屆滿。</body></html>";
    let stub = "Your program does not show HTML messages. Please read this notice on our website.";
    for (index, plain) in ["", stub].into_iter().enumerate() {
        let mail = format!(
            "Message-ID: <shown{index}@x>\r\nSubject: Notice\r\n\
Content-Type: multipart/alternative; boundary=B\r\n\r\n\
--B\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n{plain}\r\n\
--B\r\nContent-Type: text/html; charset=utf-8\r\n\r\n{html}\r\n--B--\r\n"
        );
        let notice = core.ingest(&at(inbox, 60 + index as u32, Flags::default()), mail.as_bytes()).unwrap();
        assert!(core.render_message(notice.doc_id, false).unwrap().document.contains("親愛的客戶"));

        let text = core.message_text(notice.doc_id).unwrap();
        assert_eq!(text.subject, "Notice");
        assert_eq!(text.body.trim(), "親愛的客戶：\n閣下的服務計劃期限即將屆滿。");
    }
}

#[test]
fn text_the_sender_hid_does_not_tell_the_language() {
    let (_dir, core, inbox, ..) = fixture();
    let hidden = "View this message in your browser if the email does not display correctly.";
    let shown = "これは明日の会議についてのお知らせです。会議室は二階にあります。";
    for (index, html) in [
        format!("<div style=\"display:none\">{hidden}</div><p>{shown}</p>"),
        format!("<style>.pre {{ display: none }}</style><div class=pre>{hidden}</div><p>{shown}</p>"),
        format!("<html><head><title>{hidden}</title><body><span style='font-size:0'>{hidden}</span><p>{shown}</p>"),
        format!(
            "<style>div.message{{display:none}}</style><div class=message>{hidden}</div><p class=message>{shown}</p>"
        ),
    ]
    .into_iter()
    .enumerate()
    {
        let mail = format!(
            "Message-ID: <hidden{index}@x>\r\nSubject: Notice\r\nContent-Type: text/html; charset=utf-8\r\n\r\n{html}\r\n"
        );
        let notice = core.ingest(&at(inbox, 60 + index as u32, Flags::default()), mail.as_bytes()).unwrap();
        assert_eq!(core.message_text(notice.doc_id).unwrap().body.trim(), shown, "{html}");
    }
}

#[test]
fn html_mail_whose_head_is_never_closed_has_its_text() {
    let (_dir, core, inbox, ..) = fixture();
    let mail = "Message-ID: <open-head@x>\r\nSubject: Notice\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<html><head><meta charset=utf-8><body><div>親愛的客戶：閣下的服務計劃期限即將屆滿。</div></body></html>\r\n";
    let notice = core.ingest(&at(inbox, 60, Flags::default()), mail.as_bytes()).unwrap();
    assert!(core.message_text(notice.doc_id).unwrap().body.contains("親愛的客戶"));
    let row = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Notice").unwrap();
    assert!(row.preview.contains("親愛的客戶"), "{}", row.preview);
}

#[test]
fn a_simplified_render_drops_the_layout_and_keeps_what_was_found() {
    let (_dir, core, inbox, ..) = fixture();
    let html_mail = "Message-ID: <s@x>\r\nSubject: Digest\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<div style=\"display:none\">Preheader</div><table bgcolor=\"#ffffff\"><tr><td style=\"color:#333\">Hello <b>there</b></td></tr></table>\
<img src=\"https://cdn.example/hero.png\" width=\"600\" height=\"200\">\r\n";
    let news = core.ingest(&at(inbox, 60, Flags::default()), html_mail.as_bytes()).unwrap();

    let as_sent = core.render_message(news.doc_id, false).unwrap();
    assert!(as_sent.is_html && !as_sent.simplified);
    assert_eq!(as_sent.dark_mode, DarkModeBody::LightPaper);
    assert_eq!(core.render_message_laid_out(news.doc_id, false, &[], Layout::AsSent).unwrap(), as_sent);

    let simple = core.render_message_laid_out(news.doc_id, false, &["there".to_string()], Layout::Simplified).unwrap();
    assert!(simple.is_html && simple.simplified);
    assert_eq!(simple.dark_mode, DarkModeBody::FollowsApp);
    assert!(simple.document.contains("<body class=\"rimu-text rimu-simple\">"), "{}", simple.document);
    assert!(simple.document.contains("Hello <b><mark class=\"rimu-match\">there</mark></b>"), "{}", simple.document);
    assert!(!simple.document.contains("Preheader") && !simple.document.contains("<table"));
    assert_eq!(simple.has_remote_content, as_sent.has_remote_content);
    assert_eq!(simple.remote_images, as_sent.remote_images);
    assert_eq!(simple.remote, as_sent.remote);

    // Plain text is the same in both layouts and cannot be simplified.
    let plain = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    let text = core.render_message_laid_out(plain.doc_id, false, &[], Layout::Simplified).unwrap();
    assert!(!text.is_html && !text.simplified);
    assert_eq!(text, core.render_message(plain.doc_id, false).unwrap());
}

#[test]
fn replies_address_the_right_people_and_quote_the_original() {
    let (_dir, core, inbox, archive, trash) = fixture();
    let raw =
        b"Message-ID: <r@x>\r\nFrom: Anna <anna@example.com>\r\nTo: Me <ME@example.com>, Bob <bob@example.com>\r\n\
Cc: carol@example.com, anna@example.com\r\nSubject: Plan\r\n\r\nLine one\r\n\r\nLine two\r\n";
    let msg = core.ingest(&at(inbox, 70, Flags::default()), raw).unwrap();

    let single = core.reply_draft(msg.doc_id, false).unwrap();
    assert_eq!(single.to.iter().map(|a| a.email.clone().unwrap()).collect::<Vec<_>>(), vec!["anna@example.com"]);
    assert!(single.cc.is_empty());
    assert_eq!((single.subject.as_str(), single.in_reply_to), ("Re: Plan", Some(msg.doc_id)));
    assert_eq!(single.markdown, "\n\n", "the original travels apart from the Markdown");
    let quoted = single.quoted.clone().expect("the original");
    assert_eq!(quoted.text, "Anna <anna@example.com> wrote:\n\n> Line one\n>\n> Line two\n");
    assert!(quoted.html.contains("Line one"), "{}", quoted.html);

    let all = core.reply_draft(msg.doc_id, true).unwrap();
    assert_eq!(
        all.to.iter().map(|a| a.email.clone().unwrap()).collect::<Vec<_>>(),
        vec!["anna@example.com", "bob@example.com"]
    );
    assert_eq!(
        all.cc.iter().map(|a| a.email.clone().unwrap()).collect::<Vec<_>>(),
        vec!["carol@example.com"],
        "no self, no repeats"
    );

    let details = core.message_details(msg.doc_id).unwrap();
    assert_eq!((details.to.len(), details.cc.len(), details.mailbox), (2, 2, Some(inbox)));
    assert!(core.preview_markdown("**hi**").contains("<strong>hi</strong>"));

    // Without an inbox copy the default mailbox falls back by rank.
    let archived = core.store().list_mailbox(archive, 0, 10).unwrap()[0].doc_id;
    assert_eq!(core.default_mailbox(archived).unwrap(), Some(archive));
    let trashed = core.store().list_mailbox(trash, 0, 10).unwrap()[0].doc_id;
    assert_eq!(core.default_mailbox(trashed).unwrap(), Some(trash));
    assert_eq!(core.default_mailbox(9999).unwrap(), None);
}

#[test]
fn thread_actions_cover_every_message_of_the_conversation_in_that_mailbox() {
    let (_dir, core, inbox, archive, _) = fixture();
    let first = core.ingest(&at(inbox, 80, Flags::default()), &raw("t1@x", "a@x.io", "Topic", "one")).unwrap();
    let reply = b"Message-ID: <t2@x>\r\nIn-Reply-To: <t1@x>\r\nReferences: <t1@x>\r\nFrom: b@x.io\r\nSubject: Re: Topic\r\n\r\ntwo\r\n";
    let second = core.ingest(&at(inbox, 81, Flags::default()), reply).unwrap();
    assert_eq!(first.thread, second.thread);
    while core.index_pending(10).unwrap() > 0 {}

    let read = core.set_thread_flags(inbox, first.thread, Flags::SEEN, Flags::default(), Duration::ZERO).unwrap();
    assert_eq!(read.len(), 2);
    assert!(core
        .set_thread_flags(inbox, first.thread, Flags::SEEN, Flags::default(), Duration::ZERO)
        .unwrap()
        .is_empty());

    let moved = core.move_thread_to_role(inbox, first.thread, MailboxRole::Archive, Duration::ZERO).unwrap();
    assert_eq!(moved.len(), 2);
    assert!(core.store().thread_members_in(inbox, first.thread).unwrap().is_empty());
    assert_eq!(subject_set(&core, "topic in:archive").len(), 2);
    for action in moved {
        assert!(core.undo(action).unwrap());
    }
    assert_eq!(core.store().thread_members_in(inbox, first.thread).unwrap().len(), 2);
    assert!(core.store().list_mailbox(archive, 0, 10).unwrap().iter().all(|m| !m.subject.contains("Topic")));

    // Moving to any folder of the account, undone as one.
    let account = core.store().mailbox(inbox).unwrap().account;
    let label = core.store().upsert_mailbox(account, "Clients/Acme", None).unwrap();
    let moved = core.move_thread_to(inbox, first.thread, label, Duration::ZERO).unwrap();
    assert_eq!(moved.len(), 2);
    assert_eq!(
        core.store().thread_members_in(label, first.thread).unwrap().len(),
        0,
        "placeholders until the server confirms"
    );
    assert!(core.store().thread_members_in(inbox, first.thread).unwrap().is_empty());
    assert!(core.move_thread_to(inbox, first.thread, inbox, Duration::ZERO).unwrap().is_empty(), "already there");
    for action in moved {
        assert!(core.undo(action).unwrap());
    }
    assert_eq!(core.store().thread_members_in(inbox, first.thread).unwrap().len(), 2);
    let other = core.store().add_account("other@example.com", "Other").unwrap();
    let foreign = core.store().upsert_mailbox(other, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    assert!(matches!(
        core.move_thread_to(inbox, first.thread, foreign, Duration::ZERO),
        Err(CoreError::DifferentAccounts)
    ));
}

#[test]
fn in_finds_a_mailbox_by_its_readable_name() {
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().mailbox(inbox).unwrap().account;
    // "Счета" and "R&D" as a server lists them.
    let bills = core.store().upsert_mailbox(account, "&BCEERwQ1BEIEMA-", None).unwrap();
    let research = core.store().upsert_mailbox(account, "R&-D", None).unwrap();
    core.ingest(&at(bills, 1, Flags::default()), &raw("u1@x", "a@x.io", "Electricity", "bill")).unwrap();
    core.ingest(&at(research, 1, Flags::default()), &raw("u2@x", "a@x.io", "Prototype", "notes")).unwrap();
    while core.index_pending(10).unwrap() > 0 {}

    assert_eq!(subjects(&core, "in:Счета"), vec!["Electricity"]);
    assert_eq!(subjects(&core, "in:счет"), vec!["Electricity"], "a fragment, ignoring case");
    assert_eq!(subjects(&core, "in:R&D"), vec!["Prototype"]);
    assert_eq!(subjects(&core, "in:\"&BCEERwQ1BEIEMA-\""), vec!["Electricity"], "the wire name still works");
}

/// `in:` finds a folder by what it is for, whatever the server calls it; on
/// Gmail the archive is All Mail without the inbox.
#[test]
fn in_finds_a_folder_by_its_role() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let store = core.store();
    let gmail = store.add_account("me@gmail.com", "Me").unwrap();
    let work = store.add_account("me@work.example", "Me").unwrap();
    let mailbox = |account, name: &str, role| store.upsert_mailbox(account, name, role).unwrap();
    let gmail_inbox = mailbox(gmail, "INBOX", Some(MailboxRole::Inbox));
    let all_mail = mailbox(gmail, "[Gmail]/All Mail", Some(MailboxRole::All));
    let label = mailbox(gmail, "Receipts", None);
    let work_inbox = mailbox(work, "INBOX", Some(MailboxRole::Inbox));
    let old = mailbox(work, "Old", Some(MailboxRole::Archive));
    let junk = mailbox(work, "Junk Email", Some(MailboxRole::Junk));
    let deleted = mailbox(work, "Deleted Items", Some(MailboxRole::Trash));
    let project = mailbox(work, "Project archive", None);
    let places: [(&str, &[MailboxId]); 8] = [
        ("Kept in the inbox", &[gmail_inbox, all_mail]),
        ("Archived", &[all_mail]),
        ("Archived receipt", &[all_mail, label]),
        ("Work today", &[work_inbox]),
        ("Work before", &[old]),
        ("Win a prize", &[junk]),
        ("Thrown away", &[deleted]),
        ("Plan", &[project]),
    ];
    for (n, (subject, mailboxes)) in places.iter().enumerate() {
        for mailbox in *mailboxes {
            let mail = raw(&format!("{n}@x"), "a@x.io", subject, "text");
            core.ingest(&at(*mailbox, n as u32 + 1, Flags::default()), &mail).unwrap();
        }
    }
    while core.index_pending(10).unwrap() > 0 {}

    let archived = vec!["Archived", "Archived receipt", "Plan", "Work before"];
    assert_eq!(subject_set(&core, "in:archive"), archived, "by role, and by name");
    assert_eq!(subject_set(&core, "folder:Archive"), archived);
    assert_eq!(subject_set(&core, "in:archive in:receipts"), vec!["Archived receipt"]);
    assert_eq!(subject_set(&core, "-in:archive"), vec!["Kept in the inbox", "Work today"]);
    for query in ["in:spam", "in:junk", "in:Spam", "in:\"junk email\""] {
        assert_eq!(subject_set(&core, query), vec!["Win a prize"], "{query}");
    }
    for query in ["in:trash", "in:bin", "in:deleted"] {
        assert_eq!(subject_set(&core, query), vec!["Thrown away"], "{query}");
    }
    assert_eq!(subject_set(&core, "in:\"all mail\"").len(), 3);
    assert!(subjects(&core, "in:nowhere").is_empty());
}

#[test]
fn a_conversation_takes_and_loses_labels_without_leaving_its_mailbox() {
    let (_dir, core, inbox, ..) = fixture();
    let first = core.ingest(&at(inbox, 80, Flags::default()), &raw("l1@x", "a@x.io", "Labels", "one")).unwrap();
    let reply = b"Message-ID: <l2@x>\r\nIn-Reply-To: <l1@x>\r\nReferences: <l1@x>\r\nFrom: b@x.io\r\nSubject: Re: Labels\r\n\r\ntwo\r\n";
    core.ingest(&at(inbox, 81, Flags::default()), reply).unwrap();
    let account = core.store().mailbox(inbox).unwrap().account;
    let label = core.store().upsert_mailbox(account, "Clients", None).unwrap();
    assert!(core.thread_labels(first.thread).unwrap().is_empty());

    let added = core.add_thread_label(inbox, first.thread, label, Duration::ZERO).unwrap();
    assert_eq!(added.len(), 2);
    assert_eq!(core.thread_labels(first.thread).unwrap(), vec![label], "shown before the server knows");
    assert_eq!(core.store().thread_members_in(inbox, first.thread).unwrap().len(), 2, "still in the inbox");
    assert!(core.add_thread_label(inbox, first.thread, label, Duration::ZERO).unwrap().is_empty(), "already labelled");
    assert!(core.add_thread_label(inbox, first.thread, inbox, Duration::ZERO).unwrap().is_empty());

    // Undone as one while it is still queued.
    for action in added {
        assert!(core.undo(action).unwrap());
    }
    assert!(core.thread_labels(first.thread).unwrap().is_empty());

    // Once the server confirmed the label it can be taken off again, and that undone.
    let added = core.add_thread_label(inbox, first.thread, label, Duration::ZERO).unwrap();
    for (index, action) in added.into_iter().enumerate() {
        core.store().complete_action(action, Some(10 + index as u32)).unwrap();
    }
    let removed = core.remove_thread_label(first.thread, label, Duration::ZERO).unwrap();
    assert_eq!(removed.len(), 2);
    assert!(core.thread_labels(first.thread).unwrap().is_empty());
    assert_eq!(core.store().thread_members_in(inbox, first.thread).unwrap().len(), 2);
    for action in removed {
        assert!(core.undo(action).unwrap());
    }
    assert_eq!(core.thread_labels(first.thread).unwrap(), vec![label]);

    let other = core.store().add_account("other@example.com", "Other").unwrap();
    let foreign = core.store().upsert_mailbox(other, "Clients", None).unwrap();
    assert!(matches!(
        core.add_thread_label(inbox, first.thread, foreign, Duration::ZERO),
        Err(CoreError::DifferentAccounts)
    ));
}

/// Gmail's `Authentication-Results` field for mail from example.com, with
/// the given DMARC result.
fn gmail_results(dmarc: &str) -> String {
    format!(
        "Authentication-Results: mx.google.com;\r\n       dkim=pass header.i=@example.com header.s=s1;\r\n       \
         spf=pass (google.com: domain of anna@example.com designates 192.0.2.1 as permitted sender) \
         smtp.mailfrom=anna@example.com;\r\n       dmarc={dmarc} (p=REJECT sp=REJECT dis=NONE) header.from=example.com\r\n"
    )
}

/// An HTML message from `from` with a remote image and a tracking pixel,
/// after the given extra header lines.
fn remote_mail(id: &str, headers: &str, from: &str) -> Vec<u8> {
    format!(
        "{headers}Message-ID: <{id}>\r\nFrom: {from}\r\nSubject: Chart\r\n\
         Content-Type: text/html; charset=utf-8\r\n\r\n\
         <p>Hi</p><img src=\"https://cdn.example/chart.png\"><img src=\"https://t.example/open.gif\" width=\"1\" \
         height=\"1\">\r\n"
    )
    .into_bytes()
}

/// The fixture with the account on Gmail's IMAP host and a Junk and a Sent
/// mailbox; returns the core, the inbox, the junk and the sent mailbox.
fn gmail_fixture() -> (tempfile::TempDir, Core, MailboxId, MailboxId, MailboxId) {
    let (dir, core, inbox, ..) = fixture();
    let account = core.store().accounts().unwrap()[0].id;
    core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
    let junk = core.store().upsert_mailbox(account, "[Gmail]/Spam", Some(MailboxRole::Junk)).unwrap();
    let sent = core.store().upsert_mailbox(account, "[Gmail]/Sent Mail", Some(MailboxRole::Sent)).unwrap();
    (dir, core, inbox, junk, sent)
}

#[test]
fn remote_content_follows_the_sender_rule_and_trackers_never_load() {
    let (_dir, core, inbox, ..) = gmail_fixture();
    let mail = remote_mail("r@x", &gmail_results("pass"), "Anna <Anna@Example.com>");
    let doc = core.ingest(&at(inbox, 60, Flags::default()), &mail).unwrap().doc_id;

    let blocked = core.render_message(doc, false).unwrap();
    assert_eq!((blocked.remote, blocked.sender_trust), (RemoteState::Blocked, SenderTrust::Verified));
    assert_eq!((blocked.remote_images, blocked.trackers), (1, 1));
    assert_eq!(blocked.sender.as_deref(), Some("anna@example.com"));
    assert!(blocked.document.contains("img-src data: rimu-cid:\""));

    core.set_remote_sender("ANNA@example.com", true).unwrap();
    let always = core.render_message(doc, false).unwrap();
    assert_eq!((always.remote, always.sender_trust), (RemoteState::AlwaysForSender, SenderTrust::Verified));
    assert!(always.document.contains("img-src data: rimu-cid: https: http:"), "{}", always.document);
    assert!(always.document.contains("cdn.example/chart.png"));
    assert!(!always.document.contains("t.example"), "trackers stay out: {}", always.document);
    assert_eq!(always.trackers, 1);

    core.set_remote_sender("anna@example.com", false).unwrap();
    assert_eq!(core.render_message(doc, false).unwrap().remote, RemoteState::Blocked);
    assert_eq!(core.render_message(doc, true).unwrap().remote, RemoteState::LoadedOnce);
}

#[test]
fn an_always_rule_applies_only_to_mail_the_provider_verified() {
    let (_dir, core, inbox, ..) = gmail_fixture();
    core.set_remote_sender("anna@example.com", true).unwrap();
    let forged = "Authentication-Results: mx.evil.example; dmarc=pass header.from=example.com\r\n";
    let cases = [
        ("no results", String::new()),
        ("dmarc failed", gmail_results("fail")),
        ("another server's results", forged.to_string()),
        ("results above the provider's", format!("{forged}{}", gmail_results("fail"))),
    ];
    for (uid, (name, headers)) in cases.into_iter().enumerate() {
        let mail = remote_mail(&format!("u{uid}@x"), &headers, "Anna <anna@example.com>");
        let doc = core.ingest(&at(inbox, 70 + uid as u32, Flags::default()), &mail).unwrap().doc_id;
        let rendered = core.render_message(doc, false).unwrap();
        assert_eq!(
            (rendered.remote, rendered.sender_trust),
            (RemoteState::Blocked, SenderTrust::NotVerified),
            "{name}"
        );
        assert!(rendered.document.contains("img-src data: rimu-cid:\""), "{name}");
        assert_eq!(rendered.sender.as_deref(), Some("anna@example.com"), "{name}");
        let once = core.render_message(doc, true).unwrap();
        assert_eq!((once.remote, once.sender_trust), (RemoteState::LoadedOnce, SenderTrust::NotVerified), "{name}");
    }

    // Two authors: DMARC speaks for one domain only.
    let two = remote_mail("two@x", &gmail_results("pass"), "anna@example.com, eve@evil.example");
    let doc = core.ingest(&at(inbox, 80, Flags::default()), &two).unwrap().doc_id;
    let rendered = core.render_message(doc, false).unwrap();
    assert_eq!((rendered.remote, rendered.sender_trust), (RemoteState::Blocked, SenderTrust::NotVerified));

    // No usable From address.
    let nobody = remote_mail("nobody@x", &gmail_results("pass"), "undisclosed-recipients:;");
    let doc = core.ingest(&at(inbox, 81, Flags::default()), &nobody).unwrap().doc_id;
    let rendered = core.render_message(doc, false).unwrap();
    assert_eq!(
        (rendered.remote, rendered.sender_trust, rendered.sender),
        (RemoteState::Blocked, SenderTrust::NoSender, None)
    );
    assert_eq!(core.render_message(doc, true).unwrap().remote, RemoteState::LoadedOnce);
}

#[test]
fn mail_in_junk_never_loads_by_itself() {
    let (_dir, core, inbox, junk, _sent) = gmail_fixture();
    core.set_remote_sender("anna@example.com", true).unwrap();
    let mail = remote_mail("j@x", &gmail_results("pass"), "Anna <anna@example.com>");
    let doc = core.ingest(&at(junk, 1, Flags::default()), &mail).unwrap().doc_id;
    let rendered = core.render_message(doc, false).unwrap();
    assert_eq!((rendered.remote, rendered.sender_trust), (RemoteState::Blocked, SenderTrust::Junk));
    let once = core.render_message(doc, true).unwrap();
    assert_eq!((once.remote, once.sender_trust), (RemoteState::LoadedOnce, SenderTrust::Junk));

    // A copy elsewhere does not lift it while one is in Junk.
    core.ingest(&at(inbox, 90, Flags::default()), &mail).unwrap();
    assert_eq!(core.render_message(doc, false).unwrap().sender_trust, SenderTrust::Junk);

    // Junk wins over an unverified sender too.
    let unverified = remote_mail("j2@x", "", "Anna <anna@example.com>");
    let doc = core.ingest(&at(junk, 2, Flags::default()), &unverified).unwrap().doc_id;
    assert_eq!(core.render_message(doc, false).unwrap().sender_trust, SenderTrust::Junk);
}

#[test]
fn a_sender_is_verified_only_where_the_provider_vouches() {
    let (_dir, core, inbox, junk, _sent) = gmail_fixture();
    let mail = |id: &str, dmarc: &str| remote_mail(id, &gmail_results(dmarc), "Anna <anna@example.com>");
    let verified = |mailbox, uid, raw: &[u8]| {
        let doc = core.ingest(&at(mailbox, uid, Flags::default()), raw).unwrap().doc_id;
        core.is_sender_verified(doc).unwrap()
    };
    assert!(verified(inbox, 100, &mail("v1@x", "pass")));
    assert!(!verified(inbox, 101, &mail("v2@x", "fail")));
    assert!(!verified(inbox, 102, &remote_mail("v3@x", "", "anna@example.com")));
    assert!(!verified(junk, 103, &mail("v4@x", "pass")));
    assert!(core.is_sender_verified(987_654).is_err());
}

#[test]
fn the_users_own_sent_mail_and_unknown_servers() {
    let (_dir, core, _inbox, _junk, sent) = gmail_fixture();
    core.set_remote_sender("me@example.com", true).unwrap();
    // A copy in Sent was written by the user: no provider results needed.
    let mail = remote_mail("s@x", "", "Me <me@example.com>");
    let doc = core.ingest(&at(sent, 1, Flags::SEEN), &mail).unwrap().doc_id;
    let rendered = core.render_message(doc, false).unwrap();
    assert_eq!((rendered.remote, rendered.sender_trust), (RemoteState::AlwaysForSender, SenderTrust::Verified));

    // An account on another server trusts only that server's own results.
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().accounts().unwrap()[0].id;
    core.set_remote_sender("anna@example.com", true).unwrap();
    let mail = remote_mail(
        "o@x",
        "Authentication-Results: mx.example.org; dmarc=pass header.from=example.com\r\n",
        "anna@example.com",
    );
    let doc = core.ingest(&at(inbox, 95, Flags::default()), &mail).unwrap().doc_id;
    assert_eq!(core.render_message(doc, false).unwrap().sender_trust, SenderTrust::NotVerified, "no IMAP host");
    core.store().set_imap_server(account, "imap.example.org", 993).unwrap();
    assert_eq!(core.render_message(doc, false).unwrap().remote, RemoteState::AlwaysForSender);
    core.store().set_imap_server(account, "imap.other.org", 993).unwrap();
    assert_eq!(core.render_message(doc, false).unwrap().sender_trust, SenderTrust::NotVerified);
}

#[test]
fn known_trackers_stay_out_when_remote_content_loads() {
    let (_dir, core, inbox, ..) = fixture();
    let mail = b"Message-ID: <k@x>\r\nFrom: News <news@shop.example>\r\nSubject: Sale\r\n\
Content-Type: text/html; charset=utf-8\r\n\r\n\
<p>Sale</p><img src=\"https://us5.list-manage.com/track/open.php?u=1\" width=\"600\" height=\"10\">\
<img src=\"https://t.example/p.gif\" width=\"1\">\r\n";
    let doc = core.ingest(&at(inbox, 61, Flags::default()), mail).unwrap().doc_id;
    for load_once in [false, true] {
        let rendered = core.render_message(doc, load_once).unwrap();
        assert_eq!((rendered.remote_images, rendered.trackers), (0, 2));
        assert_eq!(rendered.tracker_names, ["Mailchimp"]);
        assert_eq!(rendered.blocked_trackers.len(), 2);
        assert_eq!(rendered.blocked_trackers[1].vendor, None);
        assert!(!rendered.document.contains("list-manage"), "{}", rendered.document);
    }
}

#[test]
fn a_stored_list_newer_than_the_bundled_one_is_used_after_reopening() {
    let dir = tempfile::tempdir().unwrap();
    let bundled = rimu_render::TrackerList::bundled();
    {
        let core = Core::open(dir.path()).unwrap();
        assert_eq!(core.tracker_lists().current().1, rimu_render::ListSource::Bundled);
        let newer = bundled.revision() + 1;
        let body =
            format!("rimu-tracker-list 1\nrevision {newer}\nupdated 2027-01-01\nvendor Acme\nmatch acme.example\n");
        let list = rimu_store::CachedTrackerList { body, revision: newer, fetched_at: 5 };
        core.store().store_tracker_list("https://lists.example/t.txt", &list, None, None).unwrap();
    }
    let core = Core::open(dir.path()).unwrap();
    let (list, source) = core.tracker_lists().current();
    assert_eq!((list.revision(), source), (bundled.revision() + 1, rimu_render::ListSource::Downloaded));
    assert_eq!(list.vendor_for("https://x.acme.example/o.gif"), Some("Acme"));
}

#[test]
fn removing_an_account_deletes_its_mail_and_search_entries() {
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().mailbox(inbox).unwrap().account;
    let other = core.store().add_account("other@example.com", "Other").unwrap();
    let other_inbox = core.store().upsert_mailbox(other, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let kept = core
        .ingest(
            &at(other_inbox, 1, Flags::default()),
            b"Message-ID: <keep@x>\r\nFrom: a@example.com\r\nSubject: Keepsake\r\n\r\nStays here.\r\n",
        )
        .unwrap();
    while core.index_pending(50).unwrap() > 0 {}
    assert!(!subjects(&core, "Pizza").is_empty());

    core.store().set_display_name(account, "Renamed").unwrap();
    assert_eq!(core.store().account(account).unwrap().display_name, "Renamed");

    assert!(core.remove_account(account).unwrap() > 0);
    assert!(core.store().account(account).is_err());
    assert!(subjects(&core, "Pizza").is_empty());
    assert_eq!(subjects(&core, "Keepsake"), vec!["Keepsake".to_string()]);
    assert!(core.store().raw_message(kept.doc_id).is_ok());
    assert!(core.remove_account(account).is_err());
}

#[test]
fn forwarding_carries_the_text_and_the_attachments() {
    let (_dir, core, inbox, ..) = fixture();
    let mail = b"Message-ID: <f@x>\r\nFrom: Anna <anna@example.com>\r\nTo: me@example.com\r\nSubject: Plan\r\n\
Date: Mon, 16 Nov 2026 10:00:00 +0000\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=\"b\"\r\n\r\n\
--b\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nSee the notes.\r\n\
--b\r\nContent-Type: text/plain; name=\"notes.txt\"\r\nContent-Disposition: attachment; filename=\"notes.txt\"\r\n\r\nline one\r\n\
--b--\r\n";
    let doc = core.ingest(&at(inbox, 70, Flags::default()), mail).unwrap().doc_id;

    let forward = core.forward_draft(doc).unwrap();
    assert!(forward.to.is_empty() && forward.cc.is_empty() && forward.in_reply_to.is_none());
    assert_eq!(forward.subject, "Fwd: Plan");
    assert_eq!(forward.markdown, "\n\n", "only the lines to type in");
    let quoted = forward.quoted.clone().expect("a forward carries its original");
    assert_eq!(
        quoted.text,
        "---------- Forwarded message ----------\nFrom: Anna <anna@example.com>\nDate: 16 Nov 2026 10:00 UTC\n\
         Subject: Plan\nTo: me@example.com\n\nSee the notes.\n"
    );
    assert_eq!(
        quoted.html,
        "<div>---------- Forwarded message ----------<br>From: Anna &lt;anna@example.com&gt;<br>\
         Date: 16 Nov 2026 10:00 UTC<br>Subject: Plan<br>To: me@example.com</div><br>\n<!--rimu-original-->\n\
         <div style=\"white-space:pre-wrap\">See the notes.</div>"
    );
    assert_eq!(forward.attachments.len(), 1);
    assert_eq!(
        (forward.attachments[0].filename.as_str(), forward.attachments[0].inline_cid.clone()),
        ("notes.txt", None)
    );
    assert!(String::from_utf8_lossy(&forward.attachments[0].data).contains("line one"));
}

#[test]
fn a_draft_from_another_client_becomes_an_editable_local_draft() {
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().mailbox(inbox).unwrap().account;
    let drafts = core.store().upsert_mailbox(account, "Drafts", Some(MailboxRole::Drafts)).unwrap();
    let mail = b"Message-ID: <foreign-draft@x>\r\nFrom: me@example.com\r\nTo: anna@example.com\r\nCc: bob@example.com\r\n\
In-Reply-To: <1@x>\r\nSubject: Re: Invoice for November\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nHalf written.\r\n";
    let doc = core.ingest(&at(drafts, 1, Flags::SEEN), mail).unwrap().doc_id;
    let answered =
        core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Invoice for November");

    let id = core.edit_draft_message(doc).unwrap().expect("a draft");
    let draft = core.store().draft(id).unwrap();
    assert_eq!((draft.to, draft.cc), (vec!["anna@example.com".to_string()], vec!["bob@example.com".to_string()]));
    assert_eq!((draft.subject.as_str(), draft.markdown.trim()), ("Re: Invoice for November", "Half written."));
    assert_eq!(draft.in_reply_to, answered.map(|m| m.doc_id), "it still answers the stored message");
    assert_eq!(core.edit_draft_message(doc).unwrap(), Some(id), "asking again gives the same draft");
    assert_eq!(core.store().drafts().unwrap().len(), 1);
    assert!(core.store().drafts_to_upload(account).unwrap().is_empty(), "nothing to upload until it is edited");
    let listed = core.store().list_conversations(rimu_store::Scope::Mailbox(drafts), 0, 10).unwrap();
    assert!(listed.is_empty(), "the server copy is hidden behind the local draft");

    let lunch = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    assert_eq!(core.edit_draft_message(lunch.doc_id).unwrap(), None, "ordinary mail is not a draft");
}

/// A draft another client formatted keeps its bold text, links and inline
/// pictures, and one Rimu uploaded from another computer keeps its Markdown.
#[test]
fn a_formatted_draft_from_another_client_keeps_its_formatting() {
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().mailbox(inbox).unwrap().account;
    let drafts = core.store().upsert_mailbox(account, "Drafts", Some(MailboxRole::Drafts)).unwrap();
    let mail = b"Message-ID: <formatted@x>\r\nFrom: me@example.com\r\nTo: anna@example.com\r\nSubject: Plan\r\n\
MIME-Version: 1.0\r\nContent-Type: multipart/related; boundary=r\r\n\r\n--r\r\n\
Content-Type: multipart/alternative; boundary=a\r\n\r\n--a\r\nContent-Type: text/plain\r\n\r\nSee the plan [image: map.png]\r\n\
--a\r\nContent-Type: text/html\r\n\r\n<div>See <b>the</b> <a href=\"https://x.io/plan\">plan</a></div>\
<div><img src=\"cid:map@x\" alt=\"map.png\"></div>\r\n--a--\r\n--r\r\nContent-Type: image/png; name=\"map.png\"\r\n\
Content-ID: <map@x>\r\nContent-Disposition: inline; filename=\"map.png\"\r\nContent-Transfer-Encoding: base64\r\n\r\niVBORw0KGgo=\r\n--r--\r\n";
    let doc = core.ingest(&at(drafts, 1, Flags::SEEN), mail).unwrap().doc_id;
    let draft = core.store().draft(core.edit_draft_message(doc).unwrap().expect("a draft")).unwrap();
    assert_eq!(draft.markdown, "See **the** [plan](https://x.io/plan)\n![map.png](cid:map@x)");
    assert_eq!(draft.attachments.len(), 1);
    let picture = &draft.attachments[0];
    assert_eq!((picture.filename.as_str(), picture.inline_cid.as_deref()), ("map.png", Some("map@x")));
    assert_eq!(picture.data, b"\x89PNG\r\n\x1a\n");

    let own = rimu_store::DraftContent {
        markdown: "One *two*\n* a\n* b\n\n| x | y |\n|---|---|\n| 1 | 2 |".to_string(),
        attachments: Vec::new(),
        ..draft
    };
    let saved = core.store().save_draft(None, &own, 100).unwrap();
    let (raw, _) = core.saved_draft_message(saved, account, "rimu-draft-own@example.com").unwrap().expect("a draft");
    let doc = core.ingest(&at(drafts, 2, Flags::SEEN), &raw).unwrap().doc_id;
    let reopened = core.store().draft(core.edit_draft_message(doc).unwrap().expect("a draft")).unwrap();
    assert_eq!(reopened.markdown.trim(), own.markdown, "the Markdown as it was typed");
}

#[test]
fn bcc_survives_the_server_copy_of_a_draft_but_not_the_sent_message() {
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().mailbox(inbox).unwrap().account;
    let drafts = core.store().upsert_mailbox(account, "Drafts", Some(MailboxRole::Drafts)).unwrap();
    let content = rimu_store::DraftContent {
        account,
        from: None,
        to: vec!["anna@example.com".to_string()],
        cc: Vec::new(),
        bcc: vec!["boss@example.com".to_string()],
        subject: "Plans".to_string(),
        markdown: "Soon.".to_string(),
        in_reply_to: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let saved = core.store().save_draft(None, &content, 100).unwrap();
    let (raw, _) = core.saved_draft_message(saved, account, "rimu-draft-bcc@example.com").unwrap().expect("a draft");
    assert!(String::from_utf8_lossy(&raw).lines().any(|line| line.to_lowercase().starts_with("bcc:")));

    // Another device finds the server copy in Drafts and opens it: the Bcc is still there.
    let doc = core.ingest(&at(drafts, 1, Flags::SEEN), &raw).unwrap().doc_id;
    let reopened = core.edit_draft_message(doc).unwrap().expect("a draft");
    assert_eq!(core.store().draft(reopened).unwrap().bcc, ["boss@example.com"]);

    // The message that is queued for SMTP never carries the header.
    let sent = core
        .send(
            &rimu_core::Draft {
                account,
                from: None,
                to: vec![rimu_model::Address { name: None, email: Some("anna@example.com".into()) }],
                cc: Vec::new(),
                bcc: vec![rimu_model::Address { name: None, email: Some("boss@example.com".into()) }],
                subject: "Plans".into(),
                markdown: "Soon.".into(),
                in_reply_to: None,
                forward_of: None,
                quoted: None,
                attachments: Vec::new(),
                encrypt: false,
                may_hold_original: false,
                adds_signature: None,
            },
            std::time::Duration::from_secs(5),
        )
        .unwrap();
    let queued = String::from_utf8_lossy(&core.store().outgoing_raw(sent).unwrap()).to_lowercase();
    assert!(!queued.lines().any(|line| line.starts_with("bcc:")) && !queued.contains("boss@example.com"));
}

#[test]
fn a_draft_moved_to_another_account_after_listing_is_not_rendered_for_the_old_one() {
    let (_dir, core, inbox, ..) = fixture();
    let first = core.store().mailbox(inbox).unwrap().account;
    let second = core.store().add_account("other@example.com", "Other").unwrap();
    let content = |account| rimu_store::DraftContent {
        account,
        from: None,
        to: vec!["anna@example.com".to_string()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Plans".to_string(),
        markdown: "Soon.".to_string(),
        in_reply_to: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = core.store().save_draft(None, &content(first), 100).unwrap();
    let listed = core.store().drafts_to_upload(first).unwrap();
    assert_eq!(listed.len(), 1);

    // The user picks the other account while the first account's sync is between listing and loading.
    core.store().save_draft(Some(id), &content(second), 100).unwrap();
    assert_eq!(core.saved_draft_message(id, first, &listed[0].message_id).unwrap(), None);
    assert!(!core.store().mark_draft_uploaded(id, listed[0].revision).unwrap());

    // The second account renders it, with the revision to acknowledge.
    let (raw, revision) = core.saved_draft_message(id, second, &listed[0].message_id).unwrap().expect("a draft");
    assert!(String::from_utf8_lossy(&raw).contains("Soon."));
    assert!(revision > listed[0].revision);
    assert!(core.store().mark_draft_uploaded(id, revision).unwrap());
    assert!(core.store().drafts_to_upload(second).unwrap().is_empty());

    // A draft deleted after listing is skipped too.
    core.store().delete_draft(id).unwrap();
    assert_eq!(core.saved_draft_message(id, second, &listed[0].message_id).unwrap(), None);
}

#[test]
fn a_queued_message_with_a_very_long_text_reopens_in_full() {
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().mailbox(inbox).unwrap().account;
    let text = "word ".repeat(30_000).trim_end().to_string();
    assert_eq!(text.chars().count(), 149_999);
    let id = core
        .send(
            &rimu_core::Draft {
                account,
                from: None,
                to: vec![rimu_model::Address { name: None, email: Some("anna@example.com".into()) }],
                cc: Vec::new(),
                bcc: Vec::new(),
                subject: "Long".into(),
                markdown: text.clone(),
                in_reply_to: None,
                forward_of: None,
                quoted: None,
                attachments: Vec::new(),
                encrypt: false,
                may_hold_original: false,
                adds_signature: None,
            },
            std::time::Duration::from_secs(5),
        )
        .unwrap();
    let draft = core.outgoing_to_draft(id).unwrap().expect("still waiting");
    assert_eq!(core.store().draft(draft).unwrap().markdown.trim_end().chars().count(), text.chars().count());
}

/// Taking a waiting message back also says what was saved, so the caller has
/// it whatever becomes of the draft.
#[test]
fn a_message_taken_back_comes_with_its_draft() {
    let (_dir, core, ..) = fixture();
    let account = core.store().accounts().unwrap()[0].id;
    let message = rimu_core::Draft {
        account,
        from: None,
        to: vec![rimu_model::Address { name: None, email: Some("bob@example.com".into()) }],
        cc: Vec::new(),
        bcc: vec![rimu_model::Address { name: None, email: Some("eve@example.com".into()) }],
        subject: "Taken back".into(),
        markdown: "Hello".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = core.send(&message, std::time::Duration::from_secs(60)).unwrap();
    let (draft, content) = core.take_back_outgoing(id).unwrap().expect("still waiting");
    assert_eq!(content, core.store().draft(draft).unwrap());
    assert_eq!((content.subject.as_str(), content.bcc.len()), ("Taken back", 1));
    assert!(core.take_back_outgoing(id).unwrap().is_none());
}

/// Undo Send with the editor still there: the message is a draft from the
/// moment it leaves the outbox, also when the program ends right then, and
/// what the editor saves afterwards goes into that draft, with its file once.
#[test]
fn an_undone_send_is_stored_before_its_editor_saves_it_again() {
    for ends in [false, true] {
        for text in ["Hello", "Hello again"] {
            let (dir, mut core, ..) = fixture();
            let account = core.store().accounts().unwrap()[0].id;
            let file = rimu_store::DraftAttachment {
                filename: "a.pdf".into(),
                mime: "application/pdf".into(),
                data: b"pdf".to_vec(),
                ..Default::default()
            };
            let message = rimu_core::Draft {
                account,
                from: None,
                to: vec![rimu_model::Address { name: None, email: Some("bob@example.com".into()) }],
                cc: Vec::new(),
                bcc: Vec::new(),
                subject: "Undone".into(),
                markdown: "Hello".into(),
                in_reply_to: None,
                forward_of: None,
                quoted: None,
                attachments: vec![rimu_core::OutgoingAttachment {
                    filename: file.filename.clone(),
                    mime: file.mime.clone(),
                    data: file.data.clone(),
                    inline_cid: None,
                }],
                encrypt: false,
                may_hold_original: false,
                adds_signature: None,
            };
            let id = core.send(&message, std::time::Duration::from_secs(60)).unwrap();
            let (draft, content) = core.take_back_outgoing(id).unwrap().expect("still waiting");
            if ends {
                drop(core);
                core = Core::open(dir.path()).unwrap();
            }
            assert!(core.store().outbox(account).unwrap().is_empty());
            let kept = core.store().draft(draft).unwrap();
            assert_eq!((kept.markdown.trim_end(), kept.attachments.len()), ("Hello", 1));

            let newer = rimu_store::DraftContent { markdown: text.into(), ..content };
            assert_eq!(core.store().save_draft(Some(draft), &newer, 5).unwrap(), draft);
            let drafts: Vec<_> = core.store().drafts().unwrap().iter().map(|summary| summary.id).collect();
            assert_eq!(drafts, [draft]);
            let kept = core.store().draft(draft).unwrap();
            assert_eq!(kept.markdown, text);
            assert_eq!(kept.attachments, std::slice::from_ref(&file));
        }
    }
}

#[test]
fn a_message_being_sent_cannot_be_taken_back_and_leaves_no_draft() {
    let (_dir, core, ..) = fixture();
    let account = core.store().accounts().unwrap()[0].id;
    let draft = rimu_core::Draft {
        account,
        from: None,
        to: vec![rimu_model::Address { name: None, email: Some("bob@example.com".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "In flight".into(),
        markdown: "Hello".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = core.send(&draft, std::time::Duration::ZERO).unwrap();
    assert!(core.store().claim_outgoing(id).unwrap());

    assert!(matches!(core.outgoing_to_draft(id), Err(rimu_core::CoreError::AlreadySending)));
    assert!(core.store().drafts().unwrap().is_empty(), "no editable copy is left behind");
    assert!(!core.cancel_send(id).unwrap());
    assert_eq!(core.store().outgoing(id).unwrap().unwrap().state, rimu_store::OutboxState::Sending);
}

#[test]
fn mail_is_sent_from_the_chosen_alias_and_replies_answer_from_the_address_written_to() {
    use rimu_model::Address;
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().accounts().unwrap()[0].id;
    core.store().add_sender_address(account, "sales@example.com", "Sales team").unwrap();

    let draft = rimu_core::Draft {
        account,
        from: Some("Sales@example.com".into()),
        to: vec![Address { name: None, email: Some("bob@example.com".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Offer".into(),
        markdown: "Hello.".into(),
        in_reply_to: None,
        forward_of: None,
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = core.send(&draft, DEFAULT_UNDO_WINDOW).unwrap();
    assert_eq!(core.store().outbox(account).unwrap()[0].mail_from, "sales@example.com");
    let raw = String::from_utf8(core.store().outgoing_raw(id).unwrap()).unwrap();
    assert!(
        raw.contains("From: \"Sales team\" <sales@example.com>")
            || raw.contains("From: Sales team <sales@example.com>"),
        "{raw}"
    );

    // Mail written to the alias is answered from the alias, and reply-all leaves both own addresses out.
    let mail =
        b"Message-ID: <al@x>\r\nFrom: Anna <anna@example.com>\r\nTo: Sales <sales@example.com>, bob@example.com\r\n\
Cc: me@example.com\r\nSubject: Question\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nHow much?\r\n";
    let doc = core.ingest(&at(inbox, 80, Flags::default()), mail).unwrap().doc_id;
    let reply = core.reply_draft(doc, true).unwrap();
    assert_eq!(reply.from.as_deref(), Some("sales@example.com"));
    let people = |list: &[Address]| list.iter().filter_map(|a| a.email.clone()).collect::<Vec<_>>();
    assert_eq!(people(&reply.to), ["anna@example.com", "bob@example.com"]);
    assert!(reply.cc.is_empty(), "{:?}", reply.cc);
    assert_eq!(core.forward_draft(doc).unwrap().from.as_deref(), Some("sales@example.com"));

    // Mail that names none of the user's addresses uses the default.
    let lunch = core.store().list_mailbox(inbox, 0, 20).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    assert_eq!(core.reply_draft(lunch.doc_id, false).unwrap().from, Some("me@example.com".to_string()));
}

#[test]
fn a_waiting_message_can_be_viewed_retried_and_taken_back_as_a_draft() {
    use rimu_core::OutgoingAttachment;
    use rimu_model::Address;
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().accounts().unwrap()[0].id;
    let original = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    let draft = rimu_core::Draft {
        account,
        from: None,
        to: vec![Address { name: Some("Bob".into()), email: Some("bob@example.com".into()) }],
        cc: vec![Address { name: None, email: Some("carl@example.com".into()) }],
        bcc: vec![Address { name: None, email: Some("boss@example.com".into()) }],
        subject: "Re: Lunch".into(),
        markdown: "Yes, **pizza**.\nSee ![chart](cid:c1).".into(),
        in_reply_to: Some(original.doc_id),
        forward_of: None,
        quoted: None,
        attachments: vec![
            OutgoingAttachment {
                filename: "menu.txt".into(),
                mime: "text/plain".into(),
                data: b"margherita".to_vec(),
                inline_cid: None,
            },
            OutgoingAttachment {
                filename: "c.png".into(),
                mime: "image/png".into(),
                data: vec![1, 2, 3],
                inline_cid: Some("c1".into()),
            },
        ],
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = core.send(&draft, DEFAULT_UNDO_WINDOW).unwrap();

    let waiting = core.store().waiting_outgoing().unwrap();
    assert_eq!(waiting.len(), 1);
    assert!(
        waiting[0].queued_at > 0 && waiting[0].not_before >= waiting[0].queued_at && waiting[0].last_attempt.is_none()
    );

    let view = core.outgoing_view(id).unwrap().unwrap();
    assert!(
        view.document.contains("<strong>pizza</strong>") && view.document.contains("rimu-cid:c1"),
        "{}",
        view.document
    );
    assert_eq!(view.to[0].name.as_deref(), Some("Bob"));
    assert_eq!(view.bcc, ["boss@example.com"]);
    assert_eq!(view.attachments.len(), 1, "inline images are not listed");
    assert_eq!(core.outgoing_attachment(id, 0).unwrap().unwrap().data, b"margherita");
    assert_eq!(core.outgoing_inline_image(id, "c1").unwrap().unwrap().data, vec![1, 2, 3]);

    // A permanent failure is cleared by Retry and the message is due at once.
    assert!(core.store().claim_outgoing(id).unwrap());
    assert!(core.store().fail_outgoing(id, "550 mailbox unavailable", true).unwrap());
    let failed = core.store().outgoing(id).unwrap().unwrap();
    assert_eq!((failed.attempts, failed.last_error.as_deref()), (1, Some("550 mailbox unavailable")));
    assert!(failed.last_attempt.is_some());
    assert!(core.store().due_outgoing(account, i64::MAX / 2).unwrap().is_empty());
    assert!(core.store().retry_outgoing(id).unwrap());
    assert_eq!(core.store().due_outgoing(account, 1).unwrap().len(), 1);

    // Edit / Cancel: back to a draft with everything it had.
    let draft_id = core.outgoing_to_draft(id).unwrap().expect("still waiting");
    assert!(core.store().waiting_outgoing().unwrap().is_empty());
    let back = core.store().draft(draft_id).unwrap();
    assert_eq!(
        (back.to, back.cc, back.bcc),
        (
            vec!["bob@example.com".to_string()],
            vec!["carl@example.com".to_string()],
            vec!["boss@example.com".to_string()]
        )
    );
    assert_eq!(back.subject, "Re: Lunch");
    assert_eq!(back.markdown.trim(), "Yes, **pizza**.\nSee ![chart](cid:c1).");
    assert_eq!(back.from.as_deref(), Some("me@example.com"));
    assert_eq!(back.in_reply_to, Some(original.doc_id));
    let mut files: Vec<(String, Option<String>)> =
        back.attachments.iter().map(|a| (a.filename.clone(), a.inline_cid.clone())).collect();
    files.sort();
    // An inline image is sent without a file name, so it comes back named by its content id.
    assert_eq!(files, [("c1".to_string(), Some("c1".to_string())), ("menu.txt".to_string(), None)]);

    assert_eq!(core.outgoing_to_draft(id).unwrap(), None, "it is gone from the queue");
    assert!(core.outgoing_view(id).unwrap().is_none());
    assert!(!core.store().retry_outgoing(id).unwrap());
}

/// A search page carries the words it corrected and each row's meaning-only flag.
#[test]
fn a_search_page_carries_corrections_and_the_meaning_only_flag() {
    let (_dir, core, ..) = fixture();
    let page = core.search("invoce", 10, 0).unwrap();
    assert!(!page.rows.is_empty());
    assert!(page.rows.iter().all(|row| !row.meaning_only), "without semantic search every hit is a keyword hit");
    assert_eq!(page.corrections, vec![rimu_search::Correction { typed: "invoce".into(), used: "invoice".into() }]);
    assert!(core.search("invoice", 10, 0).unwrap().corrections.is_empty());
}

#[test]
fn search_results_can_be_ordered_by_date_and_filtered_by_relative_days() {
    use rimu_core::{DayClock, SortOrder};
    let (_dir, core, inbox, ..) = fixture();
    for (uid, id, date) in [
        (90, "d1", "Sat, 28 Nov 2026 09:00:00 +0000"),
        (91, "d2", "Sun, 29 Nov 2026 09:00:00 +0000"),
        (92, "d3", "Mon, 30 Nov 2026 01:00:00 +0000"),
    ] {
        let mail = format!(
            "Message-ID: <{id}@x>\r\nFrom: anna@example.com\r\nSubject: Report {id}\r\nDate: {date}\r\n\r\nQuarterly report.\r\n"
        );
        core.ingest(&at(inbox, uid, Flags::default()), mail.as_bytes()).unwrap();
    }
    while core.index_pending(10).unwrap() > 0 {}
    // 2026-11-30 02:30 UTC, for a user in UTC+8 (their day started at 16:00 UTC on the 29th).
    let clock = DayClock { now: 1_796_005_800, utc_offset: 8 * 3600 };
    let subjects = |query: &str, sort: SortOrder| -> Vec<String> {
        core.search_sorted(query, sort, clock, 10, 0).unwrap().rows.into_iter().map(|r| r.summary.subject).collect()
    };
    assert_eq!(subjects("quarterly", SortOrder::Date), ["Report d3", "Report d2", "Report d1"]);
    assert_eq!(subjects("quarterly", SortOrder::DateAscending), ["Report d1", "Report d2", "Report d3"]);
    assert_eq!(subjects("quarterly", SortOrder::Relevance).len(), 3);
    assert_eq!(subjects("quarterly after:today", SortOrder::Date), ["Report d3"]);
    assert_eq!(subjects("quarterly after:yesterday before:today", SortOrder::Date), ["Report d2"]);
    assert_eq!(subjects("quarterly after:2d", SortOrder::DateAscending), ["Report d1", "Report d2", "Report d3"]);
}

#[test]
fn a_saved_reply_draft_names_the_thread_it_belongs_to() {
    let (_dir, core, inbox, ..) = fixture();
    let account = core.store().accounts().unwrap()[0].id;
    let lunch = core.store().list_mailbox(inbox, 0, 10).unwrap().into_iter().find(|m| m.subject == "Lunch").unwrap();
    let reply = rimu_store::DraftContent {
        account,
        from: None,
        to: vec!["bob@example.com".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "Re: Lunch".into(),
        markdown: "On my way.".into(),
        in_reply_to: Some(lunch.doc_id),
        quoted: None,
        attachments: Vec::new(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let fresh = rimu_store::DraftContent { in_reply_to: None, subject: "New".into(), ..reply.clone() };
    core.store().save_draft(None, &reply, 100).unwrap();
    core.store().save_draft(None, &fresh, 200).unwrap();

    let drafts = core.store().drafts().unwrap();
    assert_eq!(drafts.len(), 2);
    let saved_reply = drafts.iter().find(|d| d.subject == "Re: Lunch").unwrap();
    assert_eq!(saved_reply.in_reply_to, Some(lunch.doc_id));
    assert_eq!(saved_reply.reply_thread, Some(lunch.thread.0));
    let saved_new = drafts.iter().find(|d| d.subject == "New").unwrap();
    assert_eq!((saved_new.in_reply_to, saved_new.reply_thread), (None, None));
    assert_eq!((saved_new.forward_of, saved_new.forward_thread), (None, None));

    // A forward started in the reading pane is linked to its conversation, and
    // the link survives saving the draft again.
    core.store().set_draft_forward_of(saved_new.id, Some(lunch.doc_id)).unwrap();
    core.store().save_draft(Some(saved_new.id), &fresh, 300).unwrap();
    let drafts = core.store().drafts().unwrap();
    let forward = drafts.iter().find(|d| d.subject == "New").unwrap();
    assert_eq!((forward.forward_of, forward.forward_thread), (Some(lunch.doc_id), Some(lunch.thread.0)));
    assert_eq!(forward.in_reply_to, None);
    core.store().set_draft_forward_of(forward.id, None).unwrap();
    assert_eq!(core.store().drafts().unwrap().iter().find(|d| d.subject == "New").unwrap().forward_of, None);
    assert!(core.store().set_draft_forward_of(rimu_store::DraftId(9_999), None).is_err());
}

#[test]
fn a_rendered_body_says_how_it_is_shown_in_dark_appearance() {
    use rimu_core::DarkModeBody;
    let (_dir, core, inbox, ..) = fixture();
    let mut uid = 100;
    let mut render = |content_type: &str, body: &str| {
        uid += 1;
        let mail = format!("Message-ID: <dm{uid}@x>\r\nFrom: a@example.com\r\nSubject: S\r\nContent-Type: {content_type}; charset=utf-8\r\n\r\n{body}\r\n");
        let doc = core.ingest(&at(inbox, uid, Flags::default()), mail.as_bytes()).unwrap().doc_id;
        core.render_message(doc, false).unwrap().dark_mode
    };
    assert_eq!(render("text/plain", "Hello"), DarkModeBody::FollowsApp);
    assert_eq!(render("text/html", "<p>Yes, <strong>pizza</strong>.</p>"), DarkModeBody::FollowsApp);
    assert_eq!(
        render("text/html", "<table bgcolor=\"#ffffff\"><tr><td style=\"color:#111\">News</td></tr></table>"),
        DarkModeBody::LightPaper
    );
    assert_eq!(
        render("text/html", "<html><head><meta name=\"color-scheme\" content=\"light dark\"></head><body><p style=\"color:#111\">x</p></body></html>"),
        DarkModeBody::FollowsApp
    );
}

#[test]
fn system_search_feed_hands_out_visible_mail_and_follows_trash_and_deletion() {
    let (_dir, core, inbox, ..) = fixture();
    assert_eq!(core.system_search_token().unwrap(), None);
    core.reset_system_search(Some("t1")).unwrap();
    assert_eq!(core.system_search_token().unwrap().as_deref(), Some("t1"));

    let docs = core.system_search_batch(10).unwrap();
    let mut subjects: Vec<&str> = docs.iter().map(|d| d.subject.as_str()).collect();
    subjects.sort_unstable();
    assert_eq!(subjects, vec!["Invoice for November", "Lunch", "Old invoice"], "the Trash-only message is left out");
    let invoice = docs.iter().find(|d| d.subject == "Invoice for November").unwrap();
    assert_eq!(invoice.account, "me@example.com");
    assert_eq!(invoice.from[0].email.as_deref(), Some("anna@example.com"));
    assert_eq!(invoice.from[0].name.as_deref(), Some("Anna"));
    assert_eq!(invoice.recipients[0].email.as_deref(), Some("me@example.com"));
    assert!(invoice.text.contains("Please pay the invoice."));
    assert!(invoice.date.is_some());

    let ids: Vec<u64> = docs.iter().map(|d| d.doc_id).collect();
    core.mark_system_search_listed(&ids).unwrap();
    assert!(core.system_search_batch(10).unwrap().is_empty());
    assert!(core.system_search_removed(10).unwrap().is_empty());

    // Trashing withdraws the message; undoing the move queues it again.
    let action = core.move_to_role(inbox, invoice.doc_id, MailboxRole::Trash, DEFAULT_UNDO_WINDOW).unwrap();
    assert_eq!(core.system_search_removed(10).unwrap(), vec![invoice.doc_id]);
    core.forget_system_search_removed(&[invoice.doc_id]).unwrap();
    assert!(core.system_search_batch(10).unwrap().is_empty());
    assert!(core.undo(action).unwrap());
    assert_eq!(core.system_search_batch(10).unwrap().len(), 1);

    // Deleting on the server leaves a removal note for a listed message.
    let lunch = docs.iter().find(|d| d.subject == "Lunch").unwrap().doc_id;
    core.store().remove_copy(inbox, 2).unwrap();
    assert_eq!(core.purge_deleted(core.store().mailbox(inbox).unwrap().account).unwrap(), vec![lunch]);
    assert_eq!(core.system_search_removed(10).unwrap(), vec![lunch]);
}

#[test]
fn search_says_which_words_to_highlight_and_bodies_mark_them() {
    let (_dir, core, inbox, ..) = fixture();
    let html_mail = b"Message-ID: <hl@x>\r\nFrom: Vera <vera@example.com>\r\nSubject: Paid invoices\r\n\
Content-Type: text/html; charset=utf-8\r\n\r\n\
<p title=\"invoice\">Both <b>Invoices</b> are paid &amp; the invoice-copy is <a href=\"https://example.com/invoice\">here</a>.</p>\r\n";
    let mail = core.ingest(&at(inbox, 60, Flags::default()), html_mail).unwrap();
    while core.index_pending(10).unwrap() > 0 {}

    // A mistyped word highlights the words actually found, whole.
    let page = core.search("invoce", 10, 0).unwrap();
    assert!(page.highlight.body.contains(&"invoices".to_string()), "{:?}", page.highlight.body);
    let pieces = rimu_core::mark_text("Paid invoices", &page.highlight.subject);
    assert_eq!(pieces.iter().filter(|f| f.hl).map(|f| f.text.as_str()).collect::<Vec<_>>(), vec!["invoices"]);
    assert!(rimu_core::mark_text("Lunch", &page.highlight.subject).is_empty());

    let marked = core.render_message_marked(mail.doc_id, false, &page.highlight.body).unwrap().document;
    assert!(marked.contains("<b><mark class=\"rimu-match\">Invoices</mark></b>"), "{marked}");
    assert!(marked.contains("the <mark class=\"rimu-match\">invoice</mark>-copy"), "{marked}");
    assert!(
        marked.contains("title=\"invoice\"") && marked.contains("href=\"https://example.com/invoice\""),
        "{marked}"
    );
    let plain = core.render_message(mail.doc_id, false).unwrap().document;
    assert!(!plain.contains("<mark"));
    assert_eq!(core.render_message_marked(mail.doc_id, false, &[]).unwrap().document, plain);

    // An operator's word is highlighted only where the operator looked.
    let by_sender = core.search("from:vera", 10, 0).unwrap();
    assert_eq!(by_sender.highlight.sender, vec!["vera".to_string()]);
    assert!(by_sender.highlight.body.is_empty() && by_sender.highlight.subject.is_empty());
}

/// Russian ё and words of scripts without spaces are found and marked in
/// subjects and bodies as the index reads them.
#[test]
fn search_reads_yo_as_ye_and_finds_words_inside_a_sentence() {
    let (_dir, core, inbox, ..) = fixture();
    let mail = |id: &str, subject: &str, body: &str| {
        format!(
            "Message-ID: <{id}>\r\nFrom: a@example.com\r\nSubject: {subject}\r\n\
             Content-Type: text/html; charset=utf-8\r\n\r\n<p>{body}</p>\r\n"
        )
    };
    let russian = mail("yo@x", "Ещё раз", "Отчёт готов, <b>ещё</b> вопрос.");
    let japanese = mail("jp@x", "ご請求書の件", "先月の請求書を送付いたします。");
    let russian = core.ingest(&at(inbox, 60, Flags::default()), russian.as_bytes()).unwrap();
    let japanese = core.ingest(&at(inbox, 61, Flags::default()), japanese.as_bytes()).unwrap();
    while core.index_pending(10).unwrap() > 0 {}

    for (query, mail, marked, subject) in [
        ("еще", russian, "<b><mark class=\"rimu-match\">ещё</mark></b>", "Ещё"),
        ("請求書", japanese, "先月の<mark class=\"rimu-match\">請求書</mark>を", "請求書"),
    ] {
        let page = core.search(query, 10, 0).unwrap();
        assert_eq!(page.rows.iter().map(|row| row.summary.doc_id).collect::<Vec<_>>(), [mail.doc_id], "{query}");
        let body = core.render_message_marked(mail.doc_id, false, &page.highlight.body).unwrap().document;
        assert!(body.contains(marked), "{body}");
        let pieces = rimu_core::mark_text(&page.rows[0].summary.subject, &page.highlight.subject);
        assert_eq!(pieces.iter().filter(|f| f.hl).map(|f| f.text.as_str()).collect::<Vec<_>>(), [subject]);
    }
}

/// An HTML message with the given subject whose body answers above an
/// Outlook-style quoted message.
fn chain_mail(id: &str, subject: &str) -> Vec<u8> {
    format!(
        "Message-ID: <{id}>\r\nFrom: Ingrid <ingrid@example.com>\r\nSubject: {subject}\r\n\
         Content-Type: text/html; charset=utf-8\r\n\r\n\
         <div><p>Thursday works.</p><hr><p><b>From:</b> Tomas<br><b>Sent:</b> Tuesday<br><b>To:</b> Ingrid<br>\
         <b>Subject:</b> Visit</p><p>Could we move the visit?</p></div>\r\n"
    )
    .into_bytes()
}

#[test]
fn a_reply_is_rendered_with_its_quoted_message_folded_and_a_forward_is_not() {
    let (_dir, core, inbox, ..) = fixture();
    let reply = core.ingest(&at(inbox, 70, Flags::default()), &chain_mail("q1@x", "RE: Visit")).unwrap().doc_id;
    let forward = core.ingest(&at(inbox, 71, Flags::default()), &chain_mail("q2@x", "FW: Visit")).unwrap().doc_id;

    let folded = core.render_message(reply, false).unwrap().document;
    let quote = format!("{}1{}", rimu_render::QUOTE_OPEN_PREFIX, rimu_render::QUOTE_OPEN_SUFFIX);
    let at_quote = folded.find(&quote).expect("the quoted message is folded");
    assert!(folded.find("Thursday works.").unwrap() < at_quote);
    assert!(folded.find("Could we move the visit?").unwrap() > at_quote);

    let kept = core.render_message(forward, false).unwrap().document;
    assert!(!kept.contains(rimu_render::QUOTE_OPEN_PREFIX), "a forwarded message stays shown");
    assert!(kept.contains("Could we move the visit?"));
}
