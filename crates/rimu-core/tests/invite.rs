//! End-to-end tests for meeting invitations: store an invitation the way
//! sync does (Google's shape: a `text/calendar` alternative and an
//! `invite.ics` attachment; Outlook's: one `text/calendar` alternative),
//! read its card, answer it through the outbox, and undo the answer.

use std::time::Duration;

use rimu_calendar::{parse_invite, Method, PartStat};
use rimu_core::{Core, CoreError, InviteAnswer, InviteCard, InviteState, InviteTime, StoredInviteAnswer};
use rimu_model::DocId;
use rimu_store::{AccountId, Flags, Location, MailboxId, MailboxRole, OutboxId};

/// Google's invitation: Maya invites `Gleb@Example.org` and Tomás.
const GOOGLE: &str = include_str!("../../rimu-calendar/tests/fixtures/google_request_utc.ics");
/// Outlook's invitation: Chinedu invites gleb@example.org, Linh and a room.
const OUTLOOK: &str = include_str!("../../rimu-calendar/tests/fixtures/outlook_request.ics");
/// Outlook's cancellation of the same meeting.
const CANCEL: &str = include_str!("../../rimu-calendar/tests/fixtures/cancel.ics");
/// An attendee's answer (Maya declines Gleb's coffee).
const REPLY: &str = include_str!("../../rimu-calendar/tests/fixtures/reply.ics");
/// The UID of [`GOOGLE`].
const GOOGLE_UID: &str = "5q2h9v7k1m3n8b4c6x0z2a4s6d@google.com";
/// The time the tests answer at.
const NOW: i64 = 1_797_000_000;

/// Gmail's `Authentication-Results` field for mail from `domain` with the
/// given DMARC result.
fn gmail(domain: &str, dmarc: &str) -> String {
    format!(
        "Authentication-Results: mx.google.com;\r\n       dkim=pass header.i=@{domain};\r\n       \
         dmarc={dmarc} (p=REJECT sp=REJECT dis=NONE) header.from={domain}\r\n"
    )
}

/// Google's shape: `multipart/mixed` of an alternative (text, HTML,
/// `text/calendar`) and the same calendar as `invite.ics`, then `extra`
/// attachment parts.
///
/// Inputs: the Message-ID, the header lines to put first, the `From`, the
/// calendar and the extra parts. Returns the raw message.
fn google_mail(id: &str, headers: &str, from: &str, ics: &str, extra: &str) -> Vec<u8> {
    format!(
        "{headers}Message-ID: <{id}>\r\nFrom: {from}\r\nTo: gleb@example.org\r\nSubject: Invitation: Q1 planning\r\n\
         Date: Thu, 10 Dec 2026 09:15:12 +0000\r\nMIME-Version: 1.0\r\n\
         Content-Type: multipart/mixed; boundary=\"mix\"\r\n\r\n--mix\r\n\
         Content-Type: multipart/alternative; boundary=\"alt\"\r\n\r\n--alt\r\n\
         Content-Type: text/plain; charset=UTF-8\r\n\r\nYou have been invited.\r\n--alt\r\n\
         Content-Type: text/html; charset=UTF-8\r\n\r\n<p>You have been invited.</p>\r\n--alt\r\n\
         Content-Type: text/calendar; charset=UTF-8; method=REQUEST\r\n\r\n{ics}\r\n--alt--\r\n\r\n--mix\r\n\
         Content-Type: application/ics; name=\"invite.ics\"\r\n\
         Content-Disposition: attachment; filename=\"invite.ics\"\r\n\r\n{ics}\r\n{extra}--mix--\r\n"
    )
    .into_bytes()
}

/// An extra attachment part for [`google_mail`].
fn extra_part(content_type: &str, name: &str, body: &str) -> String {
    format!(
        "--mix\r\nContent-Type: {content_type}; name=\"{name}\"\r\n\
         Content-Disposition: attachment; filename=\"{name}\"\r\n\r\n{body}\r\n"
    )
}

/// Outlook's shape: one `multipart/alternative` of text and the calendar.
fn outlook_mail(id: &str, headers: &str, from: &str, ics: &str) -> Vec<u8> {
    format!(
        "{headers}Message-ID: <{id}>\r\nFrom: {from}\r\nTo: gleb@example.org\r\nSubject: Migration review\r\n\
         Date: Wed, 9 Dec 2026 18:30:11 +0000\r\nMIME-Version: 1.0\r\n\
         Content-Type: multipart/alternative; boundary=\"alt\"\r\n\r\n--alt\r\n\
         Content-Type: text/plain; charset=utf-8\r\n\r\nLet's review the migration plan.\r\n--alt\r\n\
         Content-Type: text/calendar; charset=\"utf-8\"; method=REQUEST\r\n\
         Content-Transfer-Encoding: 8bit\r\n\r\n{ics}\r\n--alt--\r\n"
    )
    .into_bytes()
}

/// Maya, the organizer of [`GOOGLE`].
const MAYA: &str = "Maya Lindqvist <maya.lindqvist@example.com>";
/// Chinedu, the organizer of [`OUTLOOK`].
const CHINEDU: &str = "\"Okafor, Chinedu\" <Chinedu.Okafor@contoso.com>";

/// An account on Gmail's IMAP host with an Inbox, Junk, Sent and Drafts.
struct Fixture {
    /// Holds the data directory.
    dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The account.
    account: AccountId,
    /// Its Inbox.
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
    /// Open a core with an account of the given address and name and its
    /// mailboxes. Returns the fixture.
    fn with_account(email: &str, name: &str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account(email, name).unwrap();
        core.store().set_imap_server(account, "imap.gmail.com", 993).unwrap();
        let add = |name: &str, role: MailboxRole| core.store().upsert_mailbox(account, name, Some(role)).unwrap();
        let inbox = add("INBOX", MailboxRole::Inbox);
        let junk = add("[Gmail]/Spam", MailboxRole::Junk);
        let sent = add("[Gmail]/Sent Mail", MailboxRole::Sent);
        let drafts = add("[Gmail]/Drafts", MailboxRole::Drafts);
        Self { dir, core, account, inbox, junk, sent, drafts, next_uid: 1 }
    }

    /// The usual fixture: the account `gleb@example.org`, "Gleb".
    fn new() -> Self {
        Self::with_account("gleb@example.org", "Gleb")
    }

    /// Run SQL on the store's database from another connection. Input: the
    /// statements.
    fn sql(&self, statements: &str) {
        let path = self.dir.path().join("store").join("rimu.db");
        rusqlite::Connection::open(path).unwrap().execute_batch(statements).unwrap();
    }

    /// Store a message in a mailbox the way sync does. Returns its id.
    fn store(&mut self, mailbox: MailboxId, raw: &[u8]) -> DocId {
        let location = Location { mailbox, uid: self.next_uid, flags: Flags::default(), modseq: None };
        self.next_uid += 1;
        self.core.ingest(&location, raw).unwrap().doc_id
    }

    /// Store a verified Google invitation with this calendar in the Inbox.
    /// Returns its id.
    fn google(&mut self, ics: &str) -> DocId {
        let id = format!("g{}@google.com", self.next_uid);
        let raw = google_mail(&id, &gmail("example.com", "pass"), MAYA, ics, "");
        let inbox = self.inbox;
        self.store(inbox, &raw)
    }

    /// The card of a message.
    fn card(&self, doc: DocId) -> Option<InviteCard> {
        self.core.invite_card(doc).unwrap()
    }

    /// The state of a message's card; panics when it has none.
    fn state(&self, doc: DocId) -> InviteState {
        self.card(doc).expect("a card").state
    }
}

/// The 2026-12-15 15:00 UTC start of [`GOOGLE`].
const GOOGLE_START: i64 = 1_797_346_800;

#[test]
fn a_google_invitation_gives_a_card() {
    let mut fx = Fixture::new();
    let doc = fx.google(GOOGLE);
    assert_eq!(
        fx.card(doc),
        Some(InviteCard {
            title: "Q1 planning".into(),
            start: InviteTime::Instant { utc_seconds: GOOGLE_START, tzid: None },
            end: Some(InviteTime::Instant { utc_seconds: GOOGLE_START + 1_800, tzid: None }),
            repeat: None,
            location: Some("Room 4.12 (Sauna), Building B".into()),
            organizer_name: Some("Maya Lindqvist".into()),
            guest_names: vec!["Tomás Ruiz".into()],
            you_are_guest: true,
            state: InviteState::Unanswered,
        })
    );
    assert_eq!(
        fx.core.invite_ics(doc).unwrap().map(|ics| String::from_utf8(ics).unwrap().contains(GOOGLE_UID)),
        Some(true)
    );
}

#[test]
fn an_outlook_invitation_gives_a_card() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let doc = fx.store(inbox, &outlook_mail("o@contoso.com", &gmail("contoso.com", "pass"), CHINEDU, OUTLOOK));
    let card = fx.card(doc).unwrap();
    assert_eq!(card.title, "Migration review – größere Änderungen");
    assert_eq!(
        card.start,
        InviteTime::Instant { utc_seconds: 1_797_354_000, tzid: Some("America/Los_Angeles".into()) }
    );
    assert_eq!(card.organizer_name.as_deref(), Some("Okafor, Chinedu"));
    assert_eq!(card.guest_names, ["Ngo, Linh", "Conf Room Rainier (12)"]);
    assert!(card.you_are_guest);
    assert_eq!(card.state, InviteState::Unanswered);
}

#[test]
fn no_card_without_a_readable_invitation() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let auth = gmail("example.com", "pass");
    let plain = format!(
        "{auth}Message-ID: <p@x>\r\nFrom: {MAYA}\r\nTo: gleb@example.org\r\nSubject: Hi\r\n\r\nNo meeting.\r\n"
    );
    let plain = fx.store(inbox, plain.as_bytes());
    let garbage = fx.store(inbox, &google_mail("bad@x", &auth, MAYA, "BEGIN:VCALENDAR\r\nEND:VCALENDAR", ""));
    let reply = fx.store(inbox, &google_mail("r@x", &auth, MAYA, REPLY, ""));
    let counter =
        fx.store(inbox, &google_mail("c@x", &auth, MAYA, &GOOGLE.replace("METHOD:REQUEST", "METHOD:COUNTER"), ""));
    let other = fx.store(inbox, &google_mail("a@x", &auth, MAYA, &GOOGLE.replace("METHOD:REQUEST", "METHOD:ADD"), ""));
    for doc in [plain, garbage, reply, counter, other] {
        assert_eq!(fx.card(doc), None);
        assert_eq!(fx.core.invite_ics(doc).unwrap(), None);
    }
}

#[test]
fn no_card_for_the_users_own_mail() {
    let mut fx = Fixture::new();
    let auth = gmail("example.com", "pass");
    for (n, mailbox) in [fx.sent, fx.drafts].into_iter().enumerate() {
        let doc = fx.store(mailbox, &google_mail(&format!("{n}@x"), &auth, MAYA, GOOGLE, ""));
        assert_eq!(fx.card(doc), None, "mailbox {mailbox:?}");
    }
    let other = fx.core.store().add_account("maya.lindqvist@example.com", "Maya").unwrap();
    assert!(other.0 > 0);
    let doc = fx.google(GOOGLE);
    assert_eq!(fx.card(doc), None, "sent from one of the user's addresses");
}

#[test]
fn own_mail_is_told_by_the_address_as_written() {
    // The user's address has a capital outside ASCII: an invitation
    // from it is the user's own; one from the same letters with a small
    // one comes from somebody else and gets its card.
    let mut fx = Fixture::new();
    let auth = gmail("example.com", "pass");
    let inbox = fx.inbox;
    let other = fx.core.store().add_account("Élodie@example.com", "Élodie").unwrap();
    assert!(other.0 > 0);
    let mine = fx.store(inbox, &google_mail("mine@x", &auth, "Élodie <Élodie@example.com>", GOOGLE, ""));
    assert_eq!(fx.card(mine), None, "the user's own address, as written");
    let theirs = fx.store(inbox, &google_mail("theirs@x", &auth, "Élodie <élodie@example.com>", GOOGLE, ""));
    assert!(fx.card(theirs).is_some(), "another mailbox: an invitation like any other");
}

#[test]
fn cancellations_are_shown_as_cancelled() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let cancel = fx.store(inbox, &outlook_mail("x@contoso.com", &gmail("contoso.com", "pass"), CHINEDU, CANCEL));
    assert_eq!(fx.state(cancel), InviteState::Cancelled);
    let status = fx.google(&GOOGLE.replace("STATUS:CONFIRMED", "STATUS:CANCELLED"));
    assert_eq!(fx.state(status), InviteState::Cancelled);
    // Even unverified and in Junk, a cancellation reads as one.
    let junk = fx.junk;
    let doc = fx.store(junk, &outlook_mail("y@contoso.com", "", CHINEDU, CANCEL));
    assert_eq!(fx.state(doc), InviteState::Cancelled);
}

#[test]
fn some_invitations_can_only_be_read() {
    let mut fx = Fixture::new();
    let publish = fx.google(&GOOGLE.replace("METHOD:REQUEST", "METHOD:PUBLISH"));
    let no_method = fx.google(&GOOGLE.replace("METHOD:REQUEST\r\n", "").replace("METHOD:REQUEST\n", ""));
    let not_a_guest = fx.google(&GOOGLE.replace("Gleb@Example.org", "someone@example.net"));
    let no_organizer = fx.google(
        &GOOGLE
            .replace("ORGANIZER;CN=Maya Lindqvist:mailto:maya.lindqvist@example.com\r\n", "")
            .replace("ORGANIZER;CN=Maya Lindqvist:mailto:maya.lindqvist@example.com\n", ""),
    );
    let (inbox, junk) = (fx.inbox, fx.junk);
    let in_junk = fx.store(junk, &google_mail("j@x", &gmail("example.com", "pass"), MAYA, GOOGLE, ""));
    let failed = fx.store(inbox, &google_mail("f@x", &gmail("example.com", "fail"), MAYA, GOOGLE, ""));
    let unchecked = fx.store(inbox, &google_mail("u@x", "", MAYA, GOOGLE, ""));
    let cases = [
        ("publish", publish),
        ("no method", no_method),
        ("not a guest", not_a_guest),
        ("no organizer", no_organizer),
        ("junk", in_junk),
        ("dmarc failed", failed),
        ("unchecked", unchecked),
    ];
    for (name, doc) in cases {
        assert_eq!(fx.state(doc), InviteState::ReadOnly, "{name}");
        assert!(fx.core.invite_ics(doc).unwrap().is_some(), "{name}: Add to Calendar still works");
        let refused = fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::ZERO, NOW);
        assert!(matches!(refused, Err(CoreError::InviteNotAnswerable)), "{name}: {refused:?}");
    }
    assert!(!fx.card(not_a_guest).unwrap().you_are_guest);
    assert!(fx.core.store().outbox(fx.account).unwrap().is_empty());
}

#[test]
fn a_stored_answer_does_not_open_a_junk_or_unverified_copy() {
    let mut fx = Fixture::new();
    let doc = fx.google(GOOGLE);
    fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::ZERO, NOW).unwrap();
    let (inbox, junk) = (fx.inbox, fx.junk);
    let in_junk = fx.store(junk, &google_mail("j@x", &gmail("example.com", "pass"), MAYA, GOOGLE, ""));
    let unchecked = fx.store(inbox, &google_mail("u@x", "", MAYA, GOOGLE, ""));
    assert_eq!(fx.state(in_junk), InviteState::ReadOnly);
    assert_eq!(fx.state(unchecked), InviteState::ReadOnly);
}

#[test]
fn answering_queues_one_reply_to_the_organizer() {
    let mut fx = Fixture::new();
    let doc = fx.google(GOOGLE);
    let reply = fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::from_secs(10), NOW).unwrap();
    assert_eq!(reply.organizer_name, "Maya Lindqvist");
    assert_eq!(reply.previous, None);

    let queued = fx.core.store().outbox(fx.account).unwrap();
    assert_eq!(queued.len(), 1);
    assert_eq!(queued[0].id, reply.outbox_id);
    assert_eq!(queued[0].mail_from, "gleb@example.org");
    assert_eq!(queued[0].rcpt_to, ["maya.lindqvist@example.com"]);
    assert_eq!(queued[0].subject, "Accepted: Q1 planning");
    assert_eq!(queued[0].marks, None, "answering an invitation is no reply to it");

    let raw = fx.core.store().outgoing_raw(reply.outbox_id).unwrap();
    let text = String::from_utf8_lossy(&raw).into_owned();
    assert!(
        text.contains("From: \"Gleb\" <gleb@example.org>") || text.contains("From: Gleb <gleb@example.org>"),
        "{text}"
    );
    assert!(text.contains("maya.lindqvist@example.com"), "{text}");
    assert!(text.contains("In-Reply-To: <g1@google.com>"), "{text}");
    assert!(text.contains("Content-Type: text/calendar; method=\"REPLY\"; charset=\"UTF-8\""), "{text}");
    assert!(text.contains("Accepted: Q1 planning"), "{text}");
    assert!(!text.contains("attachment"), "the calendar is not an attachment: {text}");

    let ics = rimu_mime::invitation_calendar(&raw).expect("a calendar part");
    let answer = parse_invite(&ics).unwrap();
    assert_eq!(answer.method, Method::Reply);
    assert_eq!(answer.uid, GOOGLE_UID);
    assert_eq!(answer.sequence, 0);
    assert_eq!(answer.dtstamp_utc_seconds, Some(NOW));
    assert_eq!(answer.organizer.unwrap().email, "maya.lindqvist@example.com");
    assert_eq!(answer.attendees.len(), 1);
    assert_eq!(answer.attendees[0].partstat, PartStat::Accepted);
    let ics_text = String::from_utf8(ics).unwrap();
    assert!(ics_text.contains("mailto:gleb@example.org"), "{ics_text}");

    assert_eq!(fx.state(doc), InviteState::Answered(InviteAnswer::Accepted));
}

#[test]
fn every_answer_has_its_subject_and_partstat() {
    for (answer, subject, partstat) in [
        (InviteAnswer::Accepted, "Accepted: Q1 planning", PartStat::Accepted),
        (InviteAnswer::Maybe, "Tentative: Q1 planning", PartStat::Tentative),
        (InviteAnswer::Declined, "Declined: Q1 planning", PartStat::Declined),
    ] {
        let mut fx = Fixture::new();
        let doc = fx.google(GOOGLE);
        let reply = fx.core.answer_invite(doc, answer, Duration::ZERO, NOW).unwrap();
        let item = fx.core.store().outgoing(reply.outbox_id).unwrap().unwrap();
        assert_eq!(item.subject, subject);
        let raw = fx.core.store().outgoing_raw(reply.outbox_id).unwrap();
        let ics = rimu_mime::invitation_calendar(&raw).unwrap();
        assert_eq!(parse_invite(&ics).unwrap().attendees[0].partstat, partstat);
        assert_eq!(fx.state(doc), InviteState::Answered(answer));
    }
}

#[test]
fn the_attendee_is_matched_through_an_alias_and_written_as_stored() {
    let mut fx = Fixture::with_account("me@home.example", "Me");
    fx.core.store().add_sender_address(fx.account, "GLEB@example.org", "Gleb Alias").unwrap();
    let doc = fx.google(GOOGLE);
    let card = fx.card(doc).unwrap();
    assert!(card.you_are_guest);
    assert_eq!(card.guest_names, ["Tomás Ruiz"], "the user is not a guest to show");
    let reply = fx.core.answer_invite(doc, InviteAnswer::Maybe, Duration::ZERO, NOW).unwrap();
    let item = fx.core.store().outgoing(reply.outbox_id).unwrap().unwrap();
    let stored = fx.core.store().sender_addresses(fx.account).unwrap()[1].email.clone();
    assert_eq!(item.mail_from, stored);
    let raw = fx.core.store().outgoing_raw(reply.outbox_id).unwrap();
    let text = String::from_utf8_lossy(&raw).into_owned();
    assert!(text.contains("Gleb Alias"), "{text}");
    let ics = String::from_utf8(rimu_mime::invitation_calendar(&raw).unwrap()).unwrap();
    assert!(ics.contains(&format!("mailto:{stored}")), "{ics}");
}

#[test]
fn the_main_address_is_written_exactly_as_stored() {
    let mut fx = Fixture::with_account("Gleb@example.ORG", "Gleb");
    let inbox = fx.inbox;
    let doc = fx.store(inbox, &outlook_mail("o@contoso.com", &gmail("contoso.com", "pass"), CHINEDU, OUTLOOK));
    let reply = fx.core.answer_invite(doc, InviteAnswer::Declined, Duration::ZERO, NOW).unwrap();
    assert_eq!(reply.organizer_name, "Okafor, Chinedu");
    let item = fx.core.store().outgoing(reply.outbox_id).unwrap().unwrap();
    assert_eq!(item.mail_from, "Gleb@example.ORG");
    assert_eq!(item.rcpt_to, ["chinedu.okafor@contoso.com"]);
    let raw = fx.core.store().outgoing_raw(reply.outbox_id).unwrap();
    let ics = String::from_utf8(rimu_mime::invitation_calendar(&raw).unwrap()).unwrap();
    assert!(ics.contains("mailto:Gleb@example.ORG"), "{ics}");
    assert!(ics.contains("PARTSTAT=DECLINED"), "{ics}");
}

#[test]
fn the_answer_is_remembered_and_replaced() {
    let mut fx = Fixture::new();
    let doc = fx.google(GOOGLE);
    let first = fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::ZERO, NOW).unwrap();
    assert_eq!(first.previous, None);
    let second = fx.core.answer_invite(doc, InviteAnswer::Declined, Duration::ZERO, NOW + 60).unwrap();
    assert_eq!(
        second.previous,
        Some(StoredInviteAnswer { sequence: 0, answer: InviteAnswer::Accepted, answered_at: NOW })
    );
    assert_eq!(fx.state(doc), InviteState::Answered(InviteAnswer::Declined));
    // Another copy of the same invitation shows the same answer.
    let copy = fx.google(GOOGLE);
    assert_eq!(fx.state(copy), InviteState::Answered(InviteAnswer::Declined));
}

#[test]
fn an_update_says_what_was_answered_before() {
    let mut fx = Fixture::new();
    let original = fx.google(GOOGLE);
    fx.core.answer_invite(original, InviteAnswer::Maybe, Duration::ZERO, NOW).unwrap();
    let update = fx.google(&GOOGLE.replace("SEQUENCE:0", "SEQUENCE:2"));
    assert_eq!(fx.state(update), InviteState::Updated(InviteAnswer::Maybe));
    assert_eq!(fx.state(original), InviteState::ReadOnly, "an older copy");

    let reply = fx.core.answer_invite(update, InviteAnswer::Accepted, Duration::ZERO, NOW + 1).unwrap();
    assert_eq!(reply.previous.map(|p| (p.sequence, p.answer)), Some((0, InviteAnswer::Maybe)));
    let raw = fx.core.store().outgoing_raw(reply.outbox_id).unwrap();
    assert_eq!(parse_invite(&rimu_mime::invitation_calendar(&raw).unwrap()).unwrap().sequence, 2);
    assert_eq!(fx.state(update), InviteState::Answered(InviteAnswer::Accepted));
    assert_eq!(fx.state(original), InviteState::ReadOnly);
}

/// Once the event was moved or cancelled, an earlier invitation to it takes
/// no answer, also after the later message is gone; a stranger who names
/// the event changes nothing.
#[test]
fn an_overtaken_invitation_is_not_answered() {
    let mut fx = Fixture::new();
    let original = fx.google(GOOGLE);
    let moved = GOOGLE.replace("SEQUENCE:0", "SEQUENCE:1");
    let cancelled = moved.replace("STATUS:CONFIRMED", "STATUS:CANCELLED");
    let inbox = fx.inbox;
    for (id, from) in [("a@x", "Eve <eve@example.net>"), ("b@x", MAYA)] {
        let checked = if from == MAYA { gmail("example.com", "fail") } else { gmail("example.net", "pass") };
        fx.store(inbox, &google_mail(id, &checked, from, &cancelled, ""));
        assert_eq!(fx.state(original), InviteState::Unanswered, "{from}");
    }

    let update = fx.google(&moved);
    assert_eq!(fx.state(original), InviteState::ReadOnly);
    assert_eq!(fx.state(update), InviteState::Unanswered);
    let refused = fx.core.answer_invite(original, InviteAnswer::Accepted, Duration::ZERO, NOW);
    assert!(matches!(refused, Err(CoreError::InviteNotAnswerable)), "{refused:?}");

    fx.google(&cancelled);
    fx.core.store().remove_copy(inbox, fx.next_uid - 1).unwrap();
    for doc in [original, update] {
        assert_eq!(fx.state(doc), InviteState::Cancelled);
    }
}

/// Versions noted under a lower-cased sender are noted again after an upgrade.
#[test]
fn a_cancelled_invitation_stays_cancelled_after_the_upgrade() {
    // The second starts with a Kelvin sign, whose lower case is an ASCII k.
    for (from, before) in [("Rémi@example.com", "rémi@example.com"), ("\u{212a}ai@example.com", "kai@example.com")] {
        cancelled_after_the_upgrade(from, before);
    }
}

/// Store an invitation and its cancellation, put the versions back as they
/// were kept before and open the store again.
///
/// Inputs: the sender and the address the versions were kept under.
fn cancelled_after_the_upgrade(from: &str, before: &str) {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let auth = gmail("example.com", "pass");
    let original = fx.store(inbox, &google_mail("one@x", &auth, from, GOOGLE, ""));
    let cancelled = GOOGLE.replace("SEQUENCE:0", "SEQUENCE:2").replace("STATUS:CONFIRMED", "STATUS:CANCELLED");
    fx.store(inbox, &google_mail("two@x", &auth, from, &cancelled, ""));
    assert_eq!(fx.state(original), InviteState::Cancelled, "{from}");

    // The columns a later migration adds go too, or it could not run again.
    fx.sql(
        "ALTER TABLE outbox DROP COLUMN encrypt; ALTER TABLE draft DROP COLUMN encrypts;
         ALTER TABLE left_draft DROP COLUMN encrypts; ALTER TABLE draft DROP COLUMN may_hold_original;
         ALTER TABLE left_draft DROP COLUMN may_hold_original; ALTER TABLE pgp_key_address DROP COLUMN announced_at;
         ALTER TABLE pgp_key_address DROP COLUMN encrypted_at; ALTER TABLE smime_certificate DROP COLUMN intermediates;",
    );
    fx.sql(&format!("UPDATE invite_version SET sender = '{before}'; PRAGMA user_version = 94;"));
    let Fixture { dir, core, .. } = fx;
    drop(core);
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.invite_card(original).unwrap().unwrap().state, InviteState::Cancelled, "{from}");
}

/// Two people whose addresses differ only in case had one version between
/// them. After the upgrade, each has their own again.
#[test]
fn somebody_elses_cancellation_does_not_count_after_the_upgrade() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let auth = gmail("example.com", "pass");
    let asked = fx.store(inbox, &google_mail("one@x", &auth, "rémi@example.com", GOOGLE, ""));
    let cancelled = GOOGLE.replace("SEQUENCE:0", "SEQUENCE:2").replace("STATUS:CONFIRMED", "STATUS:CANCELLED");
    fx.store(inbox, &google_mail("two@x", &auth, "Rémi@example.com", &cancelled, ""));
    assert_eq!(fx.state(asked), InviteState::Unanswered);

    fx.sql(
        "DELETE FROM invite_version WHERE sender = 'rémi@example.com';
         UPDATE invite_version SET sender = 'rémi@example.com';
         DELETE FROM setting WHERE name = 'invite_versions_noted';",
    );
    let Fixture { dir, core, .. } = fx;
    drop(core);
    let core = Core::open(dir.path()).unwrap();
    assert_eq!(core.invite_card(asked).unwrap().unwrap().state, InviteState::Unanswered);
}

#[test]
fn undo_takes_the_reply_back_and_restores_the_answer() {
    let mut fx = Fixture::new();
    let doc = fx.google(GOOGLE);
    let first = fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::from_secs(30), NOW).unwrap();
    assert!(fx.core.cancel_send(first.outbox_id).unwrap());
    fx.core.restore_invite_answer(doc, first.previous).unwrap();
    assert_eq!(fx.state(doc), InviteState::Unanswered);
    assert!(fx.core.store().outbox(fx.account).unwrap().is_empty());

    let accepted = fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::ZERO, NOW).unwrap();
    let declined = fx.core.answer_invite(doc, InviteAnswer::Declined, Duration::from_secs(30), NOW + 5).unwrap();
    assert!(accepted.previous.is_none());
    assert!(fx.core.cancel_send(declined.outbox_id).unwrap());
    fx.core.restore_invite_answer(doc, declined.previous).unwrap();
    assert_eq!(fx.state(doc), InviteState::Answered(InviteAnswer::Accepted));
}

/// The reply and the remembered answer are stored together: a failure
/// between them leaves neither, so answering again queues one reply.
#[test]
fn an_answer_that_cannot_be_remembered_queues_no_reply() {
    let mut fx = Fixture::new();
    let doc = fx.google(GOOGLE);
    fx.sql("CREATE TRIGGER refuse BEFORE INSERT ON invite_answer BEGIN SELECT RAISE(ABORT, 'refused'); END");
    assert!(fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::ZERO, NOW).is_err());
    assert!(fx.core.store().outbox(fx.account).unwrap().is_empty());
    assert_eq!(fx.state(doc), InviteState::Unanswered);

    fx.sql("DROP TRIGGER refuse");
    let reply = fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::ZERO, NOW + 1).unwrap();
    let queued = fx.core.store().outbox(fx.account).unwrap();
    assert_eq!(queued.iter().map(|item| item.id).collect::<Vec<_>>(), [reply.outbox_id]);
    assert_eq!(fx.state(doc), InviteState::Answered(InviteAnswer::Accepted));
}

/// Undo cancels the reply and puts the answer back together, or does
/// neither; a reply on its way keeps its answer.
#[test]
fn undoing_an_answer_happens_whole_or_not_at_all() {
    let mut fx = Fixture::new();
    let doc = fx.google(GOOGLE);
    let first = fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::from_secs(30), NOW).unwrap();
    fx.sql("CREATE TRIGGER refuse BEFORE DELETE ON invite_answer BEGIN SELECT RAISE(ABORT, 'refused'); END");
    assert!(fx.core.undo_invite_answer(doc, first.outbox_id, first.previous).is_err());
    assert_eq!(fx.core.store().outbox(fx.account).unwrap().len(), 1, "the reply still goes out");
    assert_eq!(fx.state(doc), InviteState::Answered(InviteAnswer::Accepted), "and the card says so");
    fx.sql("DROP TRIGGER refuse");
    assert!(fx.core.undo_invite_answer(doc, first.outbox_id, first.previous).unwrap());
    assert!(fx.core.store().outbox(fx.account).unwrap().is_empty());
    assert_eq!(fx.state(doc), InviteState::Unanswered);
    assert!(!fx.core.undo_invite_answer(doc, first.outbox_id, first.previous).unwrap(), "undone already");

    fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::ZERO, NOW).unwrap();
    let declined = fx.core.answer_invite(doc, InviteAnswer::Declined, Duration::ZERO, NOW + 5).unwrap();
    fx.sql(&format!("UPDATE outbox SET state = 'sending' WHERE id = {}", declined.outbox_id.0));
    assert!(!fx.core.undo_invite_answer(doc, declined.outbox_id, declined.previous).unwrap(), "too late");
    assert_eq!(fx.state(doc), InviteState::Answered(InviteAnswer::Declined));
    fx.sql(&format!("UPDATE outbox SET state = 'queued' WHERE id = {}", declined.outbox_id.0));
    assert!(fx.core.undo_invite_answer(doc, declined.outbox_id, declined.previous).unwrap());
    assert_eq!(fx.state(doc), InviteState::Answered(InviteAnswer::Accepted));
}

#[test]
fn nothing_but_an_open_invitation_is_answered_or_restored() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let plain = format!(
        "{}Message-ID: <p@x>\r\nFrom: {MAYA}\r\nTo: gleb@example.org\r\nSubject: Hi\r\n\r\nNo meeting.\r\n",
        gmail("example.com", "pass")
    );
    let plain = fx.store(inbox, plain.as_bytes());
    let cancel = fx.store(inbox, &outlook_mail("x@contoso.com", &gmail("contoso.com", "pass"), CHINEDU, CANCEL));
    for doc in [plain, cancel] {
        let refused = fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::ZERO, NOW);
        assert!(matches!(refused, Err(CoreError::InviteNotAnswerable)), "{refused:?}");
    }
    assert!(matches!(fx.core.restore_invite_answer(plain, None), Err(CoreError::InviteNotAnswerable)));
    let undone = fx.core.undo_invite_answer(plain, OutboxId(1), None);
    assert!(matches!(undone, Err(CoreError::InviteNotAnswerable)), "{undone:?}");
    assert!(fx.core.store().outbox(fx.account).unwrap().is_empty());
}

#[test]
fn a_card_hides_the_calendar_attachments_and_keeps_the_others_fetchable() {
    let mut fx = Fixture::new();
    let extra = format!(
        "{}{}",
        extra_part("application/pdf", "agenda.pdf", "%PDF-1.4"),
        extra_part("text/calendar", "other.ics", &GOOGLE.replace(GOOGLE_UID, "another-event")),
    );
    let inbox = fx.inbox;
    let auth = gmail("example.com", "pass");
    let with_card = fx.store(inbox, &google_mail("w@x", &auth, MAYA, GOOGLE, &extra));
    assert!(fx.card(with_card).is_some());
    let details = fx.core.message_details(with_card).unwrap();
    let names: Vec<Option<String>> = details.attachments.iter().map(|a| a.filename.clone()).collect();
    assert_eq!(names, [Some("agenda.pdf".to_string()), Some("other.ics".to_string())]);
    assert_eq!(fx.core.attachment(with_card, 0).unwrap().unwrap().filename, "agenda.pdf");
    assert_eq!(fx.core.attachment(with_card, 0).unwrap().unwrap().data, b"%PDF-1.4");
    assert_eq!(fx.core.attachment(with_card, 1).unwrap().unwrap().filename, "other.ics");
    assert_eq!(fx.core.attachment(with_card, 2).unwrap(), None);

    // Without a card (an answer, not an invitation) nothing is hidden.
    let without = fx.store(inbox, &google_mail("n@x", &auth, MAYA, REPLY, &extra));
    assert!(fx.card(without).is_none());
    let details = fx.core.message_details(without).unwrap();
    assert_eq!(details.attachments.len(), 4, "{:?}", details.attachments);
    assert!(details.attachments.iter().any(|a| a.filename.as_deref() == Some("invite.ics")));
    let pdf = details.attachments.iter().position(|a| a.filename.as_deref() == Some("agenda.pdf")).unwrap();
    assert_eq!(fx.core.attachment(without, pdf).unwrap().unwrap().filename, "agenda.pdf");
}

#[test]
fn an_outlook_card_hides_its_calendar_alternative() {
    let mut fx = Fixture::new();
    let inbox = fx.inbox;
    let doc = fx.store(inbox, &outlook_mail("o@contoso.com", &gmail("contoso.com", "pass"), CHINEDU, OUTLOOK));
    assert!(fx.card(doc).is_some());
    assert!(fx.core.message_details(doc).unwrap().attachments.is_empty());
    assert_eq!(fx.core.attachment(doc, 0).unwrap(), None);
}

/// The answer in the outbox of a removed account becomes the draft that
/// Cancel in the Outbox makes of it.
#[test]
fn an_answer_comes_back_from_a_removed_account_as_from_cancel() {
    let mut fx = Fixture::new();
    let doc = fx.google(GOOGLE);
    let answer = || fx.core.answer_invite(doc, InviteAnswer::Accepted, Duration::from_secs(60), NOW).unwrap().outbox_id;
    let (_, cancelled) = fx.core.take_back_outgoing(answer()).unwrap().unwrap();
    let id = answer();
    let removed = fx.core.remove_account_with_outgoing(fx.account).unwrap();
    let unsent: Vec<_> = removed.unsent.into_iter().map(|message| (message.outbox, message.content)).collect();
    assert_eq!(unsent, [(id, cancelled)]);
}
