//! Forwarding keeps the original as it is: an HTML message stays HTML from
//! the forward draft through saving, sending, the outbox view and taking the
//! message back to edit it.

use std::time::Duration;

use shide_core::{Core, Draft};
use shide_mime::{display_body, inline_part, no_extract, parse_message, DisplayBody};
use shide_model::Address;
use shide_store::{AccountId, DraftAttachment, DraftContent, Flags, Location, MailboxId, MailboxRole};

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
         Date: 16 Nov 2026 10:00 UTC<br>Subject: November news<br>To: me@example.com</div><br>\n<!--shide-original-->\n"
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
    for gone in ["script", "alert", "stats.example.com", "list-manage", "shide-cid", "shide-blocked"] {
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
    let (note, original) = html.split_once("<!--shide-quoted-->\n").expect("the marker");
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
                data: a.data.clone(),
            })
            .collect(),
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
    let raw = core.saved_draft_message(id, "shide-draft-1@example.com").unwrap();
    let html = html_part(&raw);
    assert!(html.starts_with("<p>FYI</p>\n<!--shide-quoted-->\n<div>---------- Forwarded message"), "{html}");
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
    assert!(!html_part(&core.store().outgoing_raw(id).unwrap()).contains("shide-quoted"));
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
    assert!(view.document.contains("<body class=\"shide-text\">"), "own text follows the theme");

    let quoted = view.quoted.expect("the original as its own document");
    assert!(!quoted.document.contains("Forwarded message"), "the app draws the header itself");
    assert_eq!((quoted.sender.as_str(), quoted.date), ("Anna", Some(1_794_823_200)));
    assert!(quoted.document.contains("<h1 class=\"h\">Big <em>news</em></h1>"));
    assert!(quoted.document.contains("src=\"shide-cid:logo%40example.com\""), "served by the app");
    assert!(quoted.document.contains("shide-blocked"), "remote images stay blocked");
    assert_eq!(quoted.dark_mode, shide_core::DarkModeBody::LightPaper);
    assert!(core.outgoing_inline_image(id, "logo@example.com").unwrap().is_some());
}

#[test]
fn a_quoted_original_renders_for_the_draft_and_loads_remote_images_for_an_allowed_sender() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let quoted = core.forward_draft(doc).unwrap().quoted.unwrap();

    let blocked = core.render_quoted(&quoted.html, Some(doc)).unwrap();
    assert!(blocked.document.contains("src=\"shide-cid:logo%40example.com\""));
    assert!(blocked.document.contains("shide-blocked") && !blocked.document.contains("banner.png\" width"));
    assert_eq!(blocked.dark_mode, shide_core::DarkModeBody::LightPaper);
    assert_eq!((blocked.sender.as_str(), blocked.date), ("Anna", Some(1_794_823_200)));
    assert!(!blocked.document.contains("Forwarded message"));

    core.set_remote_sender("Anna@Example.com", true).unwrap();
    let allowed = core.render_quoted(&quoted.html, Some(doc)).unwrap();
    assert!(allowed.document.contains("<img src=\"https://cdn.example.com/banner.png\""), "{}", allowed.document);
    // Without knowing which message it forwards, nothing remote loads.
    assert!(core.render_quoted(&quoted.html, None).unwrap().document.contains("shide-blocked"));
    assert!(core.render_quoted(&quoted.html, Some(9_999)).unwrap().document.contains("shide-blocked"));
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
            .ends_with("<!--shide-original-->\n<div style=\"white-space:pre-wrap\">One &lt;b&gt; &amp; two.</div>"),
        "{}",
        quoted.html
    );
    assert!(draft.attachments.is_empty());
    let rendered = core.render_quoted(&quoted.html, Some(doc)).unwrap();
    assert_eq!(rendered.dark_mode, shide_core::DarkModeBody::FollowsApp);
    assert_eq!((rendered.sender.as_str(), rendered.date), ("anna@example.com", None));
    assert!(rendered.document.contains("<body class=\"shide-text\">"));
}
