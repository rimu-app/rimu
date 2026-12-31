//! Mail rules: "when new mail in the Inbox matches these conditions, do
//! these actions".
//!
//! The rules themselves are kept by the store (`rimu_store::Rule`). This
//! module runs them: on the messages sync marked as new in the Inbox
//! ([`Core::run_pending_rules`], after mail from blocked senders is moved
//! to Junk by `blocked`), or one rule on everything in the Inbox at
//! the user's request ([`Core::apply_rule_to_inbox`]), and it counts what a
//! rule being edited would match ([`Core::count_matching_in_inbox`]).
//! `matcher` decides what matches, `apply` carries the actions out through
//! the action queue and `report` says what was done.

mod apply;
mod blocked;
mod matcher;
mod report;

use std::collections::{HashMap, HashSet};

use rimu_mime::{no_extract, parse_message};
use rimu_model::{Address, DocId};
use rimu_store::{
    AccountId, InboxMessage, MatchMode, MessageFile, RemovedRule, Rule, RuleCondition, RuleDraft, RuleError, RuleField,
    RuleId,
};

pub use report::{ActionActivity, RuleActivity, RuleSkip, RulesReport};

use crate::actions::unix_now;
use crate::error::Result;
use crate::rules::apply::{carry_out, resolve, Step};
use crate::rules::blocked::screen_blocked;
use crate::rules::matcher::{matches, verdict_from_rows, MessageFacts};
use crate::rules::report::Tally;
use crate::Core;

/// Whether the rules step is told when it is done with a message.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Finish {
    /// The messages were waiting for the rules: each stops waiting as soon
    /// as it has been handled.
    Pending,
    /// The run was asked for by the user: nothing was waiting.
    Nothing,
}

/// One message's facts, read from the raw file only when a condition asks.
struct LazyFacts<'a> {
    /// The core to read the raw message from.
    core: &'a Core,
    /// The message.
    doc_id: DocId,
    /// What is known so far.
    facts: MessageFacts,
    /// Whether the raw message has been read into `facts`.
    parsed: bool,
    /// Whether the row does not know the subject and the attachments, so that
    /// only the sender can be asked about.
    is_unknown: bool,
}

impl<'a> LazyFacts<'a> {
    /// Start from what the store's rows hold.
    ///
    /// Inputs: the core, the Inbox row and the attachment names of the
    /// Inbox's messages (empty when no condition asks for them). Returns the
    /// facts without recipients and body.
    fn from_row(core: &'a Core, row: &InboxMessage, names: &HashMap<DocId, Vec<String>>) -> Self {
        let from = (row.from_name.is_some() || row.from_email.is_some())
            .then(|| Address { name: row.from_name.clone(), email: row.from_email.clone() });
        let facts = MessageFacts {
            from,
            subject: row.subject.clone(),
            has_attachment: row.has_attachments,
            attachment_names: names.get(&row.doc_id).cloned().unwrap_or_default(),
            recipients: Vec::new(),
            body: String::new(),
        };
        Self { core, doc_id: row.doc_id, facts, parsed: false, is_unknown: row.is_unknown }
    }

    /// Whether the message meets a rule's conditions.
    ///
    /// Inputs: the mode and the conditions. The rows are asked first; the
    /// raw message is read and parsed (once per message) only when they do
    /// not settle it. Stored bytes that do not parse leave the recipients
    /// and the body empty. Returns the answer, or `None` when it takes the
    /// raw message and its file is missing or damaged (or was purged), or when
    /// it takes what the row does not know for that reason.
    fn meets(&mut self, mode: MatchMode, conditions: &[RuleCondition]) -> Result<Option<bool>> {
        if !self.parsed {
            if let Some(verdict) = verdict_from_rows(mode, conditions, &self.facts, self.is_unknown) {
                return Ok(Some(verdict));
            }
            // Its file was bad a moment ago: the row is brought up to it before the next run.
            if self.is_unknown {
                return Ok(None);
            }
            let raw = match self.core.store().message_file(self.doc_id)? {
                MessageFile::Read(raw) => raw,
                MessageFile::Purged | MessageFile::Unreadable => return Ok(None),
            };
            if let Some(message) = parse_message(&raw, &no_extract) {
                self.facts.recipients = message.to.into_iter().chain(message.cc).collect();
                self.facts.body = message.body_text;
            }
            self.parsed = true;
        }
        Ok(Some(matches(mode, conditions, &self.facts)))
    }
}

impl Core {
    /// The stored rules in the order they run.
    ///
    /// Input: an account, or `None` for all rules grouped by account.
    /// Returns them by position, or an error when a stored rule has a
    /// condition or action this build does not know (it is never returned
    /// with a piece missing).
    pub fn rules(&self, account: Option<AccountId>) -> Result<Vec<Rule>> {
        Ok(self.store().rules(account)?)
    }

    /// Save a new rule; it runs after the account's other rules.
    ///
    /// Input: the rule. Returns its id, or [`RuleError::Invalid`] with the
    /// reason when it cannot be saved as it is.
    pub fn create_rule(&self, draft: &RuleDraft) -> std::result::Result<RuleId, RuleError> {
        self.store().create_rule(draft)
    }

    /// Bring a deleted rule back, with its id and at its place among the
    /// account's rules, all of it or nothing.
    ///
    /// Inputs: the id it had, its content and the rules that ran before it, in
    /// running order. A rule that is there already stays as it is. Returns the
    /// ids of the account's rules in running order, or the errors of
    /// [`Core::create_rule`].
    pub fn restore_rule(
        &self,
        id: RuleId,
        draft: &RuleDraft,
        before: &[RuleId],
    ) -> std::result::Result<Vec<RuleId>, RuleError> {
        self.store().restore_rule(id, draft, before)
    }

    /// Replace a rule's content and account. It keeps its place, or runs
    /// after the other account's rules when it changes accounts.
    ///
    /// Inputs: the rule's id and the new content. Returns
    /// [`RuleError::Invalid`] with the reason when it cannot be saved as it
    /// is, or a not-found error for an unknown rule or account.
    pub fn update_rule(&self, id: RuleId, draft: &RuleDraft) -> std::result::Result<(), RuleError> {
        self.store().update_rule(id, draft)
    }

    /// Delete a rule and say what was deleted, for [`Core::restore_rule`].
    ///
    /// Input: its id. Returns the rule as it was stored and where it ran, or
    /// `None` when there was none.
    pub fn remove_rule(&self, id: RuleId) -> Result<Option<RemovedRule>> {
        Ok(self.store().remove_rule(id)?)
    }

    /// Switch a rule on or off.
    ///
    /// Inputs: its id and the new state. Returns a not-found error for an
    /// unknown rule.
    pub fn set_rule_enabled(&self, id: RuleId, enabled: bool) -> Result<()> {
        Ok(self.store().set_rule_enabled(id, enabled)?)
    }

    /// Put an account's rules in a new running order.
    ///
    /// Inputs: the account and its rule ids in the wanted order; rules left
    /// out follow in their old order. Returns a not-found error when an id
    /// is not a rule of that account.
    pub fn reorder_rules(&self, account: AccountId, order: &[RuleId]) -> Result<()> {
        Ok(self.store().reorder_rules(account, order)?)
    }

    /// How many conversations in the account's Inbox a rule would match.
    ///
    /// Input: the rule as it is being edited; only its account, mode and
    /// conditions are looked at, so it need not have a name or actions yet.
    /// A conversation counts when at least one of its messages in the Inbox
    /// matches. Conditions on the recipients or the body read each message's
    /// raw file unless its other conditions already decide, which takes
    /// time in a large Inbox; call this off the main thread. A message whose
    /// file they need and which cannot be read is not counted. Returns the
    /// count, or [`RuleError::Invalid`] when the conditions are incomplete.
    pub fn count_matching_in_inbox(&self, draft: &RuleDraft) -> std::result::Result<usize, RuleError> {
        draft.check_conditions()?;
        let messages = self.inbox_rows(|| self.store().inbox_messages(draft.account))?;
        let names = self.attachment_names_for(draft.account, &[&draft.conditions])?;
        let mut threads = HashSet::new();
        for message in &messages {
            if threads.contains(&message.thread) {
                continue;
            }
            let mut facts = LazyFacts::from_row(self, message, &names);
            let hit = facts.meets(draft.mode, &draft.conditions).map_err(store_error)?;
            if hit == Some(true) {
                threads.insert(message.thread);
            }
        }
        Ok(threads.len())
    }

    /// Run one rule on every message now in its account's Inbox.
    ///
    /// Input: the rule's id; the rule runs whether or not it is switched on.
    /// Its actions are applied locally at once and queued for the server
    /// with no undo delay. Returns what it did, or a not-found error for an
    /// unknown rule.
    pub fn apply_rule_to_inbox(&self, id: RuleId) -> Result<RulesReport> {
        let rule = self.store().rule(id)?;
        let messages = self.inbox_rows(|| self.store().inbox_messages(rule.account))?;
        self.run_rules(rule.account, std::slice::from_ref(&rule), &messages, Finish::Nothing)
    }

    /// Run the account's rules on the mail that is waiting for them: the
    /// messages sync stored as new in the Inbox since the last run.
    ///
    /// Input: the account. Mail from a blocked sender is handled first: it
    /// is marked "don't notify" and moved to Junk, and the rules leave it
    /// out (without a Junk mailbox it stays in the Inbox, quiet, and the
    /// rules still run on it). Then every enabled rule that matches a
    /// message runs, in position order: flags, labels and "don't notify"
    /// add up, and of the moves the first wins. Each message stops waiting
    /// once handled, so a run that is interrupted continues with the rest
    /// next time and no message is handled twice. A rule that needs a
    /// mailbox which is not there is skipped and reported. Returns what was
    /// done; the empty report when nothing was waiting, or only the count
    /// of blocked mail when the account has no enabled rule.
    ///
    /// Mail that is no longer in the Inbox stops waiting: call this after a
    /// sync that read the Inbox to the end, and
    /// [`Core::run_pending_rules_so_far`] after one that did not.
    pub fn run_pending_rules(&self, account: AccountId) -> Result<RulesReport> {
        self.store().drop_rules_pending_outside_inbox(account)?;
        self.run_pending_rules_so_far(account)
    }

    /// [`Core::run_pending_rules`] when mail that is not in the Inbox here may
    /// be there on the server: it goes on waiting.
    ///
    /// Input: the account. Returns as [`Core::run_pending_rules`].
    pub fn run_pending_rules_so_far(&self, account: AccountId) -> Result<RulesReport> {
        let pending = self.inbox_rows(|| self.store().rules_pending(account))?;
        if pending.is_empty() {
            return Ok(RulesReport::default());
        }
        let mailboxes = self.store().mailboxes(account)?;
        let screened = screen_blocked(self.store(), pending, &mailboxes, unix_now())?;
        let blocked = RulesReport { blocked: screened.moved, ..RulesReport::default() };
        let pending = screened.rest;
        if pending.is_empty() {
            return Ok(blocked);
        }
        let rules: Vec<Rule> = self.store().rules(Some(account))?.into_iter().filter(|rule| rule.enabled).collect();
        if rules.is_empty() {
            // Nothing to try: the mail just stops waiting.
            let ids: Vec<DocId> = pending.iter().map(|message| message.doc_id).collect();
            self.store().finish_rules(&ids)?;
            return Ok(blocked);
        }
        let mut report = self.run_rules(account, &rules, &pending, Finish::Pending)?;
        report.absorb(blocked);
        Ok(report)
    }

    /// Try rules on messages and carry out the ones that match.
    ///
    /// Inputs: the account, its rules to run in order, the Inbox messages
    /// to try them on and whether those were waiting for the rules. A
    /// message a rule must read and whose file is missing or damaged is
    /// passed over, and goes on waiting: the rules run on it once it was
    /// downloaded again. Returns what was done.
    fn run_rules(
        &self,
        account: AccountId,
        rules: &[Rule],
        messages: &[InboxMessage],
        finish: Finish,
    ) -> Result<RulesReport> {
        let mailboxes = self.store().mailboxes(account)?;
        let resolved: Vec<Option<Vec<Step>>> = rules.iter().map(|rule| resolve(rule, &mailboxes)).collect();
        let skips: Vec<(&Rule, Option<RuleSkip>)> = rules
            .iter()
            .zip(&resolved)
            .map(|(rule, steps)| (rule, steps.is_none().then_some(RuleSkip::MailboxMissing)))
            .collect();
        let mut tally = Tally::new(&skips);
        let conditions: Vec<&[RuleCondition]> = rules.iter().map(|rule| rule.conditions.as_slice()).collect();
        let names = self.attachment_names_for(account, &conditions).map_err(crate::CoreError::Store)?;
        let now = unix_now();
        'messages: for message in messages {
            let mut facts = LazyFacts::from_row(self, message, &names);
            let mut hits: Vec<usize> = Vec::new();
            for (at, rule) in rules.iter().enumerate() {
                match facts.meets(rule.mode, &rule.conditions)? {
                    Some(true) => hits.push(at),
                    Some(false) => {}
                    None => continue 'messages,
                }
            }
            tally.checked();
            let mut matched: Vec<(usize, &[Step])> = Vec::new();
            for at in hits {
                tally.matched(at);
                if let Some(steps) = &resolved[at] {
                    matched.push((at, steps.as_slice()));
                }
            }
            carry_out(self.store(), message.mailbox, message.doc_id, &matched, now, &mut tally)?;
            match finish {
                Finish::Pending => self.store().finish_rules(&[message.doc_id])?,
                Finish::Nothing => {}
            }
        }
        let report = tally.finish();
        for rule in &report.rules {
            tracing::debug!(rule = rule.rule.0, matched = rule.matched, acted = rule.acted, skipped = ?rule.skipped, "rule ran");
        }
        Ok(report)
    }

    /// The attachment names of the Inbox's messages, if any condition asks.
    ///
    /// Inputs: the account and the conditions of every rule about to be
    /// tried. Returns the names by message, or an empty map (without
    /// reading anything) when no condition is about attachment names.
    fn attachment_names_for(
        &self,
        account: AccountId,
        conditions: &[&[RuleCondition]],
    ) -> rimu_store::Result<HashMap<DocId, Vec<String>>> {
        let asked = conditions.iter().flat_map(|rule| rule.iter()).any(|condition| match condition.field {
            RuleField::AttachmentName => true,
            RuleField::From | RuleField::ToOrCc | RuleField::Subject | RuleField::Body | RuleField::HasAttachment => {
                false
            }
        });
        if asked {
            self.store().inbox_attachment_names(account)
        } else {
            Ok(HashMap::new())
        }
    }
}

/// Turn a core error from reading a stored message into the store error it
/// wraps, for the functions that report [`RuleError`].
///
/// Input: the error; matching only reads the store, so it is always a store
/// error. Returns it as a [`RuleError`]; any other kind is reported as a
/// corrupt store, with its text.
fn store_error(e: crate::CoreError) -> RuleError {
    match e {
        crate::CoreError::Store(store) => RuleError::Store(store),
        other @ (crate::CoreError::Search(_)
        | crate::CoreError::NoSuchRole(_)
        | crate::CoreError::DifferentAccounts
        | crate::CoreError::NoRecipients
        | crate::CoreError::NotAMessage
        | crate::CoreError::AlreadySending
        | crate::CoreError::NoUnsubscribe
        | crate::CoreError::NotInInbox
        | crate::CoreError::InviteNotAnswerable
        | crate::CoreError::SigningUnavailable(_)
        | crate::CoreError::SenderChanged
        | crate::CoreError::CannotEncrypt(_)
        | crate::CoreError::Folder(_)
        | crate::CoreError::Unsubscribe(_)) => RuleError::Store(rimu_store::StoreError::Corrupt(other.to_string())),
    }
}
