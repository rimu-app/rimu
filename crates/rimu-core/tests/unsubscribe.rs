//! End-to-end tests for unsubscribing: store a message with
//! `List-Unsubscribe` fields the way sync does, ask for the offer, and act
//! on it with a fake one-click client or through the outbox.

use std::sync::Mutex;
use std::time::Duration;

use rimu_core::{Core, CoreError, UnsubscribeMethod, UnsubscribeOffer};
use rimu_model::DocId;
use rimu_net::{OneClickPost, PostError};
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole};

/// The links a newsletter gives: a `mailto:` and an `https:` link.
const BOTH_LINKS: &str =
    "List-Unsubscribe: <mailto:leave@news.example.com?subject=Remove%20me&body=unsubscribe%20me>,\r\n \
     <https://News.Example.com/u?id=7>\r\n";
/// The field that asks for one-click.
const ONE_CLICK: &str = "List-Unsubscribe-Post: List-Unsubscribe=One-Click\r\n";

/// Gmail's `Authentication-Results` field for mail from news.example.com
/// with the given DMARC result.
fn gmail(dmarc: &str) -> String {
    format!(
        "Authentication-Results: mx.google.com;\r\n       dkim=pass header.i=@news.example.com;\r\n       \
         dmarc={dmarc} (p=REJECT sp=REJECT dis=NONE) header.from=news.example.com\r\n"
    )
}

/// A plain-text message from the newsletter.
///
/// Inputs: the Message-ID, header lines to put first, the `From` and the
/// `To` values. Returns the raw message.
fn mail(id: &str, headers: &str, from: &str, to: &str) -> Vec<u8> {
    format!(
        "{headers}Message-ID: <{id}>\r\nFrom: {from}\r\nTo: {to}\r\nSubject: Weekly news\r\n\
         Date: Mon, 16 Nov 2026 10:00:00 +0000\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nNews.\r\n"
    )
    .into_bytes()
}

/// The usual newsletter sender.
const NEWS: &str = "News <News@news.example.com>";

/// An account on Gmail's IMAP host with an Inbox, Junk, Sent and Drafts.
struct Fixture {
    /// Keeps the data directory alive.
    _dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The account.
    account: AccountId,
    /// Its mailboxes by role.
    inbox: MailboxId,
    /// Its Junk mailbox.
    junk: MailboxId,
    /// Its Sent mailbox.
    sent: MailboxId,
    /// Its Drafts mailbox.
    drafts: MailboxId,
    /// The next UID to hand out.
    next_uid: u32,
}

impl Fixture {
    /// Open a core with the account (`me@home.example`, alias
    /// `alias@home.example`) and its mailboxes. Returns the fixture.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@home.example", "Me").unwrap();
        core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
        core.store().add_sender_address(account, "alias@home.example", "Me").unwrap();
        let add = |name: &str, role: MailboxRole| core.store().upsert_mailbox(account, name, Some(role)).unwrap();
        let inbox = add("INBOX", MailboxRole::Inbox);
        let junk = add("[Gmail]/Spam", MailboxRole::Junk);
        let sent = add("[Gmail]/Sent Mail", MailboxRole::Sent);
        let drafts = add("[Gmail]/Drafts", MailboxRole::Drafts);
        Self { _dir: dir, core, account, inbox, junk, sent, drafts, next_uid: 1 }
    }

    /// Store a message in a mailbox the way sync does. Returns its id.
    fn store(&mut self, mailbox: MailboxId, raw: &[u8]) -> DocId {
        let location = Location { mailbox, uid: self.next_uid, flags: Flags::default(), modseq: None };
        self.next_uid += 1;
        self.core.ingest(&location, raw).unwrap().doc_id
    }

    /// Store a verified newsletter in the Inbox with the given link fields.
    /// Returns its id.
    fn newsletter(&mut self, links: &str) -> DocId {
        let id = format!("n{}@news.example.com", self.next_uid);
        let raw = mail(&id, &format!("{}{links}", gmail("pass")), NEWS, "me@home.example");
        let inbox = self.inbox;
        self.store(inbox, &raw)
    }

    /// The offer for a message.
    fn offer(&self, doc: DocId) -> Option<UnsubscribeOffer> {
        self.core.unsubscribe_offer(doc).unwrap()
    }
}

/// A one-click client that records the URLs it was given and answers as told.
struct FakePoster {
    /// The URLs posted to, in order.
    posted: Mutex<Vec<String>>,
    /// The answer to give.
    answer: Result<(), PostError>,
}

impl FakePoster {
    /// A client that answers every request with the given result.
    fn answering(answer: Result<(), PostError>) -> Self {
        Self { posted: Mutex::new(Vec::new()), answer }
    }

    /// The URLs posted to so far.
    fn posted(&self) -> Vec<String> {
        self.posted.lock().unwrap().clone()
    }
}

impl OneClickPost for FakePoster {
    /// Record the URL and give the set answer.
    fn post_one_click(&self, url: &str) -> Result<(), PostError> {
        self.posted.lock().unwrap().push(url.to_string());
        self.answer.clone()
    }
}

#[test]
fn offers_one_click_when_the_post_field_asks_for_it() {
    let mut fx = Fixture::new();
    let doc = fx.newsletter(&format!("{BOTH_LINKS}{ONE_CLICK}"));
    assert_eq!(
        fx.offer(doc),
        Some(UnsubscribeOffer {
            sender: "news@news.example.com".into(),
            own_address: "me@home.example".into(),
            method: UnsubscribeMethod::OneClick {
                url: "https://news.example.com/u?id=7".into(),
                host: "news.example.com".into()
            },
            sender_verified: true,
        })
    );
}

#[test]
fn offers_mail_before_a_web_page_and_a_page_last() {
    let mut fx = Fixture::new();
    let both = fx.newsletter(BOTH_LINKS);
    assert_eq!(
        fx.offer(both).unwrap().method,
        UnsubscribeMethod::Email {
            address: "leave@news.example.com".into(),
            subject: "Remove me".into(),
            body: "unsubscribe me".into()
        }
    );
    let page = fx.newsletter("List-Unsubscribe: <https://news.example.com/page>\r\n");
    assert_eq!(
        fx.offer(page).unwrap().method,
        UnsubscribeMethod::WebPage { url: "https://news.example.com/page".into(), host: "news.example.com".into() }
    );
    let one_click_without_https =
        fx.newsletter(&format!("List-Unsubscribe: <mailto:leave@news.example.com>\r\n{ONE_CLICK}"));
    assert!(matches!(fx.offer(one_click_without_https).unwrap().method, UnsubscribeMethod::Email { .. }));
}

#[test]
fn no_offer_without_a_usable_link() {
    let mut fx = Fixture::new();
    let none = fx.newsletter("");
    let http = fx.newsletter(&format!("List-Unsubscribe: <http://news.example.com/u>\r\n{ONE_CLICK}"));
    let ip = fx.newsletter("List-Unsubscribe: <https://192.0.2.1/u>\r\n");
    for doc in [none, http, ip] {
        assert_eq!(fx.offer(doc), None);
    }
}

/// Messages the account's provider did not confirm, by what is wrong:
/// DMARC failed, no `Authentication-Results` at all, and one written by
/// another server.
fn unconfirmed(links: &str) -> Vec<(&'static str, Vec<u8>)> {
    let forged = format!("Authentication-Results: mx.evil.example; dmarc=pass header.from=news.example.com\r\n{links}");
    vec![
        ("failed", mail("f@x", &format!("{}{links}", gmail("fail")), NEWS, "me@home.example")),
        ("unchecked", mail("u@x", links, NEWS, "me@home.example")),
        ("forged", mail("g@x", &forged, NEWS, "me@home.example")),
    ]
}

#[test]
fn a_sender_the_provider_did_not_confirm_is_offered_and_marked() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    for (what, raw) in unconfirmed(&format!("{BOTH_LINKS}{ONE_CLICK}")) {
        let doc = fx.store(inbox, &raw);
        assert_eq!(
            fx.offer(doc),
            Some(UnsubscribeOffer {
                sender: "news@news.example.com".into(),
                own_address: "me@home.example".into(),
                method: UnsubscribeMethod::OneClick {
                    url: "https://news.example.com/u?id=7".into(),
                    host: "news.example.com".into()
                },
                sender_verified: false,
            }),
            "{what}"
        );
    }
    let verified = fx.newsletter(BOTH_LINKS);
    assert!(fx.offer(verified).unwrap().sender_verified);
}

#[test]
fn no_offer_for_more_than_one_sender() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let two_addresses = mail(
        "t@x",
        &format!("{}{BOTH_LINKS}", gmail("pass")),
        "news@news.example.com, other@news.example.com",
        "me@home.example",
    );
    // Two `From` fields, with and without the provider's word for the domain.
    let second_field = format!("{BOTH_LINKS}From: Other <other@elsewhere.example>\r\n");
    let two_fields = mail("d@x", &format!("{}{second_field}", gmail("pass")), NEWS, "me@home.example");
    let two_fields_unconfirmed = mail("e@x", &second_field, NEWS, "me@home.example");
    for raw in [two_addresses, two_fields, two_fields_unconfirmed] {
        let doc = fx.store(inbox, &raw);
        assert_eq!(fx.offer(doc), None, "{}", String::from_utf8_lossy(&raw));
    }
}

#[test]
fn no_offer_for_unconfirmed_mail_in_junk_or_from_the_user() {
    let mut fx = Fixture::new();
    let (inbox, junk) = (fx.inbox, fx.junk);
    for (what, raw) in unconfirmed(BOTH_LINKS) {
        let doc = fx.store(junk, &raw);
        assert_eq!(fx.offer(doc), None, "{what} in Junk");
    }
    let own = mail("own@x", BOTH_LINKS, "Me <alias@home.example>", "me@home.example");
    let doc = fx.store(inbox, &own);
    assert_eq!(fx.offer(doc), None, "the user's own address");
}

#[test]
fn an_unconfirmed_sender_is_asked_and_written_to_like_any_other() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let one_click = fx.store(inbox, &mail("o@x", &format!("{BOTH_LINKS}{ONE_CLICK}"), NEWS, "me@home.example"));
    let poster = FakePoster::answering(Ok(()));
    fx.core.unsubscribe_one_click(one_click, &poster).unwrap();
    assert_eq!(poster.posted(), ["https://news.example.com/u?id=7"]);
    assert_eq!(fx.core.unsubscribe_requested_senders().unwrap(), ["news@news.example.com"]);

    fx.core.set_unsubscribe_requested("news@news.example.com", false).unwrap();
    let by_mail = fx.store(inbox, &mail("m@x", BOTH_LINKS, NEWS, "me@home.example"));
    let id = fx.core.unsubscribe_email(by_mail, Duration::from_secs(10)).unwrap();
    let queued = fx.core.store().outbox(fx.account).unwrap();
    assert_eq!((queued.len(), queued[0].id), (1, id));
    assert_eq!(queued[0].rcpt_to, ["leave@news.example.com"]);
    assert_eq!(fx.core.unsubscribe_requested_senders().unwrap(), ["news@news.example.com"]);
}

#[test]
fn no_offer_for_mail_in_junk_sent_or_drafts() {
    let mut fx = Fixture::new();
    for (n, mailbox) in [fx.junk, fx.sent, fx.drafts].into_iter().enumerate() {
        let raw = mail(&format!("{n}@x"), &format!("{}{BOTH_LINKS}", gmail("pass")), NEWS, "me@home.example");
        let doc = fx.store(mailbox, &raw);
        assert_eq!(fx.offer(doc), None, "mailbox {mailbox:?}");
    }
}

#[test]
fn no_offer_for_mail_from_the_users_own_addresses() {
    let mut fx = Fixture::new();
    let other = fx.core.store().add_account("other@elsewhere.example", "Other").unwrap();
    fx.core.store().add_sender_address(other, "news@news.example.com", "Me too").unwrap();
    let doc = fx.newsletter(BOTH_LINKS);
    assert_eq!(fx.offer(doc), None, "an alias of another account is the user's own");

    let inbox = fx.inbox;
    let own = mail(
        "own@x",
        &format!("Authentication-Results: mx.google.com; dmarc=pass header.from=home.example\r\n{BOTH_LINKS}"),
        "Me <ME@home.example>",
        "me@home.example",
    );
    let doc = fx.store(inbox, &own);
    assert_eq!(fx.offer(doc), None);

    // An own address with a capital outside ASCII is the user's own as
    // written; the same letters with a small one are another sender.
    let account = fx.account;
    fx.core.store().add_sender_address(account, "Édition@news.example.com", "Me").unwrap();
    let headers = format!("{}{BOTH_LINKS}", gmail("pass"));
    let mine = mail("mine@x", &headers, "Me <Édition@news.example.com>", "me@home.example");
    let doc = fx.store(inbox, &mine);
    assert_eq!(fx.offer(doc), None, "the user's own address, as written");
    let theirs = mail("theirs@x", &headers, "News <édition@news.example.com>", "me@home.example");
    let doc = fx.store(inbox, &theirs);
    assert!(fx.offer(doc).is_some(), "another mailbox: a sender like any other");
}

#[test]
fn html_and_plain_text_mail_are_both_offered() {
    let mut fx = Fixture::new();
    let plain = fx.newsletter(BOTH_LINKS);
    assert!(fx.offer(plain).is_some());
    let html = format!(
        "{}{BOTH_LINKS}Message-ID: <h@x>\r\nFrom: {NEWS}\r\nTo: me@home.example\r\nSubject: News\r\n\
         Content-Type: text/html; charset=utf-8\r\n\r\n<p>News</p>\r\n",
        gmail("pass")
    );
    let inbox = fx.inbox;
    let doc = fx.store(inbox, html.as_bytes());
    assert!(fx.offer(doc).is_some());
}

#[test]
fn the_own_address_is_the_one_written_to_or_the_default() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let links = format!("{}{BOTH_LINKS}", gmail("pass"));
    let to_alias = fx.store(inbox, &mail("a@x", &links, NEWS, "Me <Alias@Home.example>"));
    assert_eq!(fx.offer(to_alias).unwrap().own_address, "alias@home.example");
    let to_list = fx.store(inbox, &mail("l@x", &links, NEWS, "list@news.example.com"));
    assert_eq!(fx.offer(to_list).unwrap().own_address, "me@home.example");
}

#[test]
fn one_click_records_the_sender_only_when_the_request_succeeds() {
    let mut fx = Fixture::new();
    let doc = fx.newsletter(&format!("{BOTH_LINKS}{ONE_CLICK}"));

    let failing = FakePoster::answering(Err(PostError::Status(500)));
    let result = fx.core.unsubscribe_one_click(doc, &failing);
    assert!(matches!(result, Err(CoreError::Unsubscribe(PostError::Status(500)))), "{result:?}");
    assert_eq!(failing.posted(), ["https://news.example.com/u?id=7"]);
    assert!(fx.core.unsubscribe_requested_senders().unwrap().is_empty());

    let working = FakePoster::answering(Ok(()));
    fx.core.unsubscribe_one_click(doc, &working).unwrap();
    assert_eq!(working.posted(), ["https://news.example.com/u?id=7"]);
    assert_eq!(fx.core.unsubscribe_requested_senders().unwrap(), ["news@news.example.com"]);
}

#[test]
fn one_click_needs_a_one_click_offer() {
    let mut fx = Fixture::new();
    let poster = FakePoster::answering(Ok(()));
    let mail_only = fx.newsletter(BOTH_LINKS);
    let none = fx.newsletter("");
    for doc in [mail_only, none] {
        assert!(matches!(fx.core.unsubscribe_one_click(doc, &poster), Err(CoreError::NoUnsubscribe)));
    }
    assert!(poster.posted().is_empty());
    assert!(fx.core.unsubscribe_requested_senders().unwrap().is_empty());
}

#[test]
fn the_unsubscribe_message_is_queued_from_the_own_address_and_recorded() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let links = format!("{}{BOTH_LINKS}", gmail("pass"));
    let doc = fx.store(inbox, &mail("m@x", &links, NEWS, "alias@home.example, someone@else.example"));

    let id = fx.core.unsubscribe_email(doc, Duration::from_secs(10)).unwrap();
    let queued = fx.core.store().outbox(fx.account).unwrap();
    assert_eq!(queued.len(), 1);
    assert_eq!(queued[0].id, id);
    assert_eq!(queued[0].mail_from, "alias@home.example");
    assert_eq!(queued[0].rcpt_to, ["leave@news.example.com"]);
    assert_eq!(queued[0].subject, "Remove me");
    let raw = String::from_utf8(fx.core.store().outgoing_raw(id).unwrap()).unwrap();
    assert!(raw.contains("To: <leave@news.example.com>"), "{raw}");
    assert!(raw.contains("unsubscribe me"), "{raw}");
    for absent in ["Cc:", "Bcc:", "In-Reply-To:", "someone@else.example"] {
        assert!(!raw.contains(absent), "{absent}: {raw}");
    }
    assert_eq!(fx.core.unsubscribe_requested_senders().unwrap(), ["news@news.example.com"]);

    // Undo: the app takes the message back and clears the mark.
    assert!(fx.core.cancel_send(id).unwrap());
    fx.core.set_unsubscribe_requested("news@news.example.com", false).unwrap();
    assert!(fx.core.unsubscribe_requested_senders().unwrap().is_empty());
}

#[test]
fn the_unsubscribe_message_has_a_subject_and_shows_html_from_the_link_as_text() {
    let mut fx = Fixture::new();
    let doc = fx.newsletter("List-Unsubscribe: <mailto:leave@news.example.com?body=%3Cimg%20src=x%3E%20stop>\r\n");
    let id = fx.core.unsubscribe_email(doc, Duration::ZERO).unwrap();
    let item = fx.core.store().outgoing(id).unwrap().unwrap();
    assert_eq!(item.subject, "unsubscribe");
    let raw = String::from_utf8(fx.core.store().outgoing_raw(id).unwrap()).unwrap();
    assert!(raw.contains("&lt;img src=x&gt; stop"), "the HTML part shows it as text: {raw}");
    assert_eq!(raw.matches("<img src=x> stop").count(), 1, "only the plain-text part has it as written: {raw}");
}

#[test]
fn the_unsubscribe_message_needs_a_mail_offer() {
    let mut fx = Fixture::new();
    let one_click = fx.newsletter(&format!("{BOTH_LINKS}{ONE_CLICK}"));
    let page = fx.newsletter("List-Unsubscribe: <https://news.example.com/page>\r\n");
    for doc in [one_click, page] {
        assert!(matches!(fx.core.unsubscribe_email(doc, Duration::ZERO), Err(CoreError::NoUnsubscribe)));
    }
    assert!(fx.core.store().outbox(fx.account).unwrap().is_empty());
}

#[test]
fn requests_can_be_set_cleared_and_listed() {
    let fx = Fixture::new();
    fx.core.set_unsubscribe_requested(" Zed@Example.com ", true).unwrap();
    fx.core.set_unsubscribe_requested("anna@example.com", true).unwrap();
    assert_eq!(fx.core.unsubscribe_requested_senders().unwrap(), ["anna@example.com", "zed@example.com"]);
    fx.core.set_unsubscribe_requested("ZED@example.com", false).unwrap();
    assert_eq!(fx.core.unsubscribe_requested_senders().unwrap(), ["anna@example.com"]);
}
