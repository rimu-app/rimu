//! Cancel and Undo of a queued forward: Undo
//! queues the draft as it is saved at that moment and never an older
//! version of it; a signature that an earlier version of the app put
//! after the original is cut off whole, or stays where it is when its
//! start is not certain. The keys are made here; the user's Keychain is
//! not touched and no mail is sent.

use std::time::Duration;

use rimu_core::{generate_pgp_key, Core, CoreError, Draft, OutgoingSigning};
use rimu_mime::{build_message, parse_message, OutgoingMessage};
use rimu_model::Address;
use rimu_store::{
    AccountId, DraftId, Flags, Location, MailboxRole, NewOutgoing, OutboxId, SignatureOptions, SignaturePlacement,
};

/// The account's address.
const ME: &str = "reader@rimu.example";

/// The message that is forwarded. Its text ends in a signature of its
/// own under the conventional line.
const REQUEST: &[u8] = b"Message-ID: <ask@x>\r\nFrom: Anna <anna@studio.example>\r\nTo: me@example.com\r\n\
Subject: Breakdown\r\nDate: Mon, 16 Nov 2026 10:00:00 +0000\r\n\r\nPlease send it.\r\n\r\n-- \r\nAnna, Studio\r\n";

/// The current time, Unix seconds.
fn now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs() as i64
}

/// A core with one account that signs with PGP, puts its signature at
/// the very end and does not add it to forwards by itself, and a forward
/// of [`REQUEST`] to Anna with "Add signature" ticked.
///
/// Inputs: the account's signature and the forward's text. Returns the
/// directory (which holds the store), the core, the account and the
/// forward.
fn forward_with_footer(footer: &str, markdown: &str) -> (tempfile::TempDir, Core, AccountId, Draft) {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account(ME, "Reader").unwrap();
    core.set_smime_identities(Vec::new());
    let key = generate_pgp_key("Reader", ME).unwrap();
    assert!(core.set_pgp_secret_keys(&[(account, key.secret)], true));
    core.set_sign_outgoing(account, Some(OutgoingSigning::Pgp)).unwrap();
    core.store().set_signature(account, footer).unwrap();
    let options =
        SignatureOptions { on_new: false, on_replies: false, on_forwards: false, placement: SignaturePlacement::AtEnd };
    core.store().set_signature_options(account, &options).unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    let doc = core.ingest(&location, REQUEST).unwrap().doc_id;
    let forward = Draft {
        to: vec![Address { name: None, email: Some("anna@studio.example".into()) }],
        markdown: markdown.into(),
        adds_signature: Some(true),
        ..core.forward_draft(doc).unwrap()
    };
    (dir, core, account, forward)
}

/// The plain-text and HTML parts of a queued message, with `\n` line endings.
///
/// Inputs: the core and the outbox id.
fn both_parts(core: &Core, id: OutboxId) -> (String, String) {
    let raw = core.store().outgoing_raw(id).unwrap();
    let text = parse_message(&raw, &rimu_mime::no_extract).unwrap().body_text.replace("\r\n", "\n");
    let html = match rimu_mime::display_body(&raw) {
        Some(rimu_mime::DisplayBody::Html(html)) => html.replace("\r\n", "\n"),
        Some(rimu_mime::DisplayBody::Text(_)) | None => panic!("no HTML part"),
    };
    (text, html)
}

/// How often each of some words is in each part of a queued message.
///
/// Inputs: the two parts and the words. Returns, per word, the count in
/// the plain-text part and in the HTML part.
fn counts(parts: &(String, String), words: &[&str]) -> Vec<(usize, usize)> {
    words.iter().map(|word| (parts.0.matches(word).count(), parts.1.matches(word).count())).collect()
}

/// The one message in the account's Outbox.
fn only_queued(core: &Core, account: AccountId) -> OutboxId {
    let queued = core.store().outbox(account).unwrap();
    assert_eq!(queued.len(), 1, "{queued:?}");
    queued[0].id
}

/// Undo of Cancel reads the draft, and the draft is saved again with an
/// edit before the message is queued (a compose window closing): the
/// message queued holds the edit, not the text that was read first, and
/// not the signature the cancelled message had, which the edit cleared.
#[test]
fn undo_of_cancel_never_queues_an_older_version_of_the_draft() {
    // (the save made while Undo holds the first read is an edit)
    for edited in [true, false] {
        let (_dir, core, account, forward) = forward_with_footer("Footer test", "Keep signed");
        let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
        let original = both_parts(&core, queued);
        assert_eq!(counts(&original, &["Keep signed", "Footer test"]), [(1, 1), (1, 1)]);
        core.store().set_signature(account, "Other contact").unwrap();
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");

        let mut reads = Vec::new();
        let again = core
            .send_cancelled_again_observed(saved, Duration::ZERO, &mut |read| {
                reads.push(read);
                if read == 0 {
                    // The window's last save lands after Undo read the draft.
                    let mut content = core.store().draft(saved).unwrap();
                    if edited {
                        content.markdown = "Updated message".into();
                        content.adds_signature = Some(false);
                    }
                    core.save_draft(Some(saved), &content, now()).unwrap();
                }
            })
            .unwrap();
        assert_eq!(reads, [0, 1], "edited {edited}: the draft was read again");
        assert_eq!(only_queued(&core, account), again, "edited {edited}: one message is queued");
        assert!(core.store().draft_version(saved).unwrap().is_none(), "edited {edited}: the draft is the message");
        assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp), "edited {edited}");
        let parts = both_parts(&core, again);
        let words = ["Keep signed", "Updated message", "Footer test", "Other contact", "Anna, Studio"];
        if edited {
            assert_eq!(counts(&parts, &words), [(0, 0), (1, 1), (0, 0), (0, 0), (1, 1)], "{parts:?}");
        } else {
            // A save that changes nothing: the same message again.
            assert_eq!(parts, original);
        }
    }
}

/// Without a save in between, Undo of Cancel reads the draft once.
#[test]
fn undo_of_cancel_reads_an_unchanged_draft_once() {
    let (_dir, core, account, forward) = forward_with_footer("Footer test", "Keep signed");
    let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
    let original = both_parts(&core, queued);
    core.store().set_signature(account, "Other contact").unwrap();
    let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
    let mut reads = 0;
    let again = core.send_cancelled_again_observed(saved, Duration::ZERO, &mut |_| reads += 1).unwrap();
    assert_eq!(reads, 1);
    assert_eq!(both_parts(&core, again), original);
    // A draft that is gone is an error, and nothing is queued for it.
    assert!(core.send_cancelled_again(saved, Duration::ZERO).is_err());
    assert_eq!(only_queued(&core, account), again);
}

/// Put a queued message back as an earlier version of the app left it:
/// with other HTML, and without the note of the signature it was built
/// with.
///
/// Inputs: the core, the account, the queued message and what to do to
/// its HTML part. The entry is replaced by one with the same text part,
/// recipients and subject. Returns the new outbox id.
fn as_an_earlier_version_queued_it(
    core: &Core,
    account: AccountId,
    id: OutboxId,
    html: &dyn Fn(&str) -> String,
) -> OutboxId {
    let raw = core.store().outgoing_raw(id).unwrap();
    let parsed = parse_message(&raw, &rimu_mime::no_extract).unwrap();
    let (text, queued_html) = both_parts(core, id);
    let message = OutgoingMessage {
        message_id: parsed.message_id.clone(),
        date: now(),
        from: Address { name: Some("Reader".into()), email: Some(ME.into()) },
        to: parsed.to.clone(),
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: parsed.subject.clone(),
        text,
        html: Some(html(&queued_html)),
        in_reply_to: None,
        references: Vec::new(),
        attachments: Vec::new(),
        calendar: None,
    };
    let rebuilt = build_message(&message);
    assert!(core.store().cancel_outgoing(id).unwrap());
    let recipients = vec!["anna@studio.example".to_string()];
    let outgoing = NewOutgoing {
        account,
        raw: &rebuilt,
        mail_from: ME,
        rcpt_to: &recipients,
        subject: &parsed.subject,
        thread_anchor: None,
        preview: "",
        encrypt: None,
        sign: Some(OutgoingSigning::Pgp),
        footer: None,
        marks: None,
        files: &[],
    };
    core.store().enqueue_outgoing(&outgoing, now(), 600).unwrap()
}

/// The HTML of a message as it was written before a table got inline
/// styles: every `style` attribute of a table, a header cell or a cell
/// is taken off.
fn without_table_styles(html: &str) -> String {
    let mut out = String::with_capacity(html.len());
    let mut rest = html;
    while let Some(at) = rest.find('<') {
        let (before, tag_on) = rest.split_at(at);
        out.push_str(before);
        let end = tag_on.find('>').map_or(tag_on.len(), |end| end + 1);
        let tag = &tag_on[..end];
        let styled = ["<table style=\"", "<th style=\"", "<td style=\""].iter().find(|open| tag.starts_with(**open));
        match styled {
            Some(open) => {
                out.push_str(&open[..open.len() - " style=\"".len()]);
                out.push('>');
            }
            None => out.push_str(tag),
        }
        rest = &tag_on[end..];
    }
    out.push_str(rest);
    out
}

/// A signature with a table and a conventional line of its own, after a
/// forwarded original that has such a line too.
const TABLE_FOOTER: &str = "Footer test\n\n| Phone |\n| --- |\n| 1234 |\n\n-- \nOther contact";

/// What the signature shows, one word per part of it.
const FOOTER_WORDS: [&str; 3] = ["Footer test", "1234", "Other contact"];

/// Take the one saved draft's box off and save it, as the compose window does.
fn clear_the_box(core: &Core, saved: DraftId) {
    let mut content = core.store().draft(saved).unwrap();
    content.adds_signature = Some(false);
    core.save_draft(Some(saved), &content, now()).unwrap();
}

/// A forward whose signature was rendered by this version or by an
/// earlier one (a table without inline styles), with or without the note
/// of the signature it was built with: Cancel takes the whole signature
/// off the original, an unchanged Undo sends all of it once in both
/// parts, and clearing the box removes all of it from both parts while
/// the original keeps its own signature.
#[test]
fn a_signature_rendered_by_an_earlier_version_is_cut_off_whole() {
    #[derive(Debug, Clone, Copy)]
    enum Queued {
        /// By this version: the outbox knows the signature.
        Now,
        /// By a version that did not keep the signature, with today's HTML.
        Unrecorded,
        /// By a version that did not keep it and wrote tables without styles.
        EarlierMarkup,
    }
    for queued_by in [Queued::Now, Queued::Unrecorded, Queued::EarlierMarkup] {
        let what = format!("{queued_by:?}");
        let (_dir, core, account, forward) = forward_with_footer(TABLE_FOOTER, "Here it is.");
        let bare = {
            let id =
                core.send(&Draft { adds_signature: Some(false), ..forward.clone() }, Duration::from_secs(600)).unwrap();
            let parts = both_parts(&core, id);
            assert!(core.store().cancel_outgoing(id).unwrap());
            parts
        };
        assert_eq!(counts(&bare, &["Anna, Studio"]), [(1, 1)], "{what}");

        let first = core.send(&forward, Duration::from_secs(600)).unwrap();
        assert!(both_parts(&core, first).1.contains("<table style=\""), "{what}: today's tables are styled");
        let queued = match queued_by {
            Queued::Now => first,
            Queued::Unrecorded => as_an_earlier_version_queued_it(&core, account, first, &|html| html.to_string()),
            Queued::EarlierMarkup => as_an_earlier_version_queued_it(&core, account, first, &without_table_styles),
        };
        let original = both_parts(&core, queued);
        assert_eq!(counts(&original, &FOOTER_WORDS), [(1, 1); 3], "{what}: as queued");
        match queued_by {
            Queued::Now | Queued::Unrecorded => assert!(original.1.contains("<table style=\""), "{what}"),
            Queued::EarlierMarkup => {
                assert!(original.1.contains("<table>") && !original.1.contains("<td style"), "{what}")
            }
        }

        // Cancel: the signature is off the original, whole, and the box is ticked.
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        let content = core.store().draft(saved).unwrap();
        assert_eq!(content.adds_signature, Some(true), "{what}: the box");
        let quoted = content.quoted.clone().expect("the original");
        let in_original = (quoted.text.clone(), quoted.html.clone());
        assert_eq!(counts(&in_original, &FOOTER_WORDS), [(0, 0); 3], "{what}: {quoted:?}");
        assert_eq!(counts(&in_original, &["Anna, Studio"]), [(1, 1)], "{what}: the original's own signature");

        // Undo without an edit: all of the signature, once, in both parts.
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        let parts = both_parts(&core, again);
        assert_eq!(counts(&parts, &FOOTER_WORDS), [(1, 1); 3], "{what}: after Undo");
        assert_eq!(parts.0, original.0, "{what}: the text part as it was queued");
        assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp), "{what}");

        // Cancel, clear the box, Undo: none of it in either part.
        let saved = core.outgoing_to_draft(again).unwrap().expect("moved to Drafts");
        clear_the_box(&core, saved);
        let cleared = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(both_parts(&core, cleared), bare, "{what}: the message without the signature");
    }
}

/// A signature whose start cannot be told (the HTML after the marker
/// shows other text than any candidate in the plain-text part, and
/// there is more than one candidate) is not guessed at: the message
/// stays as it is, signature and all, as the draft's original, with the
/// box cleared, so nothing of it lands in the quoted text unseen and
/// Undo sends both parts as they were queued.
#[test]
fn a_signature_whose_start_is_not_certain_stays_in_the_message() {
    let (_dir, core, account, forward) = forward_with_footer(TABLE_FOOTER, "Here it is.");
    let first = core.send(&forward, Duration::from_secs(600)).unwrap();
    // The HTML shows another number than the text part does.
    let queued = as_an_earlier_version_queued_it(&core, account, first, &|html| html.replace("1234", "5678"));
    let original = both_parts(&core, queued);
    assert_eq!(counts(&original, &["1234", "5678"]), [(1, 0), (0, 1)]);

    let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
    let content = core.store().draft(saved).unwrap();
    assert_eq!(content.adds_signature, Some(false), "none is added to the one that is there");
    let quoted = content.quoted.clone().expect("the original");
    let in_original = (quoted.text.clone(), quoted.html.clone());
    assert_eq!(counts(&in_original, &["Footer test", "Other contact"]), [(1, 1); 2], "{quoted:?}");

    // Undo, right away and after a save that changes nothing.
    core.save_draft(Some(saved), &content, now()).unwrap();
    let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
    assert_eq!(both_parts(&core, again), original, "both parts as they were queued");
    // Queued by this version now: a second Cancel reads the same draft.
    let saved = core.outgoing_to_draft(again).unwrap().expect("moved to Drafts");
    assert_eq!(core.store().draft(saved).unwrap(), content);
    let third = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
    assert_eq!(both_parts(&core, third), original);
}

/// The conversation a queued message is put in: the Message-ID it is
/// anchored to, if any.
///
/// Inputs: the directory of the store and the outbox id.
fn thread_anchor(dir: &tempfile::TempDir, id: OutboxId) -> Option<String> {
    let db = rusqlite::Connection::open(dir.path().join("store").join("rimu.db")).unwrap();
    db.query_row("SELECT thread_anchor FROM outbox WHERE id = ?1", [id.0], |row| row.get(0)).unwrap()
}

/// A forward is queued in the conversation of the message it forwards.
/// Cancel keeps that on the draft, so Undo without an edit, or after a
/// save that changes nothing, queues it in the same conversation.
#[test]
fn an_unchanged_forward_keeps_its_conversation_through_cancel_and_undo() {
    for saved_unchanged in [false, true] {
        let (dir, core, _account, forward) = forward_with_footer("Footer test", "Keep signed");
        let original = forward.forward_of.expect("a forward of the request");
        let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
        let conversation = thread_anchor(&dir, queued);
        assert!(conversation.is_some(), "queued in the request's conversation");

        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        assert_eq!(core.store().draft_version(saved).unwrap().unwrap().forward_of, Some(original));
        if saved_unchanged {
            let content = core.store().draft(saved).unwrap();
            core.save_draft(Some(saved), &content, now()).unwrap();
        }
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(thread_anchor(&dir, again), conversation, "saved {saved_unchanged}");
        assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp));
    }
}

/// The message a forward or a reply was made from is gone from the
/// store by the time the queued message is cancelled, while the
/// conversation lives on in a later message. Undo without an edit
/// queues the message in that conversation all the same; a link set by
/// hand afterwards, or a changed draft, does not use what was kept.
#[test]
fn undo_keeps_the_conversation_when_the_original_is_gone() {
    const CHILD: &[u8] = b"Message-ID: <child@x>\r\nIn-Reply-To: <ask@x>\r\nReferences: <ask@x>\r\n\
From: Anna <anna@studio.example>\r\nTo: me@example.com\r\nSubject: Re: Breakdown\r\n\
Date: Mon, 16 Nov 2026 11:00:00 +0000\r\n\r\nAny news?\r\n";
    for (reply, then) in [(false, "undo"), (true, "undo"), (false, "clear the link"), (false, "edit")] {
        let (_dir, core, account, forward) = forward_with_footer("Footer test", "Keep signed");
        let original = forward.forward_of.expect("a forward of the request");
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let location = Location { mailbox: inbox, uid: 2, flags: Flags::default(), modseq: None };
        core.ingest(&location, CHILD).unwrap();
        let draft = if reply {
            Draft { markdown: "Keep signed".into(), ..core.reply_draft(original, false).unwrap() }
        } else {
            forward
        };
        let queued = core.send(&draft, Duration::from_secs(600)).unwrap();
        core.store().remove_copy(inbox, 1).unwrap();
        core.store().purge_orphans(account).unwrap();
        let conversation = core.store().outgoing_thread(queued).unwrap();
        assert!(conversation.is_some(), "the conversation lives on in the later message");

        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        let version = core.store().draft_version(saved).unwrap().unwrap();
        assert_eq!((version.forward_of, version.content.in_reply_to), (None, None), "nothing to link to");
        let expected = match then {
            "undo" => conversation,
            "clear the link" => {
                // Already clear: not a change, the conversation stays.
                core.store().set_draft_forward_of(saved, None).unwrap();
                conversation
            }
            "edit" => {
                let content = rimu_store::DraftContent { markdown: "Changed".into(), ..version.content };
                core.save_draft(Some(saved), &content, now()).unwrap();
                None
            }
            other => unreachable!("{other}"),
        };
        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(core.store().outgoing_thread(again).unwrap(), expected, "reply {reply}, then {then}");
        if then != "edit" {
            assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp));
        }
    }
}

/// The forward link is set to another message and cleared again: the
/// user's choice is no conversation, whether both writes land before
/// Undo or after its first read. The draft looks the same afterwards
/// (no link), so each effective change of the link is a new version of
/// the draft, which makes Undo read it again.
#[test]
fn a_link_set_and_cleared_ends_the_kept_conversation_whenever_it_happens() {
    const CHILD: &[u8] = b"Message-ID: <child@x>\r\nIn-Reply-To: <ask@x>\r\nReferences: <ask@x>\r\n\
From: Anna <anna@studio.example>\r\nTo: me@example.com\r\nSubject: Re: Breakdown\r\n\
Date: Mon, 16 Nov 2026 11:00:00 +0000\r\n\r\nAny news?\r\n";
    for during_undo in [false, true] {
        let (_dir, core, account, forward) = forward_with_footer("Footer test", "Keep signed");
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let location = Location { mailbox: inbox, uid: 2, flags: Flags::default(), modseq: None };
        let child = core.ingest(&location, CHILD).unwrap().doc_id;
        let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
        core.store().remove_copy(inbox, 1).unwrap();
        core.store().purge_orphans(account).unwrap();
        assert!(core.store().outgoing_thread(queued).unwrap().is_some());
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        let relink = || {
            core.store().set_draft_forward_of(saved, Some(child)).unwrap();
            core.store().set_draft_forward_of(saved, None).unwrap();
        };
        if !during_undo {
            relink();
        }
        let mut reads = Vec::new();
        let again = core
            .send_cancelled_again_observed(saved, Duration::ZERO, &mut |read| {
                reads.push(read);
                if during_undo && read == 0 {
                    relink();
                }
            })
            .unwrap();
        assert_eq!(reads.len(), if during_undo { 2 } else { 1 }, "during undo {during_undo}");
        assert_eq!(core.store().outgoing_thread(again).unwrap(), None, "during undo {during_undo}");
        assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp));
    }
}

/// The forward link of a draft decides the conversation of its message
/// and is stored without a save of the draft. A link set or cleared
/// after Undo of Cancel read the draft makes Undo read it again: the
/// message is in the conversation of the link as it is last.
#[test]
fn a_forward_link_changed_while_undo_reads_the_draft_is_the_one_used() {
    // (the link before Undo starts, the link stored after its first read)
    for (linked_before, linked_after) in [(false, true), (true, false)] {
        let what = format!("linked before {linked_before}, after {linked_after}");
        let (dir, core, _account, forward) = forward_with_footer("Footer test", "Keep signed");
        let original = forward.forward_of.expect("a forward of the request");
        let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
        assert!(thread_anchor(&dir, queued).is_some(), "{what}: queued in the request's conversation");
        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        core.set_draft_forward_of(saved, linked_before.then_some(original)).unwrap();

        let mut reads = Vec::new();
        let again = core
            .send_cancelled_again_observed(saved, Duration::ZERO, &mut |read| {
                reads.push(read);
                if read == 0 {
                    core.set_draft_forward_of(saved, linked_after.then_some(original)).unwrap();
                }
            })
            .unwrap();
        assert_eq!(reads, [0, 1], "{what}: the draft was read again");
        assert_eq!(thread_anchor(&dir, again).is_some(), linked_after, "{what}: the conversation of the last link");
        assert!(core.store().draft_version(saved).unwrap().is_none(), "{what}");
    }
}

/// A signature written with `\r\n` line endings, and far longer than
/// its HTML (an unused link definition), is taken off the original on
/// Cancel as one written with `\n` is: the box is ticked, an unchanged
/// Undo sends both parts as queued, and clearing the box removes the
/// signature from both parts.
#[test]
fn a_signature_with_mail_line_endings_is_cut_off_by_what_was_kept() {
    let unused = format!("[unused]: https://example.org/{}", "a".repeat(3_000));
    for ending in ["\n", "\r\n"] {
        let footer = ["Footer test", "", "-- ", "Other contact", "", unused.as_str()].join(ending);
        let (_dir, core, _account, forward) = forward_with_footer(&footer, "Here it is.");
        let bare = {
            let id =
                core.send(&Draft { adds_signature: Some(false), ..forward.clone() }, Duration::from_secs(600)).unwrap();
            let parts = both_parts(&core, id);
            assert!(core.store().cancel_outgoing(id).unwrap());
            parts
        };
        let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
        let original = both_parts(&core, queued);
        let words = ["Footer test", "Other contact"];
        assert_eq!(counts(&original, &words), [(1, 1); 2], "{ending:?}: as queued");

        let saved = core.outgoing_to_draft(queued).unwrap().expect("moved to Drafts");
        let content = core.store().draft(saved).unwrap();
        assert_eq!(content.adds_signature, Some(true), "{ending:?}: the box");
        let quoted = content.quoted.clone().expect("the original");
        assert_eq!(counts(&(quoted.text, quoted.html), &words), [(0, 0); 2], "{ending:?}: off the original");

        let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(both_parts(&core, again), original, "{ending:?}: both parts as they were queued");
        let saved = core.outgoing_to_draft(again).unwrap().expect("moved to Drafts");
        clear_the_box(&core, saved);
        let cleared = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
        assert_eq!(both_parts(&core, cleared), bare, "{ending:?}: the message without the signature");
    }
}

/// Two Cancels of one message overlap: the second takes it after the
/// first found it waiting. The first then says that it is gone, not that
/// it failed; there is one draft, and Undo queues the message signed as
/// it was.
#[test]
fn a_cancel_overtaken_by_another_is_no_failure() {
    let (_dir, core, account, forward) = forward_with_footer("Footer test", "Keep signed");
    let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
    let original = both_parts(&core, queued);

    let mut saved = None;
    let late =
        core.outgoing_to_draft_observed(queued, &mut || saved = core.outgoing_to_draft(queued).unwrap()).unwrap();
    assert_eq!(late, None, "the message was gone");
    let saved = saved.expect("moved to Drafts");
    let drafts = core.store().drafts().unwrap();
    assert_eq!(drafts.iter().map(|draft| draft.id).collect::<Vec<_>>(), [saved], "one draft");

    let again = core.send_cancelled_again(saved, Duration::ZERO).unwrap();
    assert_eq!(only_queued(&core, account), again);
    assert_eq!(core.store().outgoing_signing(again).unwrap(), Some(OutgoingSigning::Pgp));
    assert_eq!(both_parts(&core, again), original);
}

/// A send pass claims the message after Cancel found it waiting, and
/// replaces its file: Cancel says that it is being sent.
#[test]
fn a_cancel_overtaken_by_a_send_says_so() {
    let (_dir, core, account, forward) = forward_with_footer("Footer test", "Keep signed");
    let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
    let late = core.outgoing_to_draft_observed(queued, &mut || {
        assert!(core.store().claim_outgoing(queued).unwrap());
        assert!(core.store().replace_outgoing_raw(queued, REQUEST).unwrap());
    });
    assert!(matches!(late, Err(CoreError::AlreadySending)), "{late:?}");
    assert_eq!(only_queued(&core, account), queued);
    assert!(core.store().drafts().unwrap().is_empty(), "no draft is left");
}

/// The file of a message that still waits cannot be read: that is a
/// failure, and the message stays in the Outbox.
#[test]
fn a_cancel_that_cannot_read_a_waiting_message_fails() {
    let (dir, core, account, forward) = forward_with_footer("Footer test", "Keep signed");
    let queued = core.send(&forward, Duration::from_secs(600)).unwrap();
    let files = dir.path().join("store").join("messages");
    let late = core.outgoing_to_draft_observed(queued, &mut || std::fs::remove_dir_all(&files).unwrap());
    assert!(matches!(late, Err(CoreError::Store(_))), "{late:?}");
    assert_eq!(only_queued(&core, account), queued);
    assert!(core.store().drafts().unwrap().is_empty(), "no draft is left");
}
