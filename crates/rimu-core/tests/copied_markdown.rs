//! Copying mail as Markdown: what stands above each message, what is left
//! out, and what is said of mail that did not open. All mail is made up.

use rimu_core::{CopiedMarkdown, CopiedMessage, CopyScope, Core, CoreError};
use rimu_model::DocId;
use rimu_store::{Flags, Location, MailboxId, MailboxRole};

/// An encrypted message for a key nobody here has.
const FOR_OTHER: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted-other.eml");

/// An encrypted message for the reader.
const ENCRYPTED: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-encrypted.eml");

/// The reader's key; it is the samples' own and protects nothing.
const READER_KEY: &[u8] = include_bytes!("../../rimu-crypto/tests/fixtures/pgp-reader.secret.key");

/// A core with one inbox.
struct Mail {
    /// Keeps the data directory alive.
    _dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The inbox.
    inbox: MailboxId,
    /// The next UID to hand out.
    next_uid: u32,
}

impl Mail {
    /// Opens a core without mail.
    fn new() -> Mail {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("reader@rimu.example", "Reader").unwrap();
        let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        Mail { _dir: dir, core, inbox, next_uid: 1 }
    }

    /// Stores a message; returns it as one to copy, dated "5 March 2026, 09:07".
    fn add(&mut self, raw: &[u8]) -> CopiedMessage {
        let location = Location { mailbox: self.inbox, uid: self.next_uid, flags: Flags::default(), modseq: None };
        self.next_uid += 1;
        let doc_id = self.core.ingest(&location, raw).unwrap().doc_id;
        CopiedMessage { doc_id, date: "5 March 2026, 09:07".to_string(), translated_from: None }
    }

    /// Copies without a translator.
    fn copy(&self, messages: &[CopiedMessage], scope: CopyScope) -> CopiedMarkdown {
        self.core.copied_markdown(messages, &scope, &|_, _| panic!("nothing is translated")).unwrap()
    }
}

/// The scope of a whole conversation.
fn conversation(subject: &str) -> CopyScope {
    CopyScope::Conversation { subject: subject.to_string() }
}

/// A message with a header block and an HTML body.
fn html(headers: &str, body: &str) -> Vec<u8> {
    format!("{headers}\r\nContent-Type: text/html; charset=utf-8\r\n\r\n{body}\r\n").into_bytes()
}

/// A message to two people with one in Cc and one in Bcc, an inline image
/// and two files.
const WITH_FILES: &str = "Message-ID: <files@x>\r\nFrom: Anna Petrova <anna@fair.example>\r\n\
To: Tom <tom@fair.example>, mira@fair.example\r\nCc: \"Ruiz, Ana\" <ana@fair.example>\r\nBcc: secret@fair.example\r\n\
Subject: Plan [draft]\r\nMIME-Version: 1.0\r\nContent-Type: multipart/mixed; boundary=m\r\n\r\n\
--m\r\nContent-Type: multipart/related; boundary=r\r\n\r\n\
--r\r\nContent-Type: text/html; charset=utf-8\r\n\r\n<h1>Goals</h1><p>See <img src=\"cid:map@x\" alt=\"m\"></p>\r\n\
--r\r\nContent-Type: image/png; name=\"map.png\"\r\nContent-ID: <map@x>\r\nContent-Disposition: inline; filename=\"map.png\"\r\n\
Content-Transfer-Encoding: base64\r\n\r\niVBORw0KGgo=\r\n--r--\r\n\
--m\r\nContent-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"a.pdf\"\r\n\
Content-Transfer-Encoding: base64\r\n\r\nJVBERi0xLjcK\r\n\
--m\r\nContent-Type: text/csv\r\nContent-Disposition: attachment; filename=\"b_[x](y).csv\"\r\n\r\n1\r\n--m--\r\n";

#[test]
fn one_message_has_its_header_lines_and_its_text() {
    let mut mail = Mail::new();
    let message = mail.add(WITH_FILES.as_bytes());
    let doc_id = message.doc_id;
    let copied = mail.copy(&[message], CopyScope::Message(doc_id));
    assert_eq!(
        copied.markdown,
        "# Plan [draft]\n\n- From: Anna Petrova <anna@fair.example>\n- To: Tom <tom@fair.example>, mira@fair.example\n\
         - Cc: Ruiz, Ana <ana@fair.example>\n- Date: 5 March 2026, 09:07\n\
         - Attachments: a.pdf (9 bytes), b\\_\\[x\\](y).csv (1 byte)\n\n## Goals\n\nSee [Image: map.png]\n"
    );
    assert_eq!((copied.messages, copied.encrypted), (1, 0));
}

#[test]
fn bcc_is_never_copied() {
    let mut mail = Mail::new();
    let message = mail.add(WITH_FILES.as_bytes());
    let stored = String::from_utf8(mail.core.raw_message(message.doc_id).unwrap()).unwrap();
    assert!(stored.contains("Bcc: secret@fair.example"), "the mail names one");
    for scope in [CopyScope::Message(message.doc_id), conversation("Plan")] {
        let markdown = mail.copy(std::slice::from_ref(&message), scope).markdown;
        assert!(!markdown.contains("secret") && !markdown.contains("Bcc"), "{markdown}");
    }
}

/// A question, the answer that quotes it, and an answer to that.
fn thread(mail: &mut Mail) -> Vec<CopiedMessage> {
    let question = html(
        "Message-ID: <q@x>\r\nFrom: Anna <anna@fair.example>\r\nTo: tom@fair.example\r\nSubject: Stand",
        "<h2>Stand</h2><p>Do we take the corner stand?</p>",
    );
    let answer =
        b"Message-ID: <a@x>\r\nIn-Reply-To: <q@x>\r\nFrom: tom@fair.example\r\nTo: Anna <anna@fair.example>\r\n\
Subject: Re: Stand\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nYes, we do.\r\n\r\n\
On 4 March 2026 Anna wrote:\r\n> Stand\r\n>\r\n> Do we take the corner stand?\r\n";
    let last = html(
        "Message-ID: <l@x>\r\nIn-Reply-To: <a@x>\r\nFrom: Anna <anna@fair.example>\r\nTo: tom@fair.example\r\nSubject: Re: Stand",
        "<div>Booked.</div><div class=\"gmail_quote\"><div class=\"gmail_attr\">On 5 March 2026 Tom wrote:</div>\
         <blockquote class=\"gmail_quote\"><div>Yes, we do.</div></blockquote></div>",
    );
    vec![mail.add(&question), mail.add(answer), mail.add(&last)]
}

#[test]
fn a_conversation_has_every_message_under_its_own_heading() {
    let mut mail = Mail::new();
    let messages = thread(&mut mail);
    let copied = mail.copy(&messages, conversation("Re: Stand"));
    assert_eq!(
        copied.markdown,
        "# Re: Stand\n\n\
         ## Anna, 5 March 2026, 09:07\n\n- From: anna@fair.example\n- To: tom@fair.example\n\n#### Stand\n\n\
         Do we take the corner stand?\n\n\
         ## tom@fair.example, 5 March 2026, 09:07\n\n- From: tom@fair.example\n- To: Anna <anna@fair.example>\n\n\
         Yes, we do.\n\n\
         ## Anna, 5 March 2026, 09:07\n\n- From: anna@fair.example\n- To: tom@fair.example\n\nBooked.\n"
    );
    assert_eq!((copied.messages, copied.encrypted), (3, 0));
}

#[test]
fn what_one_message_quotes_is_looked_for_in_the_whole_conversation() {
    let mut mail = Mail::new();
    let messages = thread(&mut mail);
    let answer = CopyScope::Message(messages[1].doc_id);
    assert!(mail.copy(&messages, answer.clone()).markdown.ends_with("\n\nYes, we do.\n"));
    let alone = mail.copy(&messages[1..2], answer).markdown;
    assert!(alone.ends_with("On 4 March 2026 Anna wrote:\n\n> Stand\n>\n> Do we take the corner stand?\n"), "{alone}");
}

#[test]
fn encrypted_mail_is_copied_only_when_it_opened() {
    let mut mail = Mail::new();
    let account = mail.core.store().accounts().unwrap()[0].id;
    let messages = [mail.add(ENCRYPTED), mail.add(FOR_OTHER)];
    let closed = mail.copy(&messages, conversation("Offer"));
    assert_eq!((closed.messages, closed.encrypted), (2, 2));
    assert!(!closed.markdown.contains("BEGIN PGP") && !closed.markdown.contains("4,200"), "{}", closed.markdown);

    assert!(mail.core.set_pgp_secret_key(account, Some(READER_KEY)));
    let copied = mail.copy(&messages, conversation("Offer"));
    assert_eq!((copied.messages, copied.encrypted), (2, 1));
    assert!(copied.markdown.contains("The offer is 4,200 euros."), "{}", copied.markdown);
    assert!(copied.markdown.contains("- Attachments: terms.txt (12 bytes)"), "{}", copied.markdown);
    assert!(copied.markdown.ends_with("\n\nThis message is encrypted and was not opened.\n"), "{}", copied.markdown);
}

#[test]
fn a_translated_message_is_copied_translated_and_says_so() {
    let mut mail = Mail::new();
    let mut messages = thread(&mut mail);
    messages[0].translated_from = Some("Dutch".to_string());
    let translate = |index: usize, fragments: &[&str]| -> Vec<String> {
        assert_eq!(index, 0, "only the message shown translated");
        fragments.iter().map(|text| text.replace("corner", "CORNER").replace("Stand", "STAND")).collect()
    };
    let one = mail.core.copied_markdown(&messages, &CopyScope::Message(messages[0].doc_id), &translate).unwrap();
    assert!(one.markdown.starts_with("# STAND\n\n- From: "), "{}", one.markdown);
    assert!(
        one.markdown.ends_with("- Translated from Dutch\n\n### STAND\n\nDo we take the CORNER stand?\n"),
        "{}",
        one.markdown
    );
    // The answer quotes the original, which is still known.
    let all = mail.core.copied_markdown(&messages, &conversation("Stand"), &translate).unwrap();
    assert_eq!(all.markdown.matches("Translated from").count(), 1);
    assert!(!all.markdown.contains("> "), "{}", all.markdown);
}

#[test]
fn what_is_missing_is_said_or_left_out() {
    let mut mail = Mail::new();
    let mut message = mail.add(b"Message-ID: <e@x>\r\nContent-Type: text/plain\r\n\r\nHi\r\n");
    message.date.clear();
    let messages = [message];
    assert_eq!(mail.copy(&messages, CopyScope::Message(messages[0].doc_id)).markdown, "# (no subject)\n\nHi\n");
    assert_eq!(mail.copy(&messages, conversation(" ")).markdown, "# (no subject)\n\n## (no sender)\n\nHi\n");
}

#[test]
fn a_message_that_is_gone_is_an_error() {
    let mut mail = Mail::new();
    let messages = [mail.add(b"Subject: a\r\n\r\nHi\r\n")];
    let none = |_: usize, _: &[&str]| -> Vec<String> { Vec::new() };
    let other: DocId = messages[0].doc_id + 77;
    let result = mail.core.copied_markdown(&messages, &CopyScope::Message(other), &none);
    assert!(matches!(result, Err(CoreError::NotAMessage)), "{result:?}");
    let gone = CopiedMessage { doc_id: other, ..messages[0].clone() };
    assert!(mail.core.copied_markdown(&[gone], &CopyScope::Message(other), &none).is_err());
}
