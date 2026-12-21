//! A reply keeps its original as it is, like a forward: an HTML message
//! stays HTML (its tables stay tables) from the reply draft through sending,
//! the outbox view and taking the message back to edit it.

use std::time::Duration;

use rimu_core::{Core, Draft, QuotedKind};
use rimu_mime::{display_body, inline_part, no_extract, parse_message, DisplayBody};
use rimu_render::{render_html, ContentPolicy, Layout, Quotes, RemoteContent, TrackerList, QUOTE_OPEN_PREFIX};
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole, SignatureOptions, SignaturePlacement};

/// An HTML mail from Anna with a table to fill in, an inline logo, a script
/// and a tracking pixel.
const REQUEST: &[u8] = b"Message-ID: <ask@x>\r\nFrom: Anna <anna@example.com>\r\nTo: me@example.com\r\n\
Subject: Breakdown\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\nMIME-Version: 1.0\r\n\
Content-Type: multipart/related; boundary=\"r\"\r\n\r\n\
--r\r\nContent-Type: multipart/alternative; boundary=\"a\"\r\n\r\n\
--a\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nHi Gleb,\r\n\r\nPlease fill in.\r\n\
--a\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\
<html><body><script>alert(1)</script><p>Hi Gleb,</p>\
<table border=\"1\"><tr><td rowspan=\"2\">Asset</td><td colspan=\"2\" bgcolor=\"#000000\">Nov-26</td></tr>\
<tr><td>Personnel</td><td>%</td></tr><tr><td>IOT Devices</td><td>B</td><td>100%</td></tr></table>\
<img src=\"cid:logo@example.com\" width=\"40\" height=\"40\">\
<img src=\"https://stats.example.com/open.gif\" width=\"1\" height=\"1\">\
</body></html>\r\n\
--a--\r\n\
--r\r\nContent-Type: image/png\r\nContent-ID: <logo@example.com>\r\nContent-Disposition: inline; filename=\"logo.png\"\r\n\
Content-Transfer-Encoding: base64\r\n\r\niVBORw0KGgo=\r\n\
--r--\r\n";

/// The line that introduces the original in a reply to [`REQUEST`].
const ATTRIBUTION: &str = "On 16 Nov 2026 10:00 UTC, Anna <anna@example.com> wrote:";

/// The opening tag of the quote a reply's original is sent in.
const QUOTE_OPEN: &str =
    "<blockquote type=\"cite\" style=\"margin:0 0 0 0.8ex;border-left:1px solid #c8ccd1;padding-left:1ex\">";

/// A core with an inbox holding the request.
fn fixture() -> (tempfile::TempDir, Core, AccountId, MailboxId, u64) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    core.store().upsert_mailbox(account, "Sent", Some(MailboxRole::Sent)).unwrap();
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    let doc = core.ingest(&location, REQUEST).unwrap().doc_id;
    (dir, core, account, inbox, doc)
}

/// The reply to the request with a note.
fn reply(core: &Core, doc: u64, note: &str) -> Draft {
    Draft { markdown: note.into(), ..core.reply_draft(doc, false).unwrap() }
}

/// The HTML part of a raw message, with `\n` line endings.
fn html_part(raw: &[u8]) -> String {
    match display_body(raw) {
        Some(DisplayBody::Html(html)) => html.replace("\r\n", "\n"),
        Some(DisplayBody::Text(_)) | None => panic!("no HTML part"),
    }
}

#[test]
fn a_reply_to_html_mail_keeps_the_html_and_its_inline_images() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let draft = core.reply_draft(doc, false).unwrap();
    assert_eq!(draft.markdown, "\n\n", "the original is not part of the Markdown");
    assert_eq!((draft.subject.as_str(), draft.in_reply_to, draft.forward_of), ("Re: Breakdown", Some(doc), None));

    let quoted = draft.quoted.expect("the original travels apart from the Markdown");
    assert!(
        quoted.html.starts_with(&format!(
            "<div>On 16 Nov 2026 10:00 UTC, Anna &lt;anna@example.com&gt; wrote:</div><br>\n<!--rimu-original-->\n{QUOTE_OPEN}\n"
        )),
        "{}",
        quoted.html
    );
    assert!(quoted.html.ends_with("\n</blockquote>"), "{}", quoted.html);
    for kept in [
        "<p>Hi Gleb,</p>",
        "<table border=\"1\">",
        "<td rowspan=\"2\">Asset</td>",
        "<td colspan=\"2\" bgcolor=\"#000000\">Nov-26</td>",
        "<img src=\"cid:logo%40example.com\" width=\"40\" height=\"40\">",
    ] {
        assert!(quoted.html.contains(kept), "{kept}: {}", quoted.html);
    }
    for gone in ["script", "alert", "stats.example.com", "rimu-cid", "rimu-blocked"] {
        assert!(!quoted.html.contains(gone), "{gone}: {}", quoted.html);
    }
    assert_eq!(quoted.text, format!("{ATTRIBUTION}\n\n> Hi Gleb,\n>\n> Please fill in.\n"));

    assert_eq!(draft.attachments.len(), 1, "the logo the original shows, and nothing else");
    let logo = &draft.attachments[0];
    assert_eq!(
        (logo.filename.as_str(), logo.mime.as_str(), logo.inline_cid.as_deref()),
        ("logo.png", "image/png", Some("logo@example.com"))
    );
}

#[test]
fn a_sent_reply_has_the_note_above_the_original_in_both_parts() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let draft = reply(&core, doc, "Filled in, **Anna**.");
    let quoted = draft.quoted.clone().unwrap();
    let id = core.send(&draft, Duration::from_secs(5)).unwrap();
    let raw = core.store().outgoing_raw(id).unwrap();

    let html = html_part(&raw);
    let (note, original) = html.split_once("<!--rimu-quoted-->\n").expect("the marker");
    assert_eq!(note, "<p>Filled in, <strong>Anna</strong>.</p>\n");
    assert_eq!(original.trim_end(), quoted.html.trim_end());
    assert!(original.contains("<td rowspan=\"2\">Asset</td>"), "a real table, not Markdown output");

    let parsed = parse_message(&raw, &no_extract).unwrap();
    assert_eq!(
        parsed.body_text.replace("\r\n", "\n").trim_end(),
        format!("Filled in, **Anna**.\n\n{ATTRIBUTION}\n\n> Hi Gleb,\n>\n> Please fill in.")
    );
    assert_eq!(parsed.in_reply_to, ["ask@x"], "still a reply in its headers");
    assert!(inline_part(&raw, "logo@example.com").is_some(), "the inline image is sent along");
}

/// Read again in Rimu, the original of a sent reply is a quoted message:
/// folded behind the three-dot button, with the note left showing.
#[test]
fn the_original_of_a_sent_reply_is_folded_when_it_is_read() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let id = core.send(&reply(&core, doc, "Filled in."), Duration::from_secs(5)).unwrap();
    let html = html_part(&core.store().outgoing_raw(id).unwrap());
    let trackers = TrackerList::bundled();
    let policy = ContentPolicy {
        remote_content: RemoteContent::Block,
        trackers: &trackers,
        quotes: Quotes::Fold { is_forward: false },
        layout: Layout::AsSent,
    };
    let document = render_html(&html, &policy).document;
    let (shown, folded) = document.split_once(QUOTE_OPEN_PREFIX).expect("a folded quote");
    assert!(shown.contains("Filled in."), "{shown}");
    assert!(!shown.contains("Nov-26"), "{shown}");
    assert!(folded.contains("Nov-26"), "{folded}");
}

#[test]
fn a_reply_taken_back_from_the_outbox_is_the_same_draft_again() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let quoting = format!("See:\n\n{ATTRIBUTION}\n\nnot this one");
    for note in ["\n\n", "Filled in.\n\n-- \nMe\n", quoting.as_str()] {
        let draft = reply(&core, doc, note);
        let id = core.send(&draft, Duration::from_secs(60)).unwrap();
        let saved = core.outgoing_to_draft(id).unwrap().expect("still waiting");
        let content = core.store().draft(saved).unwrap();
        assert_eq!(content.markdown, note, "only the note is Markdown again");
        let (quoted, sent) = (content.quoted.expect("the original"), draft.quoted.clone().unwrap());
        assert_eq!(quoted.html.trim_end(), sent.html.trim_end());
        assert_eq!(quoted.text.trim_end(), sent.text.trim_end());
        assert_eq!(content.in_reply_to, Some(doc), "it still answers the original");
    }
}

#[test]
fn the_outbox_and_the_draft_show_the_original_without_its_quote_bar() {
    let (_dir, core, _account, _inbox, doc) = fixture();
    let draft = reply(&core, doc, "Filled in.");
    let id = core.send(&draft, Duration::from_secs(60)).unwrap();
    let view = core.outgoing_view(id).unwrap().unwrap();
    assert!(view.document.contains("<p>Filled in.</p>"));
    assert!(!view.document.contains("wrote:") && !view.document.contains("Nov-26"), "{}", view.document);

    let shown = view.quoted.expect("the original as its own document");
    let rendered = core.render_quoted(&draft.quoted.unwrap().html, Some(doc)).unwrap();
    for quoted in [&shown, &rendered] {
        assert_eq!(quoted.kind, QuotedKind::Replied);
        assert_eq!((quoted.sender.as_str(), quoted.date), ("Anna", Some(1_794_823_200)));
        assert!(!quoted.document.contains("wrote:"), "the app draws the caption itself");
        assert!(!quoted.document.contains("<blockquote"), "no quote bar inside the card: {}", quoted.document);
        assert!(quoted.document.contains("<td rowspan=\"2\">Asset</td>"));
        assert!(quoted.document.contains("src=\"rimu-cid:logo%40example.com\""), "served by the app");
    }
    let forwarded = core.render_quoted(&core.forward_draft(doc).unwrap().quoted.unwrap().html, Some(doc)).unwrap();
    assert_eq!(forwarded.kind, QuotedKind::Forwarded);
}

#[test]
fn a_plain_text_original_is_quoted_as_it_reads() {
    let (_dir, core, _account, inbox, _doc) = fixture();
    let mail = b"Message-ID: <t@x>\r\nFrom: anna@example.com\r\nSubject: Plain\r\n\
Content-Type: text/plain; charset=utf-8\r\n\r\nOne <b> & two.\r\n\r\nThree.\r\n";
    let location = Location { mailbox: inbox, uid: 2, flags: Flags::default(), modseq: None };
    let doc = core.ingest(&location, mail).unwrap().doc_id;
    let draft = core.reply_draft(doc, false).unwrap();
    let quoted = draft.quoted.unwrap();
    assert_eq!(
        quoted.html,
        format!(
            "<div>anna@example.com wrote:</div><br>\n<!--rimu-original-->\n{QUOTE_OPEN}\n\
             <div style=\"white-space:pre-wrap\">One &lt;b&gt; &amp; two.\r\n\r\nThree.</div>\n</blockquote>"
        )
    );
    assert_eq!(quoted.text, "anna@example.com wrote:\n\n> One <b> & two.\n>\n> Three.\n");
    assert!(draft.attachments.is_empty());
    let rendered = core.render_quoted(&quoted.html, Some(doc)).unwrap();
    assert_eq!(rendered.kind, QuotedKind::Replied);
    assert_eq!((rendered.sender.as_str(), rendered.date), ("anna@example.com", None));
    assert_eq!(rendered.dark_mode, rimu_core::DarkModeBody::FollowsApp);
}

/// A long original is quoted whole: it is no longer text in the editor.
#[test]
fn a_long_original_is_not_cut() {
    let (_dir, core, _account, inbox, _doc) = fixture();
    let body = "line\r\n".repeat(450);
    let mail = format!("Message-ID: <l@x>\r\nFrom: anna@example.com\r\nSubject: Long\r\n\r\n{body}");
    let location = Location { mailbox: inbox, uid: 3, flags: Flags::default(), modseq: None };
    let doc = core.ingest(&location, mail.as_bytes()).unwrap().doc_id;
    let quoted = core.reply_draft(doc, false).unwrap().quoted.unwrap();
    assert_eq!(quoted.text.lines().filter(|line| *line == "> line").count(), 450);
}

/// The account's signature "Best,\n**Me**" with these options.
fn sign(core: &Core, account: AccountId, options: SignatureOptions) {
    core.store().set_signature(account, "Best,\n**Me**\n").unwrap();
    core.store().set_signature_options(account, &options).unwrap();
}

#[test]
fn a_signature_placed_at_the_very_end_follows_the_original_of_a_reply_when_replies_are_signed() {
    let (_dir, core, account, _inbox, doc) = fixture();
    let at_end = |on_replies: bool, on_forwards: bool| SignatureOptions {
        on_new: true,
        on_replies,
        on_forwards,
        placement: SignaturePlacement::AtEnd,
    };
    sign(&core, account, at_end(true, false));
    let draft = reply(&core, doc, "Filled in.");
    let html = html_part(&core.store().outgoing_raw(core.send(&draft, Duration::from_secs(5)).unwrap()).unwrap());
    let (_, signature) = html.split_once("\n<!--rimu-signature-->\n").expect("the signature marker");
    assert_eq!(signature.trim_end(), "<p>--<br />\nBest,<br />\n<strong>Me</strong></p>", "{signature}");

    // Signing forwards says nothing about replies.
    sign(&core, account, at_end(false, true));
    let html = html_part(&core.store().outgoing_raw(core.send(&draft, Duration::from_secs(5)).unwrap()).unwrap());
    assert!(!html.contains("rimu-signature") && !html.contains("<strong>Me</strong>"), "{html}");
}
