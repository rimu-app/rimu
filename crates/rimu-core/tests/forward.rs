//! Forwarding keeps the original as it is: an HTML message stays HTML from
//! the forward draft through saving, sending, the outbox view and taking the
//! message back to edit it.

use std::time::Duration;

use rimu_core::{Core, Draft};
use rimu_mime::{display_body, inline_part, no_extract, parse_message, DisplayBody};
use rimu_model::Address;
use rimu_store::{
    AccountId, DraftAttachment, DraftContent, Flags, Location, MailboxId, MailboxRole, SignatureOptions,
    SignaturePlacement,
};

/// An HTML newsletter from Anna: a styled table, a script, an inline logo,
/// a remote banner, a tracking pixel and a known tracker.
const NEWSLETTER: &[u8] = b"Message-ID: <news@x>\r\nFrom: Anna <anna@example.com>\r\nTo: me@example.com\r\n\
Subject: November news\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\nMIME-Version: 1.0\r\n\
Content-Type: multipart/related; boundary=\"r\"\r\n\r\n\
--r\r\nContent-Type: multipart/alternative; boundary=\"a\"\r\n\r\n\
--a\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nBig news this month.\r\n\
--a\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<html><head><style>.h{color:#0a5}</style></head><body><script>alert(1)</script>\
<table bgcolor=\"#ffffff\" width=\"600\"><tr><td style=\"padding:12px\">\
<img src=\"cid:logo@example.com\" width=\"40\" height=\"40\"><h1 class=\"h\">Big <em>news</em></h1>\
<img src=\"https://cdn.example.com/banner.png\" width=\"600\" height=\"120\">\
<img src=\"https://stats.example.com/open.gif\" width=\"1\" height=\"1\">\
<img src=\"https://x.list-manage.com/track/open.php?u=1\">\
</td></tr></table></body></html>\r\n\
--a--\r\n\
--r\r\nContent-Type: image/png\r\nContent-ID: <logo@example.com>\r\nContent-Disposition: inline; filename=\"logo.png\"\r\n\
Content-Transfer-Encoding: base64\r\n\r\niVBORw0KGgo=\r\n\
--r--\r\n";

/// A core with an inbox holding the newsletter.
fn fixture() -> (tempfile::TempDir, Core, AccountId, MailboxId, u64) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    core.store().upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    let doc = core.ingest(&location, NEWSLETTER).unwrap().doc_id;
    (dir, core, account, inbox, doc)
}

/// The forward of the newsletter, addressed to Bob with a note.
fn forward(core: &Core, doc: u64, note: &str) -> Draft {
    Draft {
        to: vec![Address { name: None, email: Some("bob@example.com".into()) }],
        markdown: note.into(),
        ..core.forward_draft(doc).unwrap()
    }
}

/// The HTML part of a raw message, with `\n` line endings.
fn html_part(raw: &[u8]) -> String {
    match display_body(raw) {
        Some(DisplayBody::Html(html)) => html.replace("\r\n", "\n"),
        Some(DisplayBody::Text(_)) | None => panic!("no HTML part"),
    }
}

#[test]
fn a_forward_of_html_mail_keeps_the_html_and_its_inline_images() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let draft = core.forward_draft(doc).unwrap();
    assert_eq!(draft.markdown, "\n\n");
    assert_eq!((draft.subject.as_str(), draft.forward_of), ("Fwd: November news", Some(doc)));

    let quoted = draft.quoted.expect("the original travels apart from the Markdown");
    assert!(quoted.html.starts_with(
        "<div>---------- Forwarded message ----------<br>From: Anna &lt;anna@example.com&gt;<br>\
         Date: 16 Nov 2026 10:00 UTC<br>Subject: November news<br>To: me@example.com</div><br>\n<!--rimu-original-->\n"
    ));
    for kept in [
        "<style>.h{color:#0a5}</style>",
        "<table bgcolor=\"#ffffff\" width=\"600\">",
        "<td style=\"padding:12px\">",
        "<h1 class=\"h\">Big <em>news</em></h1>",
        "<img src=\"cid:logo%40example.com\" width=\"40\" height=\"40\">",
        "<img src=\"https://cdn.example.com/banner.png\" width=\"600\" height=\"120\">",
    ] {
        assert!(quoted.html.contains(kept), "{kept}: {}", quoted.html);
    }
    for gone in ["script", "alert", "stats.example.com", "list-manage", "rimu-cid", "rimu-blocked"] {
        assert!(!quoted.html.contains(gone), "{gone}: {}", quoted.html);
    }
    assert_eq!(
        quoted.text,
        "---------- Forwarded message ----------\nFrom: Anna <anna@example.com>\nDate: 16 Nov 2026 10:00 UTC\n\
         Subject: November news\nTo: me@example.com\n\nBig news this month.\n"
    );

    assert_eq!(draft.attachments.len(), 1, "the logo, once");
    let logo = &draft.attachments[0];
    assert_eq!(
        (logo.filename.as_str(), logo.mime.as_str(), logo.inline_cid.as_deref()),
        ("logo.png", "image/png", Some("logo@example.com"))
    );
    assert!(!logo.data.is_empty());
}

#[test]
fn a_sent_forward_has_the_note_above_the_original_in_both_parts() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let draft = forward(&core, doc, "Have a look, **Bob**.");
    let quoted = draft.quoted.clone().unwrap();
    let id = core.send(&draft, Duration::from_secs(5)).unwrap();
    let raw = core.store().outgoing_raw(id).unwrap();

    let html = html_part(&raw);
    let (note, original) = html.split_once("<!--rimu-quoted-->\n").expect("the marker");
    assert_eq!(note, "<p>Have a look, <strong>Bob</strong>.</p>\n");
    assert_eq!(original.trim_end(), quoted.html.trim_end());
    assert!(original.contains("<h1 class=\"h\">Big <em>news</em></h1>"), "real HTML, not Markdown output");

    let parsed = parse_message(&raw, &no_extract).unwrap();
    assert_eq!(
        parsed.body_text.replace("\r\n", "\n").trim_end(),
        format!("Have a look, **Bob**.\n\n{}", quoted.text).trim_end()
    );
    assert!(parsed.preview.starts_with("Have a look, **Bob**."), "{}", parsed.preview);
    let logo = inline_part(&raw, "logo@example.com").expect("the inline image is sent along");
    assert_eq!(logo.mime, "image/png");
    assert!(String::from_utf8_lossy(&raw).contains("multipart/related"));
}

#[test]
fn a_saved_forward_draft_keeps_its_original_and_renders_as_the_same_message() {
    let (_dir, core, account, _inbox, doc) = fixture();
    let draft = forward(&core, doc, "FYI");
    let content = DraftContent {
        account,
        from: None,
        to: vec!["bob@example.com".into()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: draft.subject.clone(),
        markdown: draft.markdown.clone(),
        in_reply_to: None,
        quoted: draft.quoted.clone(),
        attachments: draft
            .attachments
            .iter()
            .map(|a| DraftAttachment {
                filename: a.filename.clone(),
                mime: a.mime.clone(),
                inline_cid: a.inline_cid.clone(),
                reduce_file_size: false,
                data: a.data.clone(),
            })
            .collect(),
        encrypt: false,
        may_hold_original: false,
        adds_signature: None,
    };
    let id = core.store().save_draft(None, &content, 100).unwrap();
    assert_eq!(core.store().draft(id).unwrap(), content);
    let list = core.store().drafts().unwrap();
    assert!(
        list[0].preview.starts_with("FYI ---------- Forwarded message ---------- From: Anna"),
        "{}",
        list[0].preview
    );

    // The copy kept in the server's Drafts mailbox is the message that would be sent.
    let (raw, _) = core.saved_draft_message(id, content.account, "rimu-draft-1@example.com").unwrap().expect("a draft");
    let html = html_part(&raw);
    assert!(html.starts_with("<p>FYI</p>\n<!--rimu-quoted-->\n<div>---------- Forwarded message"), "{html}");
    assert!(html.contains("<img src=\"cid:logo%40example.com\""));

    // Saving without the original clears it.
    let plain = DraftContent { quoted: None, ..content };
    core.store().save_draft(Some(id), &plain, 200).unwrap();
    assert_eq!(core.store().draft(id).unwrap().quoted, None);
}

#[test]
fn a_forward_taken_back_from_the_outbox_is_the_same_draft_again() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    for note in ["\n\n", "Have a look.\n\n-- \nMe\n", "See:\n\n---------- Forwarded message ----------\n\nnot this one"]
    {
        let draft = forward(&core, doc, note);
        let id = core.send(&draft, Duration::from_secs(60)).unwrap();
        let saved = core.outgoing_to_draft(id).unwrap().expect("still waiting");
        let content = core.store().draft(saved).unwrap();
        assert_eq!(content.markdown, note, "only the note is Markdown again");
        let (quoted, sent) = (content.quoted.expect("the original"), draft.quoted.clone().unwrap());
        assert_eq!(quoted.html.trim_end(), sent.html.trim_end());
        assert_eq!(quoted.text.trim_end(), sent.text.trim_end());
        let inline: Vec<_> = content.attachments.iter().filter_map(|a| a.inline_cid.as_deref()).collect();
        assert_eq!(inline, ["logo@example.com"]);

        // Sending it again gives the same body as the first time.
        let again = Draft { markdown: content.markdown, quoted: Some(quoted), ..draft.clone() };
        let first = core.send(&draft, Duration::from_secs(60)).unwrap();
        let second = core.send(&again, Duration::from_secs(60)).unwrap();
        assert_eq!(
            html_part(&core.store().outgoing_raw(first).unwrap()).trim_end(),
            html_part(&core.store().outgoing_raw(second).unwrap()).trim_end()
        );
    }
}

#[test]
fn a_message_without_a_quoted_original_comes_back_as_before() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let plain = Draft { quoted: None, attachments: Vec::new(), ..forward(&core, doc, "Just text.") };
    let id = core.send(&plain, Duration::from_secs(60)).unwrap();
    assert!(!html_part(&core.store().outgoing_raw(id).unwrap()).contains("rimu-quoted"));
    let view = core.outgoing_view(id).unwrap().unwrap();
    assert!(view.quoted.is_none() && view.document.contains("Just text."));
    let saved = core.outgoing_to_draft(id).unwrap().unwrap();
    let content = core.store().draft(saved).unwrap();
    assert_eq!((content.markdown.as_str(), content.quoted), ("Just text.", None));
}

#[test]
fn the_outbox_shows_the_note_and_the_original_apart() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let id = core.send(&forward(&core, doc, "Have a look."), Duration::from_secs(60)).unwrap();
    let view = core.outgoing_view(id).unwrap().unwrap();
    assert!(view.document.contains("<p>Have a look.</p>"));
    assert!(!view.document.contains("Forwarded message") && !view.document.contains("Big"), "{}", view.document);
    assert!(view.document.contains("<body class=\"rimu-text\">"), "own text follows the theme");

    let quoted = view.quoted.expect("the original as its own document");
    assert!(!quoted.document.contains("Forwarded message"), "the app draws the header itself");
    assert_eq!((quoted.sender.as_str(), quoted.date), ("Anna", Some(1_794_823_200)));
    assert!(quoted.document.contains("<h1 class=\"h\">Big <em>news</em></h1>"));
    assert!(quoted.document.contains("src=\"rimu-cid:logo%40example.com\""), "served by the app");
    assert!(quoted.document.contains("rimu-blocked"), "remote images stay blocked");
    assert_eq!(quoted.dark_mode, rimu_core::DarkModeBody::LightPaper);
    assert!(core.outgoing_inline_image(id, "logo@example.com").unwrap().is_some());
}

#[test]
fn a_quoted_original_renders_for_the_draft_and_loads_remote_images_for_an_allowed_sender() {
    let (_dir, core, account, inbox, doc) = fixture();
    let quoted = core.forward_draft(doc).unwrap().quoted.unwrap();

    let blocked = core.render_quoted(&quoted.html, Some(doc)).unwrap();
    assert!(blocked.document.contains("src=\"rimu-cid:logo%40example.com\""));
    assert!(blocked.document.contains("rimu-blocked") && !blocked.document.contains("banner.png\" width"));
    assert_eq!(blocked.dark_mode, rimu_core::DarkModeBody::LightPaper);
    assert_eq!((blocked.sender.as_str(), blocked.date), ("Anna", Some(1_794_823_200)));
    assert!(!blocked.document.contains("Forwarded message"));

    core.set_remote_sender("Anna@Example.com", true).unwrap();
    // The newsletter carries no results from the account's provider.
    assert!(core.render_quoted(&quoted.html, Some(doc)).unwrap().document.contains("rimu-blocked"));
    core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
    let verified = [
        &b"Authentication-Results: mx.google.com; dkim=pass header.i=@example.com;\r\n dmarc=pass \
(p=REJECT sp=REJECT dis=NONE) header.from=example.com\r\n"[..],
        NEWSLETTER,
    ]
    .concat();
    let location = Location { mailbox: inbox, uid: 3, flags: Flags::default(), modseq: None };
    let verified = core.ingest(&location, &verified).unwrap().doc_id;
    let allowed = core.render_quoted(&quoted.html, Some(verified)).unwrap();
    assert!(allowed.document.contains("<img src=\"https://cdn.example.com/banner.png\""), "{}", allowed.document);
    // Without knowing which message it forwards, nothing remote loads.
    assert!(core.render_quoted(&quoted.html, None).unwrap().document.contains("rimu-blocked"));
    assert!(core.render_quoted(&quoted.html, Some(9_999)).unwrap().document.contains("rimu-blocked"));
}

#[test]
fn a_plain_text_original_follows_the_app_in_dark_appearance() {
    let (_dir, core, _account, inbox, _doc) = fixture();
    let mail = b"Message-ID: <t@x>\r\nFrom: anna@example.com\r\nSubject: Plain\r\n\
Content-Type: text/plain; charset=utf-8\r\n\r\nOne <b> & two.\r\n";
    let location = Location { mailbox: inbox, uid: 2, flags: Flags::default(), modseq: None };
    let doc = core.ingest(&location, mail).unwrap().doc_id;
    let draft = core.forward_draft(doc).unwrap();
    let quoted = draft.quoted.unwrap();
    assert!(
        quoted
            .html
            .ends_with("<!--rimu-original-->\n<div style=\"white-space:pre-wrap\">One &lt;b&gt; &amp; two.</div>"),
        "{}",
        quoted.html
    );
    assert!(draft.attachments.is_empty());
    let rendered = core.render_quoted(&quoted.html, Some(doc)).unwrap();
    assert_eq!(rendered.dark_mode, rimu_core::DarkModeBody::FollowsApp);
    assert_eq!((rendered.sender.as_str(), rendered.date), ("anna@example.com", None));
    assert!(rendered.document.contains("<body class=\"rimu-text\">"));
}

/// Choose "at the very end" for the account's signature "Best,\n**Me**".
fn sign_at_the_end(core: &Core, account: AccountId, options: SignatureOptions) {
    core.store().set_signature(account, "Best,\n**Me**\n").unwrap();
    core.store().set_signature_options(account, &options).unwrap();
}

/// Every kind of mail signed, at the very end.
const AT_END: SignatureOptions =
    SignatureOptions { on_new: true, on_replies: true, on_forwards: true, placement: SignaturePlacement::AtEnd };

#[test]
fn a_signature_placed_at_the_very_end_follows_the_forwarded_original_in_both_parts() {
    let (_dir, core, account, _inbox, doc) = fixture();
    sign_at_the_end(&core, account, AT_END);
    let draft = forward(&core, doc, "Have a look.");
    let quoted = draft.quoted.clone().unwrap();
    let id = core.send(&draft, Duration::from_secs(5)).unwrap();
    let raw = core.store().outgoing_raw(id).unwrap();

    let html = html_part(&raw);
    let (note, rest) = html.split_once("<!--rimu-quoted-->\n").expect("the marker");
    assert_eq!(note, "<p>Have a look.</p>\n");
    let (original, signature) = rest.split_once("\n<!--rimu-signature-->\n").expect("the signature marker");
    assert_eq!(original.trim_end(), quoted.html.trim_end());
    assert_eq!(signature.trim_end(), "<p>--<br />\nBest,<br />\n<strong>Me</strong></p>", "{signature}");

    let parsed = parse_message(&raw, &no_extract).unwrap();
    assert_eq!(
        parsed.body_text.replace("\r\n", "\n").trim_end(),
        format!("Have a look.\n\n{}\n\n-- \nBest,\n**Me**", quoted.text.trim_end())
    );
}

#[test]
fn a_forward_signed_at_the_end_comes_back_from_the_outbox_without_the_signature() {
    let (_dir, core, account, _inbox, doc) = fixture();
    sign_at_the_end(&core, account, AT_END);
    let draft = forward(&core, doc, "Have a look.");
    let id = core.send(&draft, Duration::from_secs(60)).unwrap();
    let first = html_part(&core.store().outgoing_raw(id).unwrap());
    let saved = core.outgoing_to_draft(id).unwrap().expect("still waiting");
    let content = core.store().draft(saved).unwrap();
    assert_eq!(content.markdown, "Have a look.");
    let (quoted, sent) = (content.quoted.expect("the original"), draft.quoted.clone().unwrap());
    assert_eq!(quoted.html.trim_end(), sent.html.trim_end());
    assert_eq!(quoted.text.trim_end(), sent.text.trim_end());

    // Sent again, it is signed once.
    let again = Draft { markdown: content.markdown, quoted: Some(quoted), ..draft.clone() };
    let second = html_part(&core.store().outgoing_raw(core.send(&again, Duration::from_secs(60)).unwrap()).unwrap());
    assert_eq!(first.trim_end(), second.trim_end());
    assert_eq!(second.matches("<strong>Me</strong>").count(), 1);
}

#[test]
fn nothing_is_added_after_the_original_unless_forwards_are_signed_at_the_end() {
    let (_dir, core, account, _inbox, doc) = fixture();
    let sent_html = |core: &Core, note: &str| {
        let id = core.send(&forward(core, doc, note), Duration::from_secs(5)).unwrap();
        html_part(&core.store().outgoing_raw(id).unwrap())
    };
    // The default: after the text, which is the editor's business.
    core.store().set_signature(account, "Best,\n**Me**\n").unwrap();
    assert!(!sent_html(&core, "FYI").contains("rimu-signature"));
    // Forwards are not signed.
    sign_at_the_end(&core, account, SignatureOptions { on_forwards: false, ..AT_END });
    assert!(!sent_html(&core, "FYI").contains("rimu-signature"));
    // The text already carries the signature (a draft written before the choice changed).
    sign_at_the_end(&core, account, AT_END);
    assert!(!sent_html(&core, "FYI\n\n-- \nBest,\n**Me**").contains("rimu-signature"));
    assert!(sent_html(&core, "FYI").contains("rimu-signature"));
    // No signature to add.
    core.store().set_signature(account, " \n").unwrap();
    assert!(!sent_html(&core, "FYI").contains("rimu-signature"));
}

#[test]
fn the_outbox_shows_a_signature_at_the_end_under_the_original() {
    let (_dir, core, account, _inbox, doc) = fixture();
    sign_at_the_end(&core, account, AT_END);
    let id = core.send(&forward(&core, doc, "FYI"), Duration::from_secs(60)).unwrap();
    let view = core.outgoing_view(id).unwrap().expect("still waiting");
    assert!(!view.document.contains("<strong>Me</strong>"), "the user's own text has no signature");
    let quoted = view.quoted.expect("the original").document;
    let (news, signature) = (quoted.find("Big <em>news</em>").unwrap(), quoted.find("<strong>Me</strong>").unwrap());
    assert!(news < signature, "{quoted}");
}

/// The HTML part of a forward of the newsletter with the given choice of
/// signature, sent from a core whose account uses `options`.
///
/// Inputs: the options, the draft's `adds_signature` and its Markdown.
/// Returns the HTML part of the queued message.
fn sent_with_choice(options: SignatureOptions, choice: Option<bool>, note: &str) -> String {
    let (_dir, core, account, _inbox, doc) = fixture();
    sign_at_the_end(&core, account, options);
    let draft = Draft { adds_signature: choice, ..forward(&core, doc, note) };
    let id = core.send(&draft, Duration::from_secs(5)).unwrap();
    html_part(&core.store().outgoing_raw(id).unwrap())
}

#[test]
fn a_forward_with_no_choice_follows_the_accounts_switch_for_forwards() {
    assert!(sent_with_choice(AT_END, None, "FYI").contains("<strong>Me</strong>"));
    let unsigned = SignatureOptions { on_forwards: false, ..AT_END };
    assert!(!sent_with_choice(unsigned, None, "FYI").contains("rimu-signature"));
}

#[test]
fn a_forward_signed_by_choice_gets_the_signature_whatever_the_accounts_switch_says() {
    let unsigned = SignatureOptions { on_forwards: false, ..AT_END };
    for options in [AT_END, unsigned] {
        let html = sent_with_choice(options, Some(true), "FYI");
        let (original, signature) = html.split_once("\n<!--rimu-signature-->\n").expect("the signature marker");
        assert!(original.contains("Big <em>news</em>"), "{original}");
        assert!(signature.contains("<strong>Me</strong>"), "{signature}");
    }
}

#[test]
fn a_forward_left_unsigned_by_choice_gets_no_signature() {
    for options in [AT_END, SignatureOptions { on_forwards: false, ..AT_END }] {
        assert!(!sent_with_choice(options, Some(false), "FYI").contains("rimu-signature"));
    }
}

#[test]
fn a_choice_to_sign_adds_nothing_when_the_signature_belongs_after_the_text() {
    let after_text = SignatureOptions { placement: SignaturePlacement::AfterText, ..AT_END };
    assert!(!sent_with_choice(after_text, Some(true), "FYI").contains("rimu-signature"));
}

#[test]
fn a_choice_to_sign_does_not_sign_twice() {
    let unsigned = SignatureOptions { on_forwards: false, ..AT_END };
    let html = sent_with_choice(unsigned, Some(true), "FYI\n\n-- \nBest,\n**Me**");
    assert!(!html.contains("rimu-signature"));
}
