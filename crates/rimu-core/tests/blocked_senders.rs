//! End-to-end tests for blocked senders: store a message as new mail, run
//! the rules step, look at where it went, the action queue and the
//! notifier's query.

use rimu_core::{Core, RulesReport};
use rimu_model::DocId;
use rimu_store::{
    AccountId, ActionKind, Arrival, Flags, Location, MailboxId, MailboxRole, MatchMode, RuleAction, RuleCondition,
    RuleDraft, RuleField, RuleTest,
};

/// Build a raw message from a sender.
fn raw(id: &str, from: &str, subject: &str) -> Vec<u8> {
    format!(
        "Message-ID: <{id}>\r\nFrom: {from}\r\nTo: me@example.com\r\nSubject: {subject}\r\n\
         Date: Mon, 16 Nov 2026 10:00:00 +0000\r\nContent-Type: text/plain; charset=utf-8\r\n\r\nHello.\r\n"
    )
    .into_bytes()
}

/// An account with an Inbox, a label and (optionally) a Junk mailbox.
struct Fixture {
    /// Keeps the data directory alive.
    _dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The account.
    account: AccountId,
    /// Its Inbox.
    inbox: MailboxId,
    /// Its spam mailbox, when it has one.
    junk: Option<MailboxId>,
    /// A label.
    label: MailboxId,
    /// The next UID to hand out in the Inbox.
    next_uid: u32,
}

impl Fixture {
    /// Open a core with one account and its mailboxes.
    ///
    /// Input: whether the account has a Junk mailbox. Returns the fixture.
    fn new(with_junk: bool) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let add = |name: &str, role: Option<MailboxRole>| core.store().upsert_mailbox(account, name, role).unwrap();
        let inbox = add("INBOX", Some(MailboxRole::Inbox));
        let junk = with_junk.then(|| add("Junk", Some(MailboxRole::Junk)));
        let label = add("Shops", None);
        Self { _dir: dir, core, account, inbox, junk, label, next_uid: 1 }
    }

    /// Store a message in the Inbox the way sync does.
    ///
    /// Inputs: the sender (a From header value), the subject and how sync
    /// came across it. Returns the message's id.
    fn deliver(&mut self, from: &str, subject: &str, arrival: Arrival) -> DocId {
        let location = Location { mailbox: self.inbox, uid: self.next_uid, flags: Flags::default(), modseq: None };
        let raw = raw(&format!("m{}@x", self.next_uid), from, subject);
        self.next_uid += 1;
        self.core.ingest_as(&location, &raw, arrival).unwrap().doc_id
    }

    /// Ids of the messages listed in a mailbox, sorted.
    fn listed(&self, mailbox: MailboxId) -> Vec<DocId> {
        let mut ids: Vec<DocId> =
            self.core.store().list_mailbox(mailbox, 0, 100).unwrap().into_iter().map(|m| m.doc_id).collect();
        ids.sort_unstable();
        ids
    }

    /// The kinds of the queued actions that are due right now, in sending order.
    fn queued(&self) -> Vec<ActionKind> {
        self.core.store().due_actions(self.account, i64::MAX).unwrap().into_iter().map(|action| action.kind).collect()
    }

    /// The messages the new-mail notifier would announce, stored after `mark`.
    fn notified(&self, mark: DocId) -> Vec<DocId> {
        self.core
            .store()
            .inbox_messages_after(self.account, mark, 100)
            .unwrap()
            .into_iter()
            .map(|(m, _)| m.doc_id)
            .collect()
    }

    /// Save an enabled rule "from contains `text`" with the given actions.
    fn rule_from(&self, text: &str, actions: Vec<RuleAction>) {
        let draft = RuleDraft {
            account: self.account,
            name: format!("From {text}"),
            enabled: true,
            mode: MatchMode::All,
            conditions: vec![RuleCondition { field: RuleField::From, test: RuleTest::Contains, text: text.into() }],
            actions,
        };
        self.core.create_rule(&draft).unwrap();
    }
}

#[test]
fn new_inbox_mail_from_a_blocked_sender_goes_to_junk_unannounced() {
    let mut f = Fixture::new(true);
    let junk = f.junk.unwrap();
    f.core.set_sender_blocked(" Spam@Shop.Example ", true).unwrap();
    let mark = f.core.store().latest_message_id().unwrap();
    let spam = f.deliver("\"Anna Friend\" <SPAM@shop.example>", "Deal", Arrival::New);
    let other = f.deliver("Anna <anna@example.com>", "Lunch", Arrival::New);

    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!(report.blocked, 1);
    assert_eq!(report.applied(), 1, "the queued move counts, so the pass sends it");

    assert_eq!(f.listed(f.inbox), [other]);
    assert_eq!(f.listed(junk), [spam]);
    assert_eq!(f.queued(), vec![ActionKind::Move { dest: junk }]);
    assert!(f.core.store().is_quiet(spam).unwrap());
    assert_eq!(f.notified(mark), [other]);
    assert!(!f.core.store().is_quiet(other).unwrap(), "mail from other senders is left alone");

    // Once per message.
    assert_eq!(f.core.run_pending_rules(f.account).unwrap(), RulesReport::default());
    assert_eq!(f.queued().len(), 1);
}

#[test]
fn the_block_runs_before_the_rules_and_the_rules_skip_what_it_moved() {
    let mut f = Fixture::new(true);
    let junk = f.junk.unwrap();
    f.rule_from("shop.example", vec![RuleAction::AddLabel(Some(f.label)), RuleAction::Star]);
    f.core.set_sender_blocked("spam@shop.example", true).unwrap();
    let spam = f.deliver("Spam <spam@shop.example>", "Deal", Arrival::New);
    let order = f.deliver("Shop <orders@shop.example>", "Your order", Arrival::New);

    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!((report.blocked, report.checked), (1, 1), "{report:?}");
    assert_eq!(report.rules.len(), 1);
    assert_eq!(report.rules[0].matched, 1, "only the mail that was not blocked reached the rule");

    assert_eq!(f.listed(junk), [spam]);
    assert_eq!(f.listed(f.label), [order]);
    assert_eq!(
        f.queued(),
        vec![
            ActionKind::Move { dest: junk },
            ActionKind::AddLabel { label: f.label },
            ActionKind::SetFlags { add: Flags::FLAGGED, remove: Flags::default() },
        ]
    );
}

#[test]
fn without_a_junk_mailbox_the_mail_stays_in_the_inbox_but_is_not_announced() {
    let mut f = Fixture::new(false);
    f.core.set_sender_blocked("spam@shop.example", true).unwrap();
    let mark = f.core.store().latest_message_id().unwrap();
    let spam = f.deliver("Spam <spam@shop.example>", "Deal", Arrival::New);

    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!(report.blocked, 0);
    assert_eq!(f.listed(f.inbox), [spam]);
    assert!(f.queued().is_empty());
    assert!(f.core.store().is_quiet(spam).unwrap());
    assert!(f.notified(mark).is_empty());
}

#[test]
fn blocking_does_not_move_mail_that_is_already_there() {
    let mut f = Fixture::new(true);
    let earlier = f.deliver("Spam <spam@shop.example>", "Old deal", Arrival::New);
    f.core.run_pending_rules(f.account).unwrap();
    let existing = f.deliver("Spam <spam@shop.example>", "Older deal", Arrival::Existing);

    f.core.set_sender_blocked("spam@shop.example", true).unwrap();
    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!(report, RulesReport::default());
    assert_eq!(f.listed(f.inbox), [earlier, existing]);
    assert!(f.queued().is_empty());
    assert!(!f.core.store().is_quiet(earlier).unwrap());
}

#[test]
fn only_the_address_counts_not_the_display_name() {
    let mut f = Fixture::new(true);
    f.core.set_sender_blocked("spam@shop.example", true).unwrap();
    let named = f.deliver("spam@shop.example <friend@example.com>", "Hi", Arrival::New);
    let similar = f.deliver("Spam <spam@shop.example.org>", "Hi", Arrival::New);

    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!(report.blocked, 0);
    assert_eq!(f.listed(f.inbox), [named, similar]);
    assert!(f.queued().is_empty());
}

#[test]
fn an_unblocked_sender_is_left_alone_and_undo_restores_the_entry() {
    let mut f = Fixture::new(true);
    f.core.set_sender_blocked("spam@shop.example", true).unwrap();
    assert!(f.core.is_sender_blocked("SPAM@shop.example").unwrap());
    let entry = f.core.blocked_senders().unwrap().remove(0);
    assert_eq!(entry.email, "spam@shop.example");

    f.core.set_sender_blocked("Spam@Shop.Example", false).unwrap();
    assert!(!f.core.is_sender_blocked("spam@shop.example").unwrap());
    let mail = f.deliver("Spam <spam@shop.example>", "Deal", Arrival::New);
    assert_eq!(f.core.run_pending_rules(f.account).unwrap().blocked, 0);
    assert_eq!(f.listed(f.inbox), [mail]);

    f.core.restore_blocked_sender(&entry.email, entry.added_at).unwrap();
    assert_eq!(f.core.blocked_senders().unwrap(), vec![entry]);
}

#[test]
fn mail_from_the_users_own_address_is_never_blocked() {
    let mut f = Fixture::new(true);
    f.core.set_sender_blocked("rémi@example.test", true).unwrap();
    let other = f.core.store().add_account("other@example.com", "Me").unwrap();
    f.core.store().add_sender_address(other, "rémi@example.test", "Rémi").unwrap();
    let own = f.deliver("Rémi <rémi@example.test>", "Note to self", Arrival::New);
    assert_eq!(f.core.run_pending_rules(f.account).unwrap().blocked, 0);
    assert_eq!(f.listed(f.inbox), [own]);
}

/// `Rémi@` and `rémi@` are two people: blocking one leaves the other's mail,
/// which may be the user's own, where it is.
#[test]
fn only_the_mailbox_that_was_blocked_goes_to_junk() {
    let mut f = Fixture::new(true);
    f.core.store().add_sender_address(f.account, "rémi@example.test", "Rémi").unwrap();
    f.core.set_sender_blocked("Rémi@example.test", true).unwrap();
    assert_eq!(f.core.blocked_senders().unwrap()[0].email, "Rémi@example.test");
    assert!(!f.core.is_sender_blocked("rémi@example.test").unwrap());
    let theirs = f.deliver("Rémi <Rémi@example.test>", "Deal", Arrival::New);
    let own = f.deliver("Rémi <rémi@example.test>", "Note to self", Arrival::New);

    assert_eq!(f.core.run_pending_rules(f.account).unwrap().blocked, 1);
    assert_eq!(f.listed(f.junk.unwrap()), [theirs]);
    assert_eq!(f.listed(f.inbox), [own]);

    f.core.set_sender_blocked("rémi@example.test", false).unwrap();
    assert_eq!(f.core.blocked_senders().unwrap().len(), 1, "the other one was never blocked");
}
