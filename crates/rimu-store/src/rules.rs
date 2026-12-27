//! Mail rules as they are stored.
//!
//! A rule belongs to one account: when mail reaching its Inbox matches the
//! rule's conditions, its actions are carried out (by `rimu-core`, through
//! the action queue). The store keeps the rules, checks what is saved and
//! hands them back in the order they run.
//!
//! Conditions and actions sit in child tables with their kinds as names, so a
//! later build can add kinds without a new layout. A stored name this build
//! does not know is [`StoreError::Corrupt`]: the rule is never loaded with a
//! piece missing.

use std::collections::HashMap;

use rusqlite::{params, Connection, OptionalExtension, Transaction};

use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::types::{AccountId, MailboxId, MailboxRole};

/// Row id of a rule.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct RuleId(pub i64);

/// How many of a rule's conditions a message has to meet.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum MatchMode {
    /// Every condition.
    All,
    /// At least one.
    Any,
}

impl MatchMode {
    /// Every mode, for iteration in tests and UI lists.
    pub const ALL: [MatchMode; 2] = [MatchMode::All, MatchMode::Any];

    /// The mode's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            MatchMode::All => "all",
            MatchMode::Any => "any",
        }
    }

    /// Parse a stored mode name.
    ///
    /// Input: the database text. Returns the mode, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        MatchMode::ALL
            .into_iter()
            .find(|mode| mode.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("rule match mode {text:?}")))
    }
}

/// The part of a message a condition looks at.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RuleField {
    /// The sender shown in lists: the first `From` address, name and address.
    From,
    /// Every `To` and `Cc` recipient, name and address.
    ToOrCc,
    /// The subject.
    Subject,
    /// The body as plain text.
    Body,
    /// The file names of the attachments (inline images are not attachments).
    AttachmentName,
    /// Whether the message has an attachment at all.
    HasAttachment,
}

impl RuleField {
    /// Every field, for iteration in tests and UI lists.
    pub const ALL: [RuleField; 6] = [
        RuleField::From,
        RuleField::ToOrCc,
        RuleField::Subject,
        RuleField::Body,
        RuleField::AttachmentName,
        RuleField::HasAttachment,
    ];

    /// The field's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            RuleField::From => "from",
            RuleField::ToOrCc => "to_or_cc",
            RuleField::Subject => "subject",
            RuleField::Body => "body",
            RuleField::AttachmentName => "attachment_name",
            RuleField::HasAttachment => "has_attachment",
        }
    }

    /// Parse a stored field name.
    ///
    /// Input: the database text. Returns the field, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        RuleField::ALL
            .into_iter()
            .find(|field| field.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("rule condition field {text:?}")))
    }

    /// The tests this field can be put to, in the order a UI lists them.
    ///
    /// Returns "contains" and "does not contain" for text, with "is" as well
    /// for the address fields, and yes and no for [`RuleField::HasAttachment`].
    pub fn tests(self) -> &'static [RuleTest] {
        match self {
            RuleField::From | RuleField::ToOrCc => &[RuleTest::Contains, RuleTest::DoesNotContain, RuleTest::Is],
            RuleField::Subject | RuleField::Body | RuleField::AttachmentName => {
                &[RuleTest::Contains, RuleTest::DoesNotContain]
            }
            RuleField::HasAttachment => &[RuleTest::Yes, RuleTest::No],
        }
    }
}

/// What a condition asks of its field.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RuleTest {
    /// The text occurs somewhere in the field, whatever the letter case.
    Contains,
    /// The text occurs nowhere in the field.
    DoesNotContain,
    /// The address is exactly the text, whatever the letter case.
    Is,
    /// The field's yes/no fact holds (the message has an attachment).
    Yes,
    /// The field's yes/no fact does not hold.
    No,
}

impl RuleTest {
    /// Every test, for iteration in tests.
    pub const ALL: [RuleTest; 5] =
        [RuleTest::Contains, RuleTest::DoesNotContain, RuleTest::Is, RuleTest::Yes, RuleTest::No];

    /// The test's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            RuleTest::Contains => "contains",
            RuleTest::DoesNotContain => "does_not_contain",
            RuleTest::Is => "is",
            RuleTest::Yes => "yes",
            RuleTest::No => "no",
        }
    }

    /// Parse a stored test name.
    ///
    /// Input: the database text. Returns the test, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        RuleTest::ALL
            .into_iter()
            .find(|test| test.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("rule condition test {text:?}")))
    }

    /// Whether the test compares against a text the user typed.
    ///
    /// Returns false for the yes/no tests, whose condition has no text.
    pub fn takes_text(self) -> bool {
        match self {
            RuleTest::Contains | RuleTest::DoesNotContain | RuleTest::Is => true,
            RuleTest::Yes | RuleTest::No => false,
        }
    }
}

/// One condition of a rule: a field, a test and the text to look for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuleCondition {
    /// What part of the message is looked at.
    pub field: RuleField,
    /// What is asked of it; one of [`RuleField::tests`].
    pub test: RuleTest,
    /// The text to look for, as typed; ignored (and stored empty) for the
    /// yes/no tests.
    pub text: String,
}

/// The kind of a rule action, without its mailbox.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RuleActionKind {
    /// Give the message a label (Gmail) while it stays where it is.
    AddLabel,
    /// Archive the message: move it out of the Inbox to the archive mailbox.
    SkipInbox,
    /// Move the message to a folder.
    MoveTo,
    /// Mark the message as read.
    MarkRead,
    /// Star the message.
    Star,
    /// Move the message to Trash.
    MoveToTrash,
    /// Move the message to the spam mailbox.
    MarkSpam,
    /// Leave the message out of new-mail notifications; nothing goes to the server.
    DontNotify,
}

impl RuleActionKind {
    /// Every kind, for iteration in tests and UI lists.
    pub const ALL: [RuleActionKind; 8] = [
        RuleActionKind::AddLabel,
        RuleActionKind::SkipInbox,
        RuleActionKind::MoveTo,
        RuleActionKind::MarkRead,
        RuleActionKind::Star,
        RuleActionKind::MoveToTrash,
        RuleActionKind::MarkSpam,
        RuleActionKind::DontNotify,
    ];

    /// The kind's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            RuleActionKind::AddLabel => "add_label",
            RuleActionKind::SkipInbox => "skip_inbox",
            RuleActionKind::MoveTo => "move_to",
            RuleActionKind::MarkRead => "mark_read",
            RuleActionKind::Star => "star",
            RuleActionKind::MoveToTrash => "move_to_trash",
            RuleActionKind::MarkSpam => "mark_spam",
            RuleActionKind::DontNotify => "dont_notify",
        }
    }

    /// Parse a stored kind name.
    ///
    /// Input: the database text. Returns the kind, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        RuleActionKind::ALL
            .into_iter()
            .find(|kind| kind.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("rule action kind {text:?}")))
    }

    /// Whether the action names a mailbox of the user's choice.
    pub fn takes_mailbox(self) -> bool {
        match self {
            RuleActionKind::AddLabel | RuleActionKind::MoveTo => true,
            RuleActionKind::SkipInbox
            | RuleActionKind::MarkRead
            | RuleActionKind::Star
            | RuleActionKind::MoveToTrash
            | RuleActionKind::MarkSpam
            | RuleActionKind::DontNotify => false,
        }
    }

    /// Whether the action takes the message out of the Inbox. Only one such
    /// action is carried out per message: the first among the matching rules.
    pub fn is_move(self) -> bool {
        match self {
            RuleActionKind::SkipInbox
            | RuleActionKind::MoveTo
            | RuleActionKind::MoveToTrash
            | RuleActionKind::MarkSpam => true,
            RuleActionKind::AddLabel | RuleActionKind::MarkRead | RuleActionKind::Star | RuleActionKind::DontNotify => {
                false
            }
        }
    }

    /// Build the action of this kind.
    ///
    /// Input: the mailbox for the kinds that take one (ignored by the
    /// others). Returns the action.
    pub fn with_mailbox(self, mailbox: Option<MailboxId>) -> RuleAction {
        match self {
            RuleActionKind::AddLabel => RuleAction::AddLabel(mailbox),
            RuleActionKind::SkipInbox => RuleAction::SkipInbox,
            RuleActionKind::MoveTo => RuleAction::MoveTo(mailbox),
            RuleActionKind::MarkRead => RuleAction::MarkRead,
            RuleActionKind::Star => RuleAction::Star,
            RuleActionKind::MoveToTrash => RuleAction::MoveToTrash,
            RuleActionKind::MarkSpam => RuleAction::MarkSpam,
            RuleActionKind::DontNotify => RuleAction::DontNotify,
        }
    }
}

/// One action of a rule.
///
/// The mailbox of [`RuleAction::AddLabel`] and [`RuleAction::MoveTo`] is
/// `None` only in a rule read back after that mailbox was deleted; such a
/// rule cannot be saved again as it is, and is skipped when rules run.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RuleAction {
    /// Give the message this label (a mailbox of the same account).
    AddLabel(Option<MailboxId>),
    /// Archive the message, as the Archive command does.
    SkipInbox,
    /// Move the message to this mailbox of the same account.
    MoveTo(Option<MailboxId>),
    /// Mark the message as read.
    MarkRead,
    /// Star the message.
    Star,
    /// Move the message to Trash.
    MoveToTrash,
    /// Move the message to the spam mailbox.
    MarkSpam,
    /// Leave the message out of new-mail notifications.
    DontNotify,
}

impl RuleAction {
    /// The action's kind.
    pub fn kind(self) -> RuleActionKind {
        match self {
            RuleAction::AddLabel(_) => RuleActionKind::AddLabel,
            RuleAction::SkipInbox => RuleActionKind::SkipInbox,
            RuleAction::MoveTo(_) => RuleActionKind::MoveTo,
            RuleAction::MarkRead => RuleActionKind::MarkRead,
            RuleAction::Star => RuleActionKind::Star,
            RuleAction::MoveToTrash => RuleActionKind::MoveToTrash,
            RuleAction::MarkSpam => RuleActionKind::MarkSpam,
            RuleAction::DontNotify => RuleActionKind::DontNotify,
        }
    }

    /// The mailbox the user chose for the action.
    ///
    /// Returns `None` for the kinds that take none, and for a label or
    /// folder that no longer exists.
    pub fn mailbox(self) -> Option<MailboxId> {
        match self {
            RuleAction::AddLabel(mailbox) | RuleAction::MoveTo(mailbox) => mailbox,
            RuleAction::SkipInbox
            | RuleAction::MarkRead
            | RuleAction::Star
            | RuleAction::MoveToTrash
            | RuleAction::MarkSpam
            | RuleAction::DontNotify => None,
        }
    }
}

/// A rule as the user edits it: everything but its id and position.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuleDraft {
    /// The account whose Inbox the rule works on.
    pub account: AccountId,
    /// The name shown in the list of rules and in the activity log.
    pub name: String,
    /// Whether the rule runs on new mail.
    pub enabled: bool,
    /// Whether all conditions must match or any one.
    pub mode: MatchMode,
    /// The conditions, at least one.
    pub conditions: Vec<RuleCondition>,
    /// The actions, at least one.
    pub actions: Vec<RuleAction>,
}

/// A stored rule.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rule {
    /// Row id.
    pub id: RuleId,
    /// The account whose Inbox the rule works on.
    pub account: AccountId,
    /// The name shown in the list of rules and in the activity log.
    pub name: String,
    /// Whether the rule runs on new mail.
    pub enabled: bool,
    /// Whether all conditions must match or any one.
    pub mode: MatchMode,
    /// Place among the account's rules: they run in ascending position.
    pub position: i64,
    /// The conditions, in the order they were written.
    pub conditions: Vec<RuleCondition>,
    /// The actions, in the order they were written.
    pub actions: Vec<RuleAction>,
}

/// A rule that was removed, with what bringing it back needs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemovedRule {
    /// The rule as it was stored.
    pub rule: Rule,
    /// The rules of its account that ran before it, in running order.
    pub before: Vec<RuleId>,
}

/// Why a rule cannot be saved as it is. Positions count from zero.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum RuleProblem {
    /// The name is empty.
    #[error("the rule has no name")]
    NoName,
    /// There is no condition.
    #[error("the rule has no conditions")]
    NoConditions,
    /// There is no action.
    #[error("the rule has no actions")]
    NoActions,
    /// The condition at this position needs a text and has none.
    #[error("condition {} has nothing to look for", .0 + 1)]
    NoText(usize),
    /// The condition at this position uses a test its field does not have.
    #[error("condition {} uses a test that its field does not have", .0 + 1)]
    TestNotAllowed(usize),
    /// The action at this position needs a mailbox and has none, or one that
    /// does not exist in the rule's account.
    #[error("action {} has no folder or label of the rule's account", .0 + 1)]
    NoMailbox(usize),
    /// The action at this position labels with or moves to the Inbox itself.
    #[error("action {} points at the Inbox", .0 + 1)]
    TargetIsInbox(usize),
}

/// What can go wrong when a rule is saved or tried out.
#[derive(Debug, thiserror::Error)]
pub enum RuleError {
    /// The rule cannot be saved as it is; nothing was written.
    #[error("{0}")]
    Invalid(#[from] RuleProblem),
    /// The store failed.
    #[error(transparent)]
    Store(#[from] StoreError),
}

impl RuleDraft {
    /// Check the conditions on their own, as far as that needs no database.
    ///
    /// Returns the first problem: no condition at all, a test the field does
    /// not have, or a missing text.
    pub fn check_conditions(&self) -> std::result::Result<(), RuleProblem> {
        if self.conditions.is_empty() {
            return Err(RuleProblem::NoConditions);
        }
        for (at, condition) in self.conditions.iter().enumerate() {
            if !condition.field.tests().contains(&condition.test) {
                return Err(RuleProblem::TestNotAllowed(at));
            }
            if condition.test.takes_text() && condition.text.trim().is_empty() {
                return Err(RuleProblem::NoText(at));
            }
        }
        Ok(())
    }

    /// Check everything that needs no database: the name, the conditions
    /// and that there is an action, each with the mailbox its kind takes.
    ///
    /// Returns the first problem. Whether a named mailbox exists in the
    /// account is checked when the rule is saved.
    pub fn check(&self) -> std::result::Result<(), RuleProblem> {
        self.check_parts()?;
        for (at, action) in self.actions.iter().enumerate() {
            if action.kind().takes_mailbox() && action.mailbox().is_none() {
                return Err(RuleProblem::NoMailbox(at));
            }
        }
        Ok(())
    }

    /// Check what a stored rule always has: a name, conditions that work and an action.
    ///
    /// Returns the first problem.
    fn check_parts(&self) -> std::result::Result<(), RuleProblem> {
        if self.name.trim().is_empty() {
            return Err(RuleProblem::NoName);
        }
        self.check_conditions()?;
        if self.actions.is_empty() {
            return Err(RuleProblem::NoActions);
        }
        Ok(())
    }
}

impl Store {
    /// The stored rules in the order they run.
    ///
    /// Input: an account, or `None` for every account's rules (grouped by
    /// account). Returns them by ascending position, or
    /// [`StoreError::Corrupt`] when a stored rule has a condition or action
    /// this build does not know.
    pub fn rules(&self, account: Option<AccountId>) -> Result<Vec<Rule>> {
        self.read(|conn| load_rules(conn, account, None))
    }

    /// Fetch one rule.
    ///
    /// Input: its id. Returns the rule, [`StoreError::NotFound`], or
    /// [`StoreError::Corrupt`] as for [`Store::rules`].
    pub fn rule(&self, id: RuleId) -> Result<Rule> {
        self.read(|conn| load_rules(conn, None, Some(id)))?.pop().ok_or(StoreError::NotFound("rule"))
    }

    /// Save a new rule; it runs after the account's other rules.
    ///
    /// Input: the rule. Returns its id, [`RuleError::Invalid`] when it
    /// cannot be saved as it is (see [`RuleProblem`]), or
    /// [`StoreError::NotFound`] for an unknown account.
    pub fn create_rule(&self, draft: &RuleDraft) -> std::result::Result<RuleId, RuleError> {
        draft.check()?;
        Ok(self.write(|tx| insert_rule(tx, None, draft))??)
    }

    /// Bring a deleted rule back, with its id and at its place: after the
    /// nearest rule that ran before it and is still there, else first. The
    /// other rules keep the order they have now. All of it or nothing.
    ///
    /// Inputs: the id it had, its content and the rules that ran before it, in
    /// running order. A rule that is there already stays as it is, and one
    /// that had lost its folder comes back without it. Returns the ids of the
    /// account's rules in running order, or the errors of [`Store::create_rule`].
    pub fn restore_rule(
        &self,
        id: RuleId,
        draft: &RuleDraft,
        before: &[RuleId],
    ) -> std::result::Result<Vec<RuleId>, RuleError> {
        draft.check_parts()?;
        let restored = self.write(|tx| {
            let mut order = running_order(tx, draft.account)?;
            if !order.contains(&id) {
                if let Err(problem) = insert_rule(tx, Some(id), draft)? {
                    return Ok(Err(problem));
                }
                let previous = before.iter().rev().find_map(|rule| order.iter().position(|other| other == rule));
                order.insert(previous.map_or(0, |at| at + 1), id);
                write_order(tx, &order)?;
            }
            Ok(Ok(order))
        })?;
        Ok(restored?)
    }

    /// Replace a rule's name, switch, mode, conditions, actions and account.
    /// It keeps its id, and its position unless it changes accounts: then it
    /// runs after the other account's rules. All of it or nothing. Conditions
    /// and actions that are as they were are not written again, so the rule
    /// keeps its revision (migration 0089).
    ///
    /// Inputs: the rule's id and its new content. Returns
    /// [`RuleError::Invalid`] when it cannot be saved as it is, or
    /// [`StoreError::NotFound`] for an unknown rule or account.
    pub fn update_rule(&self, id: RuleId, draft: &RuleDraft) -> std::result::Result<(), RuleError> {
        draft.check()?;
        let updated = self.write(|tx| {
            require_account(tx, draft.account)?;
            if let Err(problem) = check_mailboxes(tx, draft)? {
                return Ok(Err(problem));
            }
            let changed = tx.execute(
                "UPDATE rule SET name = ?2, enabled = ?3, match_mode = ?4, account_id = ?5,
                     position = CASE WHEN account_id = ?5 THEN position
                         ELSE (SELECT coalesce(max(position), 0) + 1 FROM rule WHERE account_id = ?5) END
                 WHERE id = ?1",
                params![id.0, draft.name.trim(), draft.enabled, draft.mode.as_str(), draft.account.0],
            )?;
            if changed == 0 {
                return Err(StoreError::NotFound("rule"));
            }
            // One that cannot be read is replaced: that is how it is mended.
            let stored = load_rules(tx, None, Some(id)).ok().and_then(|mut rules| rules.pop());
            if !stored.is_some_and(|rule| has_parts(&rule, draft)) {
                tx.execute("DELETE FROM rule_condition WHERE rule_id = ?1", [id.0])?;
                tx.execute("DELETE FROM rule_action WHERE rule_id = ?1", [id.0])?;
                write_parts(tx, id, draft)?;
            }
            Ok(Ok(()))
        })?;
        Ok(updated?)
    }

    /// Delete a rule and say what was deleted, for [`Store::restore_rule`].
    ///
    /// Input: its id. Returns the rule as it was stored and where it ran,
    /// `None` when there was none, or [`StoreError::Corrupt`] for one that
    /// cannot be read, which stays.
    pub fn remove_rule(&self, id: RuleId) -> Result<Option<RemovedRule>> {
        self.write(|tx| {
            let Some(rule) = load_rules(tx, None, Some(id))?.pop() else { return Ok(None) };
            let before = running_order(tx, rule.account)?.into_iter().take_while(|other| *other != id).collect();
            tx.execute("DELETE FROM rule WHERE id = ?1", [id.0])?;
            Ok(Some(RemovedRule { rule, before }))
        })
    }

    /// Delete a rule, for tests that do not bring it back.
    ///
    /// Input: its id. Returns true when it existed.
    #[cfg(test)]
    pub(crate) fn delete_rule(&self, id: RuleId) -> Result<bool> {
        self.write(|tx| Ok(tx.execute("DELETE FROM rule WHERE id = ?1", [id.0])? > 0))
    }

    /// Switch a rule on or off.
    ///
    /// Inputs: its id and the new state. Returns [`StoreError::NotFound`]
    /// for an unknown rule.
    pub fn set_rule_enabled(&self, id: RuleId, enabled: bool) -> Result<()> {
        self.write(|tx| {
            if tx.execute("UPDATE rule SET enabled = ?2 WHERE id = ?1", params![id.0, enabled])? == 0 {
                return Err(StoreError::NotFound("rule"));
            }
            Ok(())
        })
    }

    /// Put an account's rules in a new running order.
    ///
    /// Inputs: the account and its rule ids in the wanted order. Rules of
    /// the account that are not named keep their order and follow the named
    /// ones. Returns [`StoreError::NotFound`] when an id is not a rule of
    /// that account; nothing is changed then.
    pub fn reorder_rules(&self, account: AccountId, order: &[RuleId]) -> Result<()> {
        self.write(|tx| {
            let current = running_order(tx, account)?;
            let mut wanted: Vec<RuleId> = Vec::with_capacity(current.len());
            for id in order {
                if !current.contains(id) {
                    return Err(StoreError::NotFound("rule"));
                }
                if !wanted.contains(id) {
                    wanted.push(*id);
                }
            }
            let rest: Vec<RuleId> = current.into_iter().filter(|id| !wanted.contains(id)).collect();
            wanted.extend(rest);
            write_order(tx, &wanted)
        })
    }
}

/// Write a new rule; it runs after the account's other rules.
///
/// Inputs: the transaction, the id it is to have (`None` for a new one) and
/// the checked draft. Returns its id or the problem with a mailbox it names,
/// or [`StoreError::NotFound`] for an unknown account.
fn insert_rule(
    tx: &Transaction<'_>,
    id: Option<RuleId>,
    draft: &RuleDraft,
) -> Result<std::result::Result<RuleId, RuleProblem>> {
    require_account(tx, draft.account)?;
    if let Err(problem) = check_mailboxes(tx, draft)? {
        return Ok(Err(problem));
    }
    tx.execute(
        "INSERT INTO rule (id, account_id, name, enabled, match_mode, position)
         VALUES (?5, ?1, ?2, ?3, ?4, (SELECT coalesce(max(position), 0) + 1 FROM rule WHERE account_id = ?1))",
        params![draft.account.0, draft.name.trim(), draft.enabled, draft.mode.as_str(), id.map(|id| id.0)],
    )?;
    let id = RuleId(tx.last_insert_rowid());
    write_parts(tx, id, draft)?;
    Ok(Ok(id))
}

/// Check that an account exists.
///
/// Inputs: the transaction and the account. Returns [`StoreError::NotFound`] when it does not.
fn require_account(tx: &Transaction<'_>, account: AccountId) -> Result<()> {
    let known: bool =
        tx.query_row("SELECT EXISTS (SELECT 1 FROM account WHERE id = ?1)", [account.0], |row| row.get(0))?;
    if !known {
        return Err(StoreError::NotFound("account"));
    }
    Ok(())
}

/// The ids of an account's rules in running order.
///
/// Inputs: the transaction and the account.
fn running_order(tx: &Transaction<'_>, account: AccountId) -> Result<Vec<RuleId>> {
    let mut stmt = tx.prepare_cached("SELECT id FROM rule WHERE account_id = ?1 ORDER BY position, id")?;
    let order = stmt.query_map([account.0], |row| row.get(0).map(RuleId))?.collect::<rusqlite::Result<_>>()?;
    Ok(order)
}

/// Number an account's rules anew.
///
/// Inputs: the transaction and the ids of all its rules in running order.
/// Returns an error if a statement fails.
fn write_order(tx: &Transaction<'_>, order: &[RuleId]) -> Result<()> {
    let mut stmt = tx.prepare_cached("UPDATE rule SET position = ?2 WHERE id = ?1")?;
    for (at, id) in order.iter().enumerate() {
        stmt.execute(params![id.0, at as i64 + 1])?;
    }
    Ok(())
}

/// Check that every mailbox a draft's actions name can be used.
///
/// Inputs: the transaction and the draft. Returns the first problem: a
/// mailbox that is not in the draft's account, or one that is its Inbox.
fn check_mailboxes(tx: &Transaction<'_>, draft: &RuleDraft) -> Result<std::result::Result<(), RuleProblem>> {
    for (at, action) in draft.actions.iter().enumerate() {
        let Some(mailbox) = action.mailbox() else { continue };
        let found: Option<Option<String>> = tx
            .query_row(
                "SELECT role FROM mailbox WHERE id = ?1 AND account_id = ?2",
                params![mailbox.0, draft.account.0],
                |row| row.get(0),
            )
            .optional()?;
        match found {
            None => return Ok(Err(RuleProblem::NoMailbox(at))),
            Some(role) if role.as_deref() == Some(MailboxRole::Inbox.as_str()) => {
                return Ok(Err(RuleProblem::TargetIsInbox(at)));
            }
            Some(_) => {}
        }
    }
    Ok(Ok(()))
}

/// The text a condition is stored with: none for a test that takes none.
fn stored_text(condition: &RuleCondition) -> &str {
    if condition.test.takes_text() {
        &condition.text
    } else {
        ""
    }
}

/// Whether a stored rule has the conditions and actions of a draft, in order.
fn has_parts(rule: &Rule, draft: &RuleDraft) -> bool {
    let key = |condition: &RuleCondition| (condition.field, condition.test, stored_text(condition).to_string());
    rule.actions == draft.actions && rule.conditions.iter().map(key).eq(draft.conditions.iter().map(key))
}

/// Write a rule's conditions and actions.
///
/// Inputs: the transaction, the rule and the checked draft. The rule must
/// have no condition or action rows yet. Returns an error if an insert fails.
fn write_parts(tx: &Transaction<'_>, id: RuleId, draft: &RuleDraft) -> Result<()> {
    let mut insert =
        tx.prepare_cached("INSERT INTO rule_condition (rule_id, ord, field, test, text) VALUES (?1, ?2, ?3, ?4, ?5)")?;
    for (ord, condition) in draft.conditions.iter().enumerate() {
        let (field, test) = (condition.field.as_str(), condition.test.as_str());
        insert.execute(params![id.0, ord as i64, field, test, stored_text(condition)])?;
    }
    let mut insert =
        tx.prepare_cached("INSERT INTO rule_action (rule_id, ord, kind, mailbox_id) VALUES (?1, ?2, ?3, ?4)")?;
    for (ord, action) in draft.actions.iter().enumerate() {
        insert.execute(params![id.0, ord as i64, action.kind().as_str(), action.mailbox().map(|m| m.0)])?;
    }
    Ok(())
}

/// Read rules with their conditions and actions.
///
/// Inputs: a connection, and optionally the account or the one rule to
/// read. Returns the rules by account and position, or
/// [`StoreError::Corrupt`] for a stored name this build does not know, a
/// test its field does not have, or a rule without conditions or actions.
fn load_rules(conn: &Connection, account: Option<AccountId>, only: Option<RuleId>) -> Result<Vec<Rule>> {
    /// Narrows a query over the alias `r` to the wanted rules.
    const WANTED: &str = "(?1 IS NULL OR r.account_id = ?1) AND (?2 IS NULL OR r.id = ?2)";
    let wanted = (account.map(|a| a.0), only.map(|r| r.0));

    let mut conditions: HashMap<i64, Vec<RuleCondition>> = HashMap::new();
    let sql = format!(
        "SELECT c.rule_id, c.field, c.test, c.text FROM rule_condition c JOIN rule r ON r.id = c.rule_id
         WHERE {WANTED} ORDER BY c.rule_id, c.ord"
    );
    let mut stmt = conn.prepare_cached(&sql)?;
    let rows = stmt
        .query_map(wanted, |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?, row.get::<_, String>(2)?, row.get::<_, String>(3)?))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (rule, field, test, text) in rows {
        let (field, test) = (RuleField::parse(&field)?, RuleTest::parse(&test)?);
        if !field.tests().contains(&test) {
            return Err(StoreError::Corrupt(format!("rule {rule}: test {:?} on {:?}", test.as_str(), field.as_str())));
        }
        conditions.entry(rule).or_default().push(RuleCondition { field, test, text });
    }

    let mut actions: HashMap<i64, Vec<RuleAction>> = HashMap::new();
    let sql = format!(
        "SELECT a.rule_id, a.kind, a.mailbox_id FROM rule_action a JOIN rule r ON r.id = a.rule_id
         WHERE {WANTED} ORDER BY a.rule_id, a.ord"
    );
    let mut stmt = conn.prepare_cached(&sql)?;
    let rows = stmt
        .query_map(wanted, |row| Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?, row.get::<_, Option<i64>>(2)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for (rule, kind, mailbox) in rows {
        actions.entry(rule).or_default().push(RuleActionKind::parse(&kind)?.with_mailbox(mailbox.map(MailboxId)));
    }

    let sql = format!(
        "SELECT r.id, r.account_id, r.name, r.enabled, r.match_mode, r.position FROM rule r
         WHERE {WANTED} ORDER BY r.account_id, r.position, r.id"
    );
    let mut stmt = conn.prepare_cached(&sql)?;
    let rows = stmt
        .query_map(wanted, |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, String>(2)?,
                row.get::<_, bool>(3)?,
                row.get::<_, String>(4)?,
                row.get::<_, i64>(5)?,
            ))
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut rules = Vec::with_capacity(rows.len());
    for (id, account, name, enabled, mode, position) in rows {
        let (conditions, actions) =
            (conditions.remove(&id).unwrap_or_default(), actions.remove(&id).unwrap_or_default());
        if conditions.is_empty() || actions.is_empty() {
            return Err(StoreError::Corrupt(format!("rule {id} has no conditions or no actions")));
        }
        rules.push(Rule {
            id: RuleId(id),
            account: AccountId(account),
            name,
            enabled,
            mode: MatchMode::parse(&mode)?,
            position,
            conditions,
            actions,
        });
    }
    Ok(rules)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A store with one account, its Inbox and a label.
    fn fixture() -> (tempfile::TempDir, Store, AccountId, MailboxId) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        let account = store.add_account("me@example.com", "Me").unwrap();
        store.upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        let label = store.upsert_mailbox(account, "GitHub", None).unwrap();
        (dir, store, account, label)
    }

    /// A valid rule that labels mail from GitHub.
    fn draft(account: AccountId, label: MailboxId) -> RuleDraft {
        RuleDraft {
            account,
            name: "GitHub".into(),
            enabled: true,
            mode: MatchMode::All,
            conditions: vec![RuleCondition {
                field: RuleField::From,
                test: RuleTest::Contains,
                text: "github.com".into(),
            }],
            actions: vec![RuleAction::AddLabel(Some(label))],
        }
    }

    #[test]
    fn every_name_round_trips_and_unknown_names_are_corrupt() {
        for mode in MatchMode::ALL {
            assert_eq!(MatchMode::parse(mode.as_str()).unwrap(), mode);
        }
        for field in RuleField::ALL {
            assert_eq!(RuleField::parse(field.as_str()).unwrap(), field);
            assert!(!field.tests().is_empty(), "{field:?}");
        }
        for test in RuleTest::ALL {
            assert_eq!(RuleTest::parse(test.as_str()).unwrap(), test);
            assert!(RuleField::ALL.iter().any(|field| field.tests().contains(&test)), "{test:?} is used");
        }
        for kind in RuleActionKind::ALL {
            assert_eq!(RuleActionKind::parse(kind.as_str()).unwrap(), kind);
            let action = kind.with_mailbox(Some(MailboxId(3)));
            assert_eq!(action.kind(), kind);
            assert_eq!(action.mailbox().is_some(), kind.takes_mailbox(), "{kind:?}");
        }
        assert!(matches!(MatchMode::parse("most"), Err(StoreError::Corrupt(_))));
        assert!(matches!(RuleField::parse("bcc"), Err(StoreError::Corrupt(_))));
        assert!(matches!(RuleTest::parse("sounds_like"), Err(StoreError::Corrupt(_))));
        assert!(matches!(RuleActionKind::parse("forward"), Err(StoreError::Corrupt(_))));
    }

    #[test]
    fn only_the_address_fields_have_is_and_only_has_attachment_is_yes_or_no() {
        for field in RuleField::ALL {
            let tests = field.tests();
            let expected: &[RuleTest] = match field {
                RuleField::From | RuleField::ToOrCc => &[RuleTest::Contains, RuleTest::DoesNotContain, RuleTest::Is],
                RuleField::Subject | RuleField::Body | RuleField::AttachmentName => {
                    &[RuleTest::Contains, RuleTest::DoesNotContain]
                }
                RuleField::HasAttachment => &[RuleTest::Yes, RuleTest::No],
            };
            assert_eq!(tests, expected, "{field:?}");
        }
    }

    #[test]
    fn a_rule_with_every_field_test_and_action_reads_back_as_saved() {
        let (_dir, store, account, label) = fixture();
        let mut full = draft(account, label);
        full.mode = MatchMode::Any;
        full.conditions = RuleField::ALL
            .into_iter()
            .flat_map(|field| field.tests().iter().map(move |test| (field, *test)))
            .map(|(field, test)| RuleCondition {
                field,
                test,
                text: if test.takes_text() { format!("{} text", field.as_str()) } else { String::new() },
            })
            .collect();
        full.actions = RuleActionKind::ALL.into_iter().map(|kind| kind.with_mailbox(Some(label))).collect();
        let id = store.create_rule(&full).unwrap();
        let stored = store.rule(id).unwrap();
        assert_eq!(
            (stored.account, stored.name.as_str(), stored.enabled, stored.mode),
            (account, "GitHub", true, MatchMode::Any)
        );
        assert_eq!(stored.conditions, full.conditions);
        assert_eq!(stored.actions, full.actions);
        assert_eq!(store.rules(Some(account)).unwrap(), vec![stored.clone()]);
        assert_eq!(store.rules(None).unwrap(), vec![stored]);
    }

    #[test]
    fn new_rules_go_last_and_can_be_reordered_switched_updated_and_deleted() {
        let (_dir, store, account, label) = fixture();
        let other = store.add_account("work@example.com", "Work").unwrap();
        let named = |name: &str| RuleDraft { name: name.into(), ..draft(account, label) };
        let a = store.create_rule(&named("A")).unwrap();
        let b = store.create_rule(&named("B")).unwrap();
        let c = store.create_rule(&named("C")).unwrap();
        let foreign =
            store.create_rule(&RuleDraft { account: other, actions: vec![RuleAction::Star], ..named("Work") }).unwrap();
        let names = |account: Option<AccountId>| -> Vec<String> {
            store.rules(account).unwrap().into_iter().map(|rule| rule.name).collect()
        };
        assert_eq!(names(Some(account)), ["A", "B", "C"]);
        assert_eq!(names(None), ["A", "B", "C", "Work"]);

        store.reorder_rules(account, &[c, a]).unwrap();
        assert_eq!(names(Some(account)), ["C", "A", "B"], "rules left out follow in their old order");
        assert!(matches!(store.reorder_rules(account, &[b, foreign]), Err(StoreError::NotFound(_))));
        assert_eq!(names(Some(account)), ["C", "A", "B"], "a failed reorder changes nothing");
        let d = store.create_rule(&named("D")).unwrap();
        assert_eq!(names(Some(account)), ["C", "A", "B", "D"]);

        store.set_rule_enabled(a, false).unwrap();
        assert!(!store.rule(a).unwrap().enabled);
        assert!(matches!(store.set_rule_enabled(RuleId(999), true), Err(StoreError::NotFound(_))));

        let changed = RuleDraft { actions: vec![RuleAction::MarkRead, RuleAction::SkipInbox], ..named("A2") };
        store.update_rule(a, &changed).unwrap();
        let stored = store.rule(a).unwrap();
        assert_eq!((stored.name.as_str(), stored.enabled, stored.position), ("A2", true, 2), "the position stays");
        assert_eq!(stored.actions, changed.actions);
        assert!(matches!(store.update_rule(RuleId(999), &changed), Err(RuleError::Store(StoreError::NotFound(_)))));

        assert!(store.delete_rule(d).unwrap());
        assert!(!store.delete_rule(d).unwrap());
        assert!(matches!(store.rule(d), Err(StoreError::NotFound(_))));
        store.remove_account(account).unwrap();
        assert_eq!(names(None), ["Work"], "an account's rules go with it");
    }

    /// What bringing a stored rule back takes. Input: the rule. Returns its content.
    fn content(rule: Rule) -> RuleDraft {
        let Rule { id: _, account, name, enabled, mode, position: _, conditions, actions } = rule;
        RuleDraft { account, name, enabled, mode, conditions, actions }
    }

    #[test]
    fn a_rule_changes_accounts_as_one_and_the_same_rule() {
        let (_dir, store, account, label) = fixture();
        let other = store.add_account("work@example.com", "Work").unwrap();
        let elsewhere = store.upsert_mailbox(other, "Lists", None).unwrap();
        let named = |name: &str| RuleDraft { name: name.into(), ..draft(account, label) };
        let [a, b] = ["A", "B"].map(|name| store.create_rule(&named(name)).unwrap());
        let there = RuleDraft { account: other, actions: vec![RuleAction::MoveTo(Some(elsewhere))], ..named("A") };
        let c = store.create_rule(&RuleDraft { name: "C".into(), ..there.clone() }).unwrap();
        let ids = |account| store.rules(Some(account)).unwrap().iter().map(|rule| rule.id).collect::<Vec<_>>();
        let unchanged = |store: &Store| {
            assert_eq!(store.rule(a).unwrap().account, account);
            assert_eq!((ids(account), ids(other)), (vec![a, b], vec![c]));
        };

        // A label of the account it leaves is none of the other one.
        assert!(matches!(
            store.update_rule(a, &RuleDraft { account: other, ..named("A") }),
            Err(RuleError::Invalid(RuleProblem::NoMailbox(_)))
        ));
        unchanged(&store);
        assert!(matches!(
            store.update_rule(a, &RuleDraft { account: AccountId(999), actions: vec![RuleAction::Star], ..named("A") }),
            Err(RuleError::Store(StoreError::NotFound("account")))
        ));
        // Its actions cannot be written: it is still whole where it was.
        let trigger = "CREATE TRIGGER refuse BEFORE INSERT ON rule_action BEGIN SELECT raise(ABORT, 'no'); END;";
        store.write(|tx| Ok(tx.execute_batch(trigger)?)).unwrap();
        assert!(matches!(store.update_rule(a, &there), Err(RuleError::Store(_))));
        unchanged(&store);
        store.write(|tx| Ok(tx.execute_batch("DROP TRIGGER refuse;")?)).unwrap();

        // Saved twice, it is there once.
        for _ in 0..2 {
            store.update_rule(a, &there).unwrap();
            assert_eq!((ids(account), ids(other)), (vec![b], vec![c, a]));
        }
        assert_eq!(store.rule(a).unwrap().actions, there.actions);

        assert!(store.delete_rule(a).unwrap());
        assert!(matches!(store.update_rule(a, &named("A")), Err(RuleError::Store(StoreError::NotFound("rule")))));
        assert_eq!((ids(account), ids(other)), (vec![b], vec![c]));
    }

    #[test]
    fn a_deleted_rule_comes_back_at_its_place_among_the_rules_there_are() {
        let named =
            |account, label, name: &str| RuleDraft { name: name.into(), enabled: false, ..draft(account, label) };
        // The rule deleted, what then happens to the others, and the order with the rule back.
        type Change = fn(&Store, AccountId, &[RuleId]);
        let cases: [(usize, Change, &str); 7] = [
            (0, |_, _, _| {}, "ABC"),
            (1, |_, _, _| {}, "ABC"),
            (2, |_, _, _| {}, "ABC"),
            (0, |store, account, ids| store.reorder_rules(account, &[ids[2], ids[1]]).unwrap(), "ACB"),
            (1, |store, account, ids| store.reorder_rules(account, &[ids[2], ids[0]]).unwrap(), "CAB"),
            (2, |store, _, ids| assert!(store.delete_rule(ids[1]).unwrap()), "AC"),
            (2, |store, _, ids| assert!(ids[..2].iter().all(|id| store.delete_rule(*id).unwrap())), "C"),
        ];
        for (deleted, change, expected) in cases {
            let (_dir, store, account, label) = fixture();
            let ids = ["A", "B", "C"].map(|name| store.create_rule(&named(account, label, name)).unwrap());
            let gone = store.rule(ids[deleted]).unwrap();
            let removed = store.remove_rule(ids[deleted]).unwrap().unwrap();
            assert_eq!((&removed.rule, removed.before.as_slice()), (&gone, &ids[..deleted]));
            assert_eq!(store.remove_rule(ids[deleted]).unwrap(), None);
            change(&store, account, &ids);
            let content = content(removed.rule);
            // The second time it is there already.
            for _ in 0..2 {
                let order = store.restore_rule(ids[deleted], &content, &removed.before).unwrap();
                let rules = store.rules(None).unwrap();
                assert_eq!(rules.iter().map(|rule| rule.name.as_str()).collect::<String>(), expected);
                assert_eq!(rules.iter().map(|rule| rule.id).collect::<Vec<_>>(), order);
            }
            let back = store.rule(ids[deleted]).unwrap();
            assert_eq!(Rule { position: gone.position, ..back }, gone);
        }
    }

    #[test]
    fn a_rule_that_cannot_be_brought_back_leaves_nothing_behind() {
        let (_dir, store, account, label) = fixture();
        let content = draft(account, label);
        let [first, second] = [(); 2].map(|()| store.create_rule(&content).unwrap());
        assert!(store.delete_rule(first).unwrap());
        // The rule can be written, but the others cannot be numbered.
        store
            .write(|tx| {
                Ok(tx.execute_batch(
                    "CREATE TRIGGER refuse BEFORE UPDATE OF position ON rule BEGIN SELECT raise(ABORT, 'no'); END;",
                )?)
            })
            .unwrap();
        assert!(matches!(store.restore_rule(first, &content, &[]), Err(RuleError::Store(_))));
        let there = || store.rules(None).unwrap().iter().map(|rule| rule.id).collect::<Vec<_>>();
        assert_eq!(there(), [second]);
        store.write(|tx| Ok(tx.execute_batch("DROP TRIGGER refuse;")?)).unwrap();
        assert_eq!(store.restore_rule(first, &content, &[]).unwrap(), [first, second]);

        assert!(store.delete_rule(first).unwrap());
        let homeless = RuleDraft { actions: vec![RuleAction::MoveTo(Some(MailboxId(999)))], ..content.clone() };
        assert!(matches!(
            store.restore_rule(first, &homeless, &[]),
            Err(RuleError::Invalid(RuleProblem::NoMailbox(0)))
        ));
        assert_eq!(there(), [second]);
        store.remove_account(account).unwrap();
        assert!(matches!(
            store.restore_rule(first, &content, &[]),
            Err(RuleError::Store(StoreError::NotFound("account")))
        ));
    }

    #[test]
    fn a_rule_that_cannot_work_is_not_saved() {
        let (_dir, store, account, label) = fixture();
        let other = store.add_account("work@example.com", "Work").unwrap();
        let elsewhere = store.upsert_mailbox(other, "Lists", None).unwrap();
        let inbox = store.mailboxes(account).unwrap().into_iter().find(|m| m.role == Some(MailboxRole::Inbox)).unwrap();
        let good = draft(account, label);
        let condition = |field: RuleField, test: RuleTest, text: &str| RuleCondition { field, test, text: text.into() };
        let cases: Vec<(RuleDraft, RuleProblem)> = vec![
            (RuleDraft { name: "  ".into(), ..good.clone() }, RuleProblem::NoName),
            (RuleDraft { conditions: vec![], ..good.clone() }, RuleProblem::NoConditions),
            (RuleDraft { actions: vec![], ..good.clone() }, RuleProblem::NoActions),
            (
                RuleDraft {
                    conditions: vec![
                        good.conditions[0].clone(),
                        condition(RuleField::Subject, RuleTest::Contains, " "),
                    ],
                    ..good.clone()
                },
                RuleProblem::NoText(1),
            ),
            (
                RuleDraft { conditions: vec![condition(RuleField::Subject, RuleTest::Is, "x")], ..good.clone() },
                RuleProblem::TestNotAllowed(0),
            ),
            (
                RuleDraft { conditions: vec![condition(RuleField::From, RuleTest::Yes, "")], ..good.clone() },
                RuleProblem::TestNotAllowed(0),
            ),
            (
                RuleDraft { actions: vec![RuleAction::Star, RuleAction::MoveTo(None)], ..good.clone() },
                RuleProblem::NoMailbox(1),
            ),
            (
                RuleDraft { actions: vec![RuleAction::AddLabel(Some(elsewhere))], ..good.clone() },
                RuleProblem::NoMailbox(0),
            ),
            (
                RuleDraft { actions: vec![RuleAction::AddLabel(Some(MailboxId(999)))], ..good.clone() },
                RuleProblem::NoMailbox(0),
            ),
            (
                RuleDraft { actions: vec![RuleAction::MoveTo(Some(inbox.id))], ..good.clone() },
                RuleProblem::TargetIsInbox(0),
            ),
        ];
        for (bad, problem) in cases {
            match store.create_rule(&bad) {
                Err(RuleError::Invalid(found)) => assert_eq!(found, problem, "{bad:?}"),
                other => panic!("{bad:?} gave {other:?}"),
            }
        }
        assert!(store.rules(None).unwrap().is_empty());
        assert!(matches!(
            store.create_rule(&RuleDraft { account: AccountId(999), actions: vec![RuleAction::Star], ..good.clone() }),
            Err(RuleError::Store(StoreError::NotFound(_)))
        ));
        // A yes/no condition keeps no text, whatever was passed.
        let id = store
            .create_rule(&RuleDraft {
                conditions: vec![condition(RuleField::HasAttachment, RuleTest::Yes, "ignored")],
                ..good
            })
            .unwrap();
        assert_eq!(store.rule(id).unwrap().conditions[0].text, "");
    }

    #[test]
    fn a_stored_kind_this_build_does_not_know_fails_the_load() {
        for breakage in [
            "UPDATE rule_action SET kind = 'forward_to'",
            "UPDATE rule_condition SET field = 'list_id'",
            "UPDATE rule_condition SET test = 'matches_regex'",
            "UPDATE rule_condition SET test = 'yes'",
            "UPDATE rule SET match_mode = 'most'",
            "DELETE FROM rule_action",
            "DELETE FROM rule_condition",
        ] {
            let (_dir, store, account, label) = fixture();
            let id = store.create_rule(&draft(account, label)).unwrap();
            store.write(|tx| Ok(tx.execute(breakage, [])?)).unwrap();
            assert!(matches!(store.rules(None), Err(StoreError::Corrupt(_))), "{breakage}");
            assert!(matches!(store.rules(Some(account)), Err(StoreError::Corrupt(_))), "{breakage}");
            assert!(matches!(store.rule(id), Err(StoreError::Corrupt(_))), "{breakage}");
        }
    }

    #[test]
    fn a_deleted_mailbox_leaves_the_action_without_one() {
        let (_dir, store, account, label) = fixture();
        let id = store.create_rule(&draft(account, label)).unwrap();
        store.write(|tx| Ok(tx.execute("DELETE FROM mailbox WHERE id = ?1", [label.0])?)).unwrap();
        let stored = store.rule(id).unwrap();
        assert_eq!(stored.actions, vec![RuleAction::AddLabel(None)], "the rule stays and says what it lost");
        let again = content(stored.clone());
        assert!(matches!(store.update_rule(id, &again), Err(RuleError::Invalid(RuleProblem::NoMailbox(0)))));
        assert!(store.remove_rule(id).unwrap().is_some());
        assert_eq!(store.restore_rule(id, &again, &[]).unwrap(), [id]);
        assert_eq!(store.rule(id).unwrap(), stored, "it comes back as it was");
    }
}
