//! End-to-end tests for mail rules: store a message as new mail, run the
//! rules, look at the local rows and the action queue.

use rimu_core::{ActionActivity, Core, RuleSkip, RulesReport};
use rimu_model::DocId;
use rimu_store::{
    AccountId, ActionKind, Arrival, Flags, Location, MailboxId, MailboxRole, MatchMode, RuleAction, RuleActionKind,
    RuleCondition, RuleDraft, RuleError, RuleField, RuleId, RuleProblem, RuleTest,
};

/// Build a raw message.
fn raw(id: &str, from: &str, to: &str, subject: &str, body: &str) -> Vec<u8> {
    format!(
        "Message-ID: <{id}>\r\nFrom: {from}\r\nTo: {to}\r\nCc: Team <team@example.com>\r\nSubject: {subject}\r\n\
         Date: Mon, 16 Nov 2026 10:00:00 +0000\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n{body}\r\n"
    )
    .into_bytes()
}

/// Build a raw message with one attached file.
fn raw_with_file(id: &str, subject: &str, filename: &str) -> Vec<u8> {
    format!(
        "Message-ID: <{id}>\r\nFrom: Billing <billing@shop.example>\r\nTo: me@example.com\r\nSubject: {subject}\r\n\
         Date: Mon, 16 Nov 2026 10:00:00 +0000\r\nMIME-Version: 1.0\r\n\
         Content-Type: multipart/mixed; boundary=\"b\"\r\n\r\n\
         --b\r\nContent-Type: text/plain\r\n\r\nSee attached.\r\n\
         --b\r\nContent-Type: application/pdf; name=\"{filename}\"\r\n\
         Content-Disposition: attachment; filename=\"{filename}\"\r\n\r\n%PDF-1.4\r\n--b--\r\n"
    )
    .into_bytes()
}

/// An account with every mailbox the actions can need.
struct Fixture {
    /// Keeps the data directory alive.
    _dir: tempfile::TempDir,
    /// The core under test.
    core: Core,
    /// The account.
    account: AccountId,
    /// Its Inbox.
    inbox: MailboxId,
    /// Its archive folder.
    archive: MailboxId,
    /// Its Trash.
    trash: MailboxId,
    /// Its spam mailbox.
    junk: MailboxId,
    /// A label.
    label: MailboxId,
    /// The next UID to hand out in the Inbox.
    next_uid: u32,
}

impl Fixture {
    /// Open a core with one account and its mailboxes.
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let core = Core::open(dir.path()).unwrap();
        let account = core.store().add_account("me@example.com", "Me").unwrap();
        let add = |name: &str, role: Option<MailboxRole>| core.store().upsert_mailbox(account, name, role).unwrap();
        let inbox = add("INBOX", Some(MailboxRole::Inbox));
        let archive = add("Archive", Some(MailboxRole::Archive));
        let trash = add("Trash", Some(MailboxRole::Trash));
        let junk = add("Junk", Some(MailboxRole::Junk));
        let label = add("GitHub", None);
        Self { _dir: dir, core, account, inbox, archive, trash, junk, label, next_uid: 1 }
    }

    /// Store a message in the Inbox the way sync does. Returns its id.
    fn deliver(&mut self, raw: &[u8], arrival: Arrival) -> DocId {
        let location = Location { mailbox: self.inbox, uid: self.next_uid, flags: Flags::default(), modseq: None };
        self.next_uid += 1;
        self.core.ingest_as(&location, raw, arrival).unwrap().doc_id
    }

    /// Store new mail from GitHub in the Inbox. Returns its id.
    fn github(&mut self, n: u32) -> DocId {
        let raw = raw(
            &format!("gh{n}@x"),
            "GitHub <notifications@github.com>",
            "me@example.com",
            &format!("[rimu] Issue {n}"),
            "A new issue was opened.",
        );
        self.deliver(&raw, Arrival::New)
    }

    /// Save a rule of the account. Returns its id.
    fn rule(&self, name: &str, conditions: Vec<RuleCondition>, actions: Vec<RuleAction>) -> RuleId {
        self.core.create_rule(&self.draft(name, conditions, actions)).unwrap()
    }

    /// Build an enabled "all conditions" rule of the account.
    fn draft(&self, name: &str, conditions: Vec<RuleCondition>, actions: Vec<RuleAction>) -> RuleDraft {
        RuleDraft { account: self.account, name: name.into(), enabled: true, mode: MatchMode::All, conditions, actions }
    }

    /// Ids of the messages listed in a mailbox, sorted.
    fn listed(&self, mailbox: MailboxId) -> Vec<DocId> {
        let mut ids: Vec<DocId> =
            self.core.store().list_mailbox(mailbox, 0, 100).unwrap().into_iter().map(|m| m.doc_id).collect();
        ids.sort_unstable();
        ids
    }

    /// Flags of a message's copy in a mailbox.
    fn flags(&self, mailbox: MailboxId, doc_id: DocId) -> Flags {
        self.core.store().list_mailbox(mailbox, 0, 100).unwrap().into_iter().find(|m| m.doc_id == doc_id).unwrap().flags
    }

    /// The kinds of the queued actions that are due right now, in sending order.
    fn queued(&self) -> Vec<ActionKind> {
        self.core.store().due_actions(self.account, i64::MAX).unwrap().into_iter().map(|action| action.kind).collect()
    }
}

/// Build a condition.
fn when(field: RuleField, test: RuleTest, text: &str) -> RuleCondition {
    RuleCondition { field, test, text: text.into() }
}

/// The condition "from contains github".
fn from_github() -> Vec<RuleCondition> {
    vec![when(RuleField::From, RuleTest::Contains, "github")]
}

/// One line per rule of a report: name, matched, acted, skip reason.
fn lines(report: &RulesReport) -> Vec<(&str, usize, usize, Option<RuleSkip>)> {
    report.rules.iter().map(|rule| (rule.name.as_str(), rule.matched, rule.acted, rule.skipped)).collect()
}

#[test]
fn new_mail_in_the_inbox_gets_the_matching_rules_actions_through_the_queue() {
    let mut f = Fixture::new();
    f.rule(
        "GitHub",
        from_github(),
        vec![RuleAction::SkipInbox, RuleAction::AddLabel(Some(f.label)), RuleAction::MarkRead, RuleAction::Star],
    );
    let issue = f.github(1);
    let other = f.deliver(&raw("a@x", "Anna <anna@example.com>", "me@example.com", "Lunch", "Pizza?"), Arrival::New);

    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!(report.checked, 2);
    assert_eq!(lines(&report), [("GitHub", 1, 1, None)]);
    assert_eq!(
        report.rules[0].actions,
        vec![
            ActionActivity { action: RuleAction::SkipInbox, applied: 1, overridden: 0 },
            ActionActivity { action: RuleAction::AddLabel(Some(f.label)), applied: 1, overridden: 0 },
            ActionActivity { action: RuleAction::MarkRead, applied: 1, overridden: 0 },
            ActionActivity { action: RuleAction::Star, applied: 1, overridden: 0 },
        ]
    );
    assert_eq!(report.applied(), 4);

    // Applied locally at once.
    assert_eq!(f.listed(f.inbox), [other]);
    assert_eq!(f.listed(f.archive), [issue]);
    assert_eq!(f.listed(f.label), [issue]);
    assert_eq!(f.flags(f.archive, issue), Flags::SEEN.with(Flags::FLAGGED));
    assert_eq!(f.flags(f.inbox, other), Flags::default(), "mail that matches nothing is left alone");
    // Queued with no undo delay; the label and the flags go before the move, which ends the Inbox copy.
    assert_eq!(
        f.queued(),
        vec![
            ActionKind::AddLabel { label: f.label },
            ActionKind::SetFlags { add: Flags::SEEN, remove: Flags::default() },
            ActionKind::SetFlags { add: Flags::FLAGGED, remove: Flags::default() },
            ActionKind::Move { dest: f.archive },
        ]
    );

    // Once per message.
    assert_eq!(f.core.run_pending_rules(f.account).unwrap(), RulesReport::default());
    assert_eq!(f.queued().len(), 4);
}

#[test]
fn every_action_kind_is_carried_out() {
    for kind in RuleActionKind::ALL {
        let mut f = Fixture::new();
        f.rule("One action", from_github(), vec![kind.with_mailbox(Some(f.label))]);
        let mark = f.core.store().latest_message_id().unwrap();
        let issue = f.github(1);
        let report = f.core.run_pending_rules(f.account).unwrap();
        assert_eq!(lines(&report), [("One action", 1, 1, None)], "{kind:?}");
        assert_eq!(report.rules[0].actions[0].applied, 1, "{kind:?}");

        let stays = !kind.is_move();
        assert_eq!(f.listed(f.inbox) == [issue], stays, "{kind:?}");
        let notified = !f.core.store().inbox_messages_after(f.account, mark, 10).unwrap().is_empty();
        let (queued, expect_notified) = match kind {
            RuleActionKind::AddLabel => (vec![ActionKind::AddLabel { label: f.label }], true),
            RuleActionKind::SkipInbox => (vec![ActionKind::Move { dest: f.archive }], false),
            RuleActionKind::MoveTo => (vec![ActionKind::Move { dest: f.label }], false),
            RuleActionKind::MarkRead => {
                (vec![ActionKind::SetFlags { add: Flags::SEEN, remove: Flags::default() }], true)
            }
            RuleActionKind::Star => {
                (vec![ActionKind::SetFlags { add: Flags::FLAGGED, remove: Flags::default() }], true)
            }
            RuleActionKind::MoveToTrash => (vec![ActionKind::Move { dest: f.trash }], false),
            RuleActionKind::MarkSpam => (vec![ActionKind::Move { dest: f.junk }], false),
            // Local only: nothing goes to the server.
            RuleActionKind::DontNotify => (vec![], false),
        };
        assert_eq!(f.queued(), queued, "{kind:?}");
        assert_eq!(notified, expect_notified, "{kind:?}");
        assert_eq!(f.core.store().is_quiet(issue).unwrap(), kind == RuleActionKind::DontNotify, "{kind:?}");
    }
}

#[test]
fn every_condition_field_is_matched_on_new_mail() {
    for field in RuleField::ALL {
        let mut f = Fixture::new();
        let (test, text) = match field {
            RuleField::From => (RuleTest::Is, "BILLING@shop.example"),
            RuleField::ToOrCc => (RuleTest::Contains, "team@"),
            RuleField::Subject => (RuleTest::Contains, "INVOICE 7"),
            RuleField::Body => (RuleTest::Contains, "please pay"),
            RuleField::AttachmentName => (RuleTest::Contains, ".PDF"),
            RuleField::HasAttachment => (RuleTest::Yes, ""),
        };
        f.rule("Star", vec![when(field, test, text)], vec![RuleAction::Star]);
        let hit = match field {
            RuleField::From | RuleField::Subject | RuleField::AttachmentName | RuleField::HasAttachment => {
                f.deliver(&raw_with_file("hit@x", "Invoice 7", "invoice-7.pdf"), Arrival::New)
            }
            RuleField::ToOrCc | RuleField::Body => f.deliver(
                &raw("hit@x", "Shop <shop@shop.example>", "me@example.com", "Hello", "Please pay soon."),
                Arrival::New,
            ),
        };
        // No Cc, no attachment, nothing the conditions look for.
        let plain = "Message-ID: <miss@x>\r\nFrom: Anna <anna@example.com>\r\nTo: me@example.com\r\n\
                     Subject: Lunch\r\n\r\nPizza?\r\n";
        let miss = f.deliver(plain.as_bytes(), Arrival::New);
        let report = f.core.run_pending_rules(f.account).unwrap();
        assert_eq!(lines(&report), [("Star", 1, 1, None)], "{field:?}");
        assert_eq!(f.flags(f.inbox, hit), Flags::FLAGGED, "{field:?}");
        assert_eq!(f.flags(f.inbox, miss), Flags::default(), "{field:?}");
    }
}

#[test]
fn rules_run_in_order_flags_add_up_and_the_first_move_wins() {
    let mut f = Fixture::new();
    let star = f.rule("Star", from_github(), vec![RuleAction::Star]);
    let trash = f.rule("Trash", from_github(), vec![RuleAction::MoveToTrash, RuleAction::MarkRead]);
    let archive = f.rule(
        "Archive",
        vec![when(RuleField::Subject, RuleTest::Contains, "issue")],
        vec![RuleAction::SkipInbox, RuleAction::AddLabel(Some(f.label)), RuleAction::MarkSpam],
    );
    let issue = f.github(1);
    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!(lines(&report), [("Star", 1, 1, None), ("Trash", 1, 1, None), ("Archive", 1, 1, None)]);
    let overridden: Vec<usize> = report.rules[2].actions.iter().map(|action| action.overridden).collect();
    assert_eq!(overridden, [1, 0, 1], "the later moves are left out, the label is not");
    assert_eq!(f.listed(f.trash), [issue]);
    assert!(f.listed(f.archive).is_empty() && f.listed(f.junk).is_empty());
    assert_eq!(f.listed(f.label), [issue]);
    assert_eq!(f.flags(f.trash, issue), Flags::SEEN.with(Flags::FLAGGED));

    // The other order: now the archive rule's move is the first.
    f.core.reorder_rules(f.account, &[archive, star, trash]).unwrap();
    let issue = f.github(2);
    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!(lines(&report), [("Archive", 1, 1, None), ("Star", 1, 1, None), ("Trash", 1, 1, None)]);
    assert_eq!(f.listed(f.archive), [issue]);
    assert_eq!(
        report.rules[2].actions[0],
        ActionActivity { action: RuleAction::MoveToTrash, applied: 0, overridden: 1 }
    );
}

#[test]
fn a_rule_that_only_repeats_what_is_already_so_matched_but_did_not_act() {
    let f = Fixture::new();
    f.rule("Read", from_github(), vec![RuleAction::MarkRead]);
    let location = Location { mailbox: f.inbox, uid: 50, flags: Flags::SEEN, modseq: None };
    let raw = raw("seen@x", "GitHub <notifications@github.com>", "me@example.com", "Seen elsewhere", "Body");
    f.core.ingest_as(&location, &raw, Arrival::New).unwrap();
    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!(lines(&report), [("Read", 1, 0, None)]);
    assert!(f.queued().is_empty());
}

#[test]
fn only_enabled_rules_of_the_account_run_and_only_on_new_mail() {
    let mut f = Fixture::new();
    let off = f.rule("Off", from_github(), vec![RuleAction::MoveToTrash]);
    f.core.set_rule_enabled(off, false).unwrap();
    let other = f.core.store().add_account("work@example.com", "Work").unwrap();
    f.core.store().upsert_mailbox(other, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    f.core
        .create_rule(&RuleDraft { account: other, ..f.draft("Other account", from_github(), vec![RuleAction::Star]) })
        .unwrap();
    f.rule("On", from_github(), vec![RuleAction::MarkRead]);

    // Mail that was there before the account was added: stored, never processed.
    let old = f.deliver(
        &raw("old@x", "GitHub <notifications@github.com>", "me@example.com", "Old", "Body"),
        Arrival::Existing,
    );
    assert_eq!(f.core.run_pending_rules(f.account).unwrap(), RulesReport::default());
    let new = f.github(1);
    let report = f.core.run_pending_rules(f.account).unwrap();
    assert_eq!((report.checked, lines(&report)), (1, vec![("On", 1, 1, None)]));
    assert_eq!(f.flags(f.inbox, old), Flags::default());
    assert_eq!(f.flags(f.inbox, new), Flags::SEEN);
    assert_eq!(f.core.run_pending_rules(other).unwrap(), RulesReport::default());

    // Without any rule the waiting mail is still taken off the list.
    for rule in f.core.rules(Some(f.account)).unwrap() {
        assert!(f.core.remove_rule(rule.id).unwrap().is_some());
    }
    f.github(2);
    assert_eq!(f.core.run_pending_rules(f.account).unwrap(), RulesReport::default());
    assert!(f.core.store().rules_pending(f.account).unwrap().is_empty());
}

#[test]
fn a_rule_acts_on_the_message_that_matched_not_on_its_conversation() {
    let mut f = Fixture::new();
    let first =
        f.deliver(&raw("t1@x", "Anna <anna@example.com>", "me@example.com", "Plan", "Shall we?"), Arrival::Existing);
    f.rule("Bob", vec![when(RuleField::From, RuleTest::Is, "bob@example.com")], vec![RuleAction::SkipInbox]);
    let reply = "Message-ID: <t2@x>\r\nIn-Reply-To: <t1@x>\r\nReferences: <t1@x>\r\nFrom: Bob <bob@example.com>\r\n\
                 To: me@example.com\r\nSubject: Re: Plan\r\n\r\nYes.\r\n";
    let second = f.deliver(reply.as_bytes(), Arrival::New);
    f.core.run_pending_rules(f.account).unwrap();
    assert_eq!(f.listed(f.inbox), [first]);
    assert_eq!(f.listed(f.archive), [second]);
}

#[test]
fn a_rule_whose_mailbox_is_missing_is_skipped_and_reported() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open(dir.path()).unwrap();
    let account = core.store().add_account("me@example.com", "Me").unwrap();
    let inbox = core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
    // No Trash on this account: the first rule cannot run, and its "star" does not run alone.
    let rule = |name: &str, actions: Vec<RuleAction>| {
        let draft = RuleDraft {
            account,
            name: name.into(),
            enabled: true,
            mode: MatchMode::All,
            conditions: from_github(),
            actions,
        };
        core.create_rule(&draft).unwrap()
    };
    rule("Bin", vec![RuleAction::Star, RuleAction::MoveToTrash]);
    rule("Read", vec![RuleAction::MarkRead]);
    let location = Location { mailbox: inbox, uid: 1, flags: Flags::default(), modseq: None };
    let raw = raw("gh@x", "GitHub <notifications@github.com>", "me@example.com", "Issue", "Body");
    let issue = core.ingest_as(&location, &raw, Arrival::New).unwrap().doc_id;

    let report = core.run_pending_rules(account).unwrap();
    assert_eq!(lines(&report), [("Bin", 1, 0, Some(RuleSkip::MailboxMissing)), ("Read", 1, 1, None)]);
    assert!(report.rules[0].actions.iter().all(|action| action.applied == 0 && action.overridden == 0));
    let listed = core.store().list_mailbox(inbox, 0, 10).unwrap();
    assert_eq!((listed[0].doc_id, listed[0].flags), (issue, Flags::SEEN), "still in the Inbox, read, not starred");
    assert!(core.store().rules_pending(account).unwrap().is_empty(), "not tried again on every sync");
}

#[test]
fn counting_tells_how_many_inbox_conversations_a_draft_would_match() {
    let mut f = Fixture::new();
    f.github(1);
    f.github(2);
    let reply = "Message-ID: <gh3@x>\r\nReferences: <gh1@x>\r\nFrom: GitHub <notifications@github.com>\r\n\
                 To: me@example.com\r\nSubject: Re: [rimu] Issue 1\r\n\r\nA comment mentioning zebras.\r\n";
    f.deliver(reply.as_bytes(), Arrival::Existing);
    f.deliver(
        &raw("a@x", "Anna <anna@example.com>", "me@example.com", "Lunch", "Pizza with zebras?"),
        Arrival::Existing,
    );
    f.deliver(&raw_with_file("inv@x", "Invoice", "invoice.pdf"), Arrival::Existing);
    // Not in the Inbox: never counted.
    let archived = Location { mailbox: f.archive, uid: 1, flags: Flags::default(), modseq: None };
    f.core
        .ingest(&archived, &raw("gh9@x", "GitHub <notifications@github.com>", "me@example.com", "Old", "zebras"))
        .unwrap();

    // The draft needs neither a name nor actions yet.
    let count = |mode: MatchMode, conditions: Vec<RuleCondition>| {
        let draft = RuleDraft { mode, name: String::new(), ..f.draft("", conditions, vec![]) };
        f.core.count_matching_in_inbox(&draft)
    };
    assert_eq!(count(MatchMode::All, from_github()).unwrap(), 2, "three messages in two conversations");
    assert_eq!(count(MatchMode::All, vec![when(RuleField::Body, RuleTest::Contains, "ZEBRAS")]).unwrap(), 2);
    let both =
        vec![when(RuleField::From, RuleTest::Contains, "github"), when(RuleField::Body, RuleTest::Contains, "zebras")];
    assert_eq!(count(MatchMode::All, both.clone()).unwrap(), 1);
    assert_eq!(count(MatchMode::Any, both).unwrap(), 3);
    assert_eq!(count(MatchMode::All, vec![when(RuleField::ToOrCc, RuleTest::Is, "team@example.com")]).unwrap(), 3);
    assert_eq!(count(MatchMode::All, vec![when(RuleField::AttachmentName, RuleTest::Contains, "invoice")]).unwrap(), 1);
    assert_eq!(count(MatchMode::All, vec![when(RuleField::HasAttachment, RuleTest::No, "")]).unwrap(), 3);
    assert_eq!(
        count(MatchMode::All, vec![when(RuleField::Subject, RuleTest::Contains, "nothing like it")]).unwrap(),
        0
    );
    assert!(matches!(count(MatchMode::All, vec![]), Err(RuleError::Invalid(RuleProblem::NoConditions))));
    assert!(matches!(
        count(MatchMode::All, vec![when(RuleField::Subject, RuleTest::Contains, "")]),
        Err(RuleError::Invalid(RuleProblem::NoText(0)))
    ));
    assert!(f.queued().is_empty(), "counting changes nothing");
}

#[test]
fn applying_a_rule_to_the_inbox_runs_it_on_everything_there() {
    let mut f = Fixture::new();
    let old = f.deliver(
        &raw("old@x", "GitHub <notifications@github.com>", "me@example.com", "Old", "Body"),
        Arrival::Existing,
    );
    let new = f.github(1);
    let anna =
        f.deliver(&raw("a@x", "Anna <anna@example.com>", "me@example.com", "Lunch", "Pizza?"), Arrival::Existing);
    let label = f.rule("Label", from_github(), vec![RuleAction::AddLabel(Some(f.label)), RuleAction::SkipInbox]);
    let star = f.rule("Star", from_github(), vec![RuleAction::Star]);
    // Switched off: it does not run on new mail, but can still be applied by hand.
    f.core.set_rule_enabled(label, false).unwrap();
    f.core.set_rule_enabled(star, false).unwrap();

    let report = f.core.apply_rule_to_inbox(label).unwrap();
    assert_eq!((report.checked, lines(&report)), (3, vec![("Label", 2, 2, None)]));
    assert_eq!(f.listed(f.inbox), [anna]);
    assert_eq!(f.listed(f.archive), [old, new]);
    assert_eq!(f.listed(f.label), [old, new]);
    assert_eq!(f.flags(f.archive, new), Flags::default(), "only the one rule ran");

    // Again: nothing is left in the Inbox for it.
    let again = f.core.apply_rule_to_inbox(label).unwrap();
    assert_eq!((again.checked, again.rules.len()), (1, 0));
    assert!(f.core.apply_rule_to_inbox(RuleId(999)).is_err());
    // The mail that was waiting for the rules step left the Inbox: the step has nothing to do.
    assert_eq!(f.core.run_pending_rules(f.account).unwrap(), RulesReport::default());
}
