//! Mail rules across the bridge.
//!
//! The app lists, saves, switches and deletes rules, counts what a rule
//! being edited would match and applies one to the Inbox; it also receives
//! what the rules did during a sync ([`RuleRun`], in
//! [`crate::SyncSummary::rules`] and [`crate::CoreEvent::RulesRan`]). The
//! rules themselves and how they run are described under "Rules" in
//! `docs/architecture.md`.

use rimu_core::{Core, RuleActivity, RuleSkip, RulesReport};
use rimu_store::{AccountId, Mailbox, MailboxId, MailboxRole, RuleId};

use crate::{Result, Rimu, RimuError};

/// How many of a rule's conditions a message has to meet.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RuleMatchMode {
    /// Every condition.
    All,
    /// At least one.
    Any,
}

impl From<rimu_store::MatchMode> for RuleMatchMode {
    /// Convert the store's mode.
    fn from(mode: rimu_store::MatchMode) -> Self {
        match mode {
            rimu_store::MatchMode::All => RuleMatchMode::All,
            rimu_store::MatchMode::Any => RuleMatchMode::Any,
        }
    }
}

impl From<RuleMatchMode> for rimu_store::MatchMode {
    /// Convert to the store's mode.
    fn from(mode: RuleMatchMode) -> Self {
        match mode {
            RuleMatchMode::All => rimu_store::MatchMode::All,
            RuleMatchMode::Any => rimu_store::MatchMode::Any,
        }
    }
}

/// The part of a message a condition looks at.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RuleField {
    /// The sender shown in lists, name and address.
    From,
    /// Every `To` and `Cc` recipient, name and address.
    ToOrCc,
    /// The subject.
    Subject,
    /// The body as plain text.
    Body,
    /// The file names of the attachments.
    AttachmentName,
    /// Whether the message has an attachment at all.
    HasAttachment,
}

impl From<rimu_store::RuleField> for RuleField {
    /// Convert the store's field.
    fn from(field: rimu_store::RuleField) -> Self {
        match field {
            rimu_store::RuleField::From => RuleField::From,
            rimu_store::RuleField::ToOrCc => RuleField::ToOrCc,
            rimu_store::RuleField::Subject => RuleField::Subject,
            rimu_store::RuleField::Body => RuleField::Body,
            rimu_store::RuleField::AttachmentName => RuleField::AttachmentName,
            rimu_store::RuleField::HasAttachment => RuleField::HasAttachment,
        }
    }
}

impl From<RuleField> for rimu_store::RuleField {
    /// Convert to the store's field.
    fn from(field: RuleField) -> Self {
        match field {
            RuleField::From => rimu_store::RuleField::From,
            RuleField::ToOrCc => rimu_store::RuleField::ToOrCc,
            RuleField::Subject => rimu_store::RuleField::Subject,
            RuleField::Body => rimu_store::RuleField::Body,
            RuleField::AttachmentName => rimu_store::RuleField::AttachmentName,
            RuleField::HasAttachment => rimu_store::RuleField::HasAttachment,
        }
    }
}

/// What a condition asks of its field.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RuleTest {
    /// The text occurs somewhere in the field, whatever the letter case.
    Contains,
    /// The text occurs nowhere in the field.
    DoesNotContain,
    /// The address is exactly the text, whatever the letter case.
    Is,
    /// The message has an attachment.
    Yes,
    /// The message has no attachment.
    No,
}

impl From<rimu_store::RuleTest> for RuleTest {
    /// Convert the store's test.
    fn from(test: rimu_store::RuleTest) -> Self {
        match test {
            rimu_store::RuleTest::Contains => RuleTest::Contains,
            rimu_store::RuleTest::DoesNotContain => RuleTest::DoesNotContain,
            rimu_store::RuleTest::Is => RuleTest::Is,
            rimu_store::RuleTest::Yes => RuleTest::Yes,
            rimu_store::RuleTest::No => RuleTest::No,
        }
    }
}

impl From<RuleTest> for rimu_store::RuleTest {
    /// Convert to the store's test.
    fn from(test: RuleTest) -> Self {
        match test {
            RuleTest::Contains => rimu_store::RuleTest::Contains,
            RuleTest::DoesNotContain => rimu_store::RuleTest::DoesNotContain,
            RuleTest::Is => rimu_store::RuleTest::Is,
            RuleTest::Yes => rimu_store::RuleTest::Yes,
            RuleTest::No => rimu_store::RuleTest::No,
        }
    }
}

/// The tests a field can be put to, in the order a menu lists them.
///
/// Input: the field. Returns "contains" and "does not contain" for text,
/// with "is" as well for the two address fields, and yes and no for
/// [`RuleField::HasAttachment`] (the store's `RuleField::tests`).
#[uniffi::export]
pub fn rule_field_tests(field: RuleField) -> Vec<RuleTest> {
    rimu_store::RuleField::from(field).tests().iter().map(|test| RuleTest::from(*test)).collect()
}

/// One condition of a rule.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RuleConditionInfo {
    /// What part of the message is looked at.
    pub field: RuleField,
    /// What is asked of it; one of [`rule_field_tests`] for the field.
    pub test: RuleTest,
    /// The text to look for, as typed; empty for the yes/no tests.
    pub text: String,
}

impl From<rimu_store::RuleCondition> for RuleConditionInfo {
    /// Convert the store's condition.
    fn from(condition: rimu_store::RuleCondition) -> Self {
        Self { field: condition.field.into(), test: condition.test.into(), text: condition.text }
    }
}

impl From<RuleConditionInfo> for rimu_store::RuleCondition {
    /// Convert to the store's condition.
    fn from(condition: RuleConditionInfo) -> Self {
        Self { field: condition.field.into(), test: condition.test.into(), text: condition.text }
    }
}

/// What a rule action does, without its mailbox.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RuleActionKind {
    /// Give the message a label (Gmail).
    AddLabel,
    /// Archive the message.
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
    /// Leave the message out of new-mail notifications.
    DontNotify,
}

impl From<rimu_store::RuleActionKind> for RuleActionKind {
    /// Convert the store's kind.
    fn from(kind: rimu_store::RuleActionKind) -> Self {
        match kind {
            rimu_store::RuleActionKind::AddLabel => RuleActionKind::AddLabel,
            rimu_store::RuleActionKind::SkipInbox => RuleActionKind::SkipInbox,
            rimu_store::RuleActionKind::MoveTo => RuleActionKind::MoveTo,
            rimu_store::RuleActionKind::MarkRead => RuleActionKind::MarkRead,
            rimu_store::RuleActionKind::Star => RuleActionKind::Star,
            rimu_store::RuleActionKind::MoveToTrash => RuleActionKind::MoveToTrash,
            rimu_store::RuleActionKind::MarkSpam => RuleActionKind::MarkSpam,
            rimu_store::RuleActionKind::DontNotify => RuleActionKind::DontNotify,
        }
    }
}

impl From<RuleActionKind> for rimu_store::RuleActionKind {
    /// Convert to the store's kind.
    fn from(kind: RuleActionKind) -> Self {
        match kind {
            RuleActionKind::AddLabel => rimu_store::RuleActionKind::AddLabel,
            RuleActionKind::SkipInbox => rimu_store::RuleActionKind::SkipInbox,
            RuleActionKind::MoveTo => rimu_store::RuleActionKind::MoveTo,
            RuleActionKind::MarkRead => rimu_store::RuleActionKind::MarkRead,
            RuleActionKind::Star => rimu_store::RuleActionKind::Star,
            RuleActionKind::MoveToTrash => rimu_store::RuleActionKind::MoveToTrash,
            RuleActionKind::MarkSpam => rimu_store::RuleActionKind::MarkSpam,
            RuleActionKind::DontNotify => rimu_store::RuleActionKind::DontNotify,
        }
    }
}

/// One action of a rule.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct RuleActionInfo {
    /// What it does.
    pub kind: RuleActionKind,
    /// The label of [`RuleActionKind::AddLabel`] or the folder of
    /// [`RuleActionKind::MoveTo`]; `None` for the other kinds, and in a
    /// stored rule whose label or folder was deleted.
    pub mailbox_id: Option<i64>,
}

impl From<rimu_store::RuleAction> for RuleActionInfo {
    /// Convert the store's action.
    fn from(action: rimu_store::RuleAction) -> Self {
        Self { kind: action.kind().into(), mailbox_id: action.mailbox().map(|mailbox| mailbox.0) }
    }
}

impl From<RuleActionInfo> for rimu_store::RuleAction {
    /// Convert to the store's action; a mailbox given to a kind that takes none is dropped.
    fn from(action: RuleActionInfo) -> Self {
        rimu_store::RuleActionKind::from(action.kind).with_mailbox(action.mailbox_id.map(MailboxId))
    }
}

/// A rule as the user edits it: everything but its id and position.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RuleDraftInfo {
    /// The account whose Inbox the rule works on.
    pub account_id: i64,
    /// The name shown in the list of rules and in the activity log.
    pub name: String,
    /// Whether the rule runs on new mail.
    pub enabled: bool,
    /// Whether all conditions must match or any one.
    pub mode: RuleMatchMode,
    /// The conditions, at least one.
    pub conditions: Vec<RuleConditionInfo>,
    /// The actions, at least one.
    pub actions: Vec<RuleActionInfo>,
}

impl From<RuleDraftInfo> for rimu_store::RuleDraft {
    /// Convert to the store's draft.
    fn from(draft: RuleDraftInfo) -> Self {
        Self {
            account: AccountId(draft.account_id),
            name: draft.name,
            enabled: draft.enabled,
            mode: draft.mode.into(),
            conditions: draft.conditions.into_iter().map(Into::into).collect(),
            actions: draft.actions.into_iter().map(Into::into).collect(),
        }
    }
}

/// A stored rule.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RuleInfo {
    /// Rule id.
    pub id: i64,
    /// The account whose Inbox the rule works on.
    pub account_id: i64,
    /// The name shown in the list of rules and in the activity log.
    pub name: String,
    /// Whether the rule runs on new mail.
    pub enabled: bool,
    /// Whether all conditions must match or any one.
    pub mode: RuleMatchMode,
    /// Place among the account's rules: they run in ascending position.
    pub position: i64,
    /// The conditions, in the order they were written.
    pub conditions: Vec<RuleConditionInfo>,
    /// The actions, in the order they were written.
    pub actions: Vec<RuleActionInfo>,
}

impl From<rimu_store::Rule> for RuleInfo {
    /// Convert the store's rule.
    fn from(rule: rimu_store::Rule) -> Self {
        Self {
            id: rule.id.0,
            account_id: rule.account.0,
            name: rule.name,
            enabled: rule.enabled,
            mode: rule.mode.into(),
            position: rule.position,
            conditions: rule.conditions.into_iter().map(Into::into).collect(),
            actions: rule.actions.into_iter().map(Into::into).collect(),
        }
    }
}

/// A rule that was removed, with what bringing it back needs.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RemovedRule {
    /// The rule as it was stored.
    pub rule: RuleInfo,
    /// The ids of the rules of its account that ran before it, in running order.
    pub before: Vec<i64>,
}

impl From<rimu_store::RemovedRule> for RemovedRule {
    /// Convert the store's removed rule.
    fn from(removed: rimu_store::RemovedRule) -> Self {
        Self { rule: removed.rule.into(), before: removed.before.into_iter().map(|id| id.0).collect() }
    }
}

/// Why a rule cannot be saved as it is. Indexes count from zero.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum RuleProblem {
    /// The name is empty.
    NoName,
    /// There is no condition.
    NoConditions,
    /// There is no action.
    NoActions,
    /// A condition needs a text and has none.
    NoText {
        /// The condition's place in the rule.
        index: u32,
    },
    /// A condition uses a test its field does not have.
    TestNotAllowed {
        /// The condition's place in the rule.
        index: u32,
    },
    /// An action needs a label or folder and has none, or one that is not in the rule's account.
    NoMailbox {
        /// The action's place in the rule.
        index: u32,
    },
    /// An action labels with or moves to the Inbox itself.
    TargetIsInbox {
        /// The action's place in the rule.
        index: u32,
    },
}

impl From<rimu_store::RuleProblem> for RuleProblem {
    /// Convert the store's problem.
    fn from(problem: rimu_store::RuleProblem) -> Self {
        match problem {
            rimu_store::RuleProblem::NoName => RuleProblem::NoName,
            rimu_store::RuleProblem::NoConditions => RuleProblem::NoConditions,
            rimu_store::RuleProblem::NoActions => RuleProblem::NoActions,
            rimu_store::RuleProblem::NoText(at) => RuleProblem::NoText { index: at as u32 },
            rimu_store::RuleProblem::TestNotAllowed(at) => RuleProblem::TestNotAllowed { index: at as u32 },
            rimu_store::RuleProblem::NoMailbox(at) => RuleProblem::NoMailbox { index: at as u32 },
            rimu_store::RuleProblem::TargetIsInbox(at) => RuleProblem::TargetIsInbox { index: at as u32 },
        }
    }
}

/// What can go wrong when a rule is saved or tried out.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum RuleError {
    /// The rule cannot be saved as it is; nothing was written.
    #[error("{message}")]
    Invalid {
        /// What is wrong with it.
        problem: RuleProblem,
        /// The problem in words.
        message: String,
    },
    /// The rule or its account does not exist (any more).
    #[error("{message}")]
    NotFound {
        /// Human-readable detail.
        message: String,
    },
    /// Local storage failed.
    #[error("{message}")]
    Storage {
        /// Human-readable detail.
        message: String,
    },
}

impl From<rimu_store::RuleError> for RuleError {
    /// Group a rule error: a refused rule keeps its reason, a store error
    /// is grouped as [`RimuError`] groups it.
    fn from(e: rimu_store::RuleError) -> Self {
        match e {
            rimu_store::RuleError::Invalid(problem) => {
                RuleError::Invalid { problem: problem.into(), message: problem.to_string() }
            }
            rimu_store::RuleError::Store(store) => match RimuError::from(store) {
                RimuError::NotFound { message } => RuleError::NotFound { message },
                RimuError::Login { message }
                | RimuError::Network { message }
                | RimuError::Invalid { message }
                | RimuError::Storage { message }
                | RimuError::SenderChanged { message }
                | RimuError::MailboxProtected { message }
                | RimuError::MailboxBusy { message }
                | RimuError::MailboxNameInvalid { message, .. }
                | RimuError::MailboxExists { message }
                | RimuError::MailboxIntoItself { message } => RuleError::Storage { message },
            },
        }
    }
}

/// Why a rule was not carried out on the mail it matched: what it needs
/// that is not there.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum RuleSkipReason {
    /// The label of an "add label" action.
    LabelMissing {
        /// The label's name as people read it; `None` when it was deleted
        /// (the rule no longer knows which it was).
        name: Option<String>,
    },
    /// The folder of a "move to folder" action, or the account's Archive,
    /// Trash or Spam folder for the actions that move there.
    FolderMissing {
        /// The folder's name as people read it ("Archive", "Trash" and
        /// "Spam" for those); `None` when it was deleted.
        name: Option<String>,
    },
}

/// What one rule did during a run (a sync's rules step, or "apply to Inbox").
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RuleRun {
    /// The rule.
    pub rule_id: i64,
    /// Its name when it ran.
    pub name: String,
    /// Messages that met its conditions.
    pub matched: u32,
    /// Messages it changed.
    pub acted: u32,
    /// Set when the rule matched but was not carried out; `acted` is zero then.
    pub skipped: Option<RuleSkipReason>,
}

/// The name of a mailbox an action points at, as people read it.
///
/// Inputs: the account's mailboxes and the action's mailbox. Returns the
/// decoded name, or `None` for no mailbox or one that is not there.
fn mailbox_name(mailboxes: &[Mailbox], wanted: Option<MailboxId>) -> Option<String> {
    mailboxes.iter().find(|m| Some(m.id) == wanted).map(|m| rimu_store::decode_mailbox_name(&m.name))
}

/// Whether an account has a mailbox a role's move can go to.
///
/// Inputs: the account's mailboxes and the role. Returns true when one has
/// the role; for the archive also when the account has All Mail (Gmail), as
/// the core's moves do.
fn has_role(mailboxes: &[Mailbox], role: MailboxRole) -> bool {
    let with_role = |wanted: MailboxRole| mailboxes.iter().any(|m| m.role == Some(wanted));
    match role {
        MailboxRole::Archive => with_role(MailboxRole::Archive) || with_role(MailboxRole::All),
        MailboxRole::Inbox
        | MailboxRole::Sent
        | MailboxRole::Drafts
        | MailboxRole::Trash
        | MailboxRole::Junk
        | MailboxRole::All => with_role(role),
    }
}

/// What a skipped rule is missing: its first action whose mailbox is not there.
///
/// Inputs: the rule's part of a report and the mailboxes of its account now.
/// Returns `None` for a rule that was carried out. For a skipped one, the
/// label or folder its first unusable action needs, with its name when the
/// mailbox still exists (it is the Inbox itself then) and for the Archive,
/// Trash and Spam folders; a folder without a name when no action explains
/// the skip (the mailbox came back since the run).
fn skip_reason(activity: &RuleActivity, mailboxes: &[Mailbox]) -> Option<RuleSkipReason> {
    match activity.skipped? {
        RuleSkip::MailboxMissing => {}
    }
    let usable = |wanted: Option<MailboxId>| {
        mailboxes.iter().any(|m| Some(m.id) == wanted && m.role != Some(MailboxRole::Inbox))
    };
    let role_missing = |role: MailboxRole, name: &str| {
        (!has_role(mailboxes, role)).then(|| RuleSkipReason::FolderMissing { name: Some(name.to_string()) })
    };
    let missing = activity.actions.iter().find_map(|done| match done.action {
        rimu_store::RuleAction::AddLabel(label) => {
            (!usable(label)).then(|| RuleSkipReason::LabelMissing { name: mailbox_name(mailboxes, label) })
        }
        rimu_store::RuleAction::MoveTo(folder) => {
            (!usable(folder)).then(|| RuleSkipReason::FolderMissing { name: mailbox_name(mailboxes, folder) })
        }
        rimu_store::RuleAction::SkipInbox => role_missing(MailboxRole::Archive, "Archive"),
        rimu_store::RuleAction::MoveToTrash => role_missing(MailboxRole::Trash, "Trash"),
        rimu_store::RuleAction::MarkSpam => role_missing(MailboxRole::Junk, "Spam"),
        rimu_store::RuleAction::MarkRead | rimu_store::RuleAction::Star | rimu_store::RuleAction::DontNotify => None,
    });
    Some(missing.unwrap_or(RuleSkipReason::FolderMissing { name: None }))
}

/// A rules report as the app sees it.
///
/// Inputs: the report and the mailboxes of the account it ran for (they
/// name what a skipped rule is missing). Returns one entry per rule that
/// matched something, in running order.
pub(crate) fn rule_runs(report: &RulesReport, mailboxes: &[Mailbox]) -> Vec<RuleRun> {
    report
        .rules
        .iter()
        .map(|activity| RuleRun {
            rule_id: activity.rule.0,
            name: activity.name.clone(),
            matched: activity.matched as u32,
            acted: activity.acted as u32,
            skipped: skip_reason(activity, mailboxes),
        })
        .collect()
}

/// A rules report as the app sees it, reading the account's mailboxes.
///
/// Inputs: the core, the account the rules ran for and the report. Returns
/// the entries; nothing is read for a report without rules. When the
/// mailboxes cannot be read, skipped rules come without names.
pub(crate) fn rule_runs_for(core: &Core, account: AccountId, report: &RulesReport) -> Vec<RuleRun> {
    if report.rules.is_empty() {
        return Vec::new();
    }
    let mailboxes = core.store().mailboxes(account).unwrap_or_default();
    rule_runs(report, &mailboxes)
}

#[uniffi::export]
impl Rimu {
    /// The stored rules in the order they run.
    ///
    /// Input: an account, or `None` for every account's rules, grouped by
    /// account. Returns them by position; a storage error when a stored
    /// rule has a condition or action this build does not know.
    pub fn rules(&self, account_id: Option<i64>) -> Result<Vec<RuleInfo>> {
        Ok(self.core.rules(account_id.map(AccountId))?.into_iter().map(RuleInfo::from).collect())
    }

    /// Save a new rule; it runs after the account's other rules.
    ///
    /// Input: the rule. Returns its id, or [`RuleError::Invalid`] with the
    /// reason when it cannot be saved as it is.
    pub fn create_rule(&self, draft: RuleDraftInfo) -> std::result::Result<i64, RuleError> {
        Ok(self.core.create_rule(&draft.into())?.0)
    }

    /// Bring a deleted rule back, with its id and after the nearest rule that
    /// ran before it and is still there; all of it or nothing.
    ///
    /// Inputs: the id it had, its content and the ids of the rules that ran
    /// before it, in running order. A rule that is there already stays as it
    /// is. Returns the ids of the account's rules in running order, or the
    /// errors of [`Rimu::create_rule`].
    pub fn restore_rule(
        &self,
        rule_id: i64,
        draft: RuleDraftInfo,
        before: Vec<i64>,
    ) -> std::result::Result<Vec<i64>, RuleError> {
        let before: Vec<RuleId> = before.into_iter().map(RuleId).collect();
        let order = self.core.restore_rule(RuleId(rule_id), &draft.into(), &before)?;
        Ok(order.into_iter().map(|id| id.0).collect())
    }

    /// Replace a rule's content and account. It keeps its id and place, or
    /// runs after the other account's rules when it changes accounts.
    ///
    /// Inputs: the rule's id and the new content. Returns
    /// [`RuleError::Invalid`] with the reason when it cannot be saved as it
    /// is, or [`RuleError::NotFound`] for an unknown rule or account.
    pub fn update_rule(&self, rule_id: i64, draft: RuleDraftInfo) -> std::result::Result<(), RuleError> {
        Ok(self.core.update_rule(RuleId(rule_id), &draft.into())?)
    }

    /// Delete a rule and say what was deleted, for [`Rimu::restore_rule`].
    ///
    /// Input: its id. Returns the rule as it was stored and where it ran, or
    /// `None` when there was none.
    pub fn remove_rule(&self, rule_id: i64) -> Result<Option<RemovedRule>> {
        Ok(self.core.remove_rule(RuleId(rule_id))?.map(RemovedRule::from))
    }

    /// Switch a rule on or off.
    ///
    /// Inputs: its id and the new state. Returns a not-found error for an
    /// unknown rule.
    pub fn set_rule_enabled(&self, rule_id: i64, enabled: bool) -> Result<()> {
        Ok(self.core.set_rule_enabled(RuleId(rule_id), enabled)?)
    }

    /// Put an account's rules in a new running order.
    ///
    /// Inputs: the account and its rule ids in the wanted order; rules left
    /// out follow in their old order. Returns a not-found error when an id
    /// is not a rule of that account.
    pub fn reorder_rules(&self, account_id: i64, order: Vec<i64>) -> Result<()> {
        let order: Vec<RuleId> = order.into_iter().map(RuleId).collect();
        Ok(self.core.reorder_rules(AccountId(account_id), &order)?)
    }

    /// How many conversations in the account's Inbox a rule would match.
    ///
    /// Input: the rule as it is being edited; only its account, mode and
    /// conditions are looked at. Conditions on the recipients or the body
    /// read messages from disk, which takes time in a large Inbox: call it
    /// off the main thread. Returns the count, or [`RuleError::Invalid`]
    /// when the conditions are incomplete.
    pub fn count_matching_in_inbox(&self, draft: RuleDraftInfo) -> std::result::Result<u32, RuleError> {
        Ok(self.core.count_matching_in_inbox(&draft.into())? as u32)
    }

    /// Run one rule on every message now in its account's Inbox.
    ///
    /// Input: the rule's id; the rule runs whether or not it is switched
    /// on. Its actions show at once and are queued for the server: call
    /// [`Rimu::deliver`] for the account afterwards. Returns what it did
    /// (empty when nothing matched), or a not-found error for an unknown rule.
    pub fn apply_rule_to_inbox(&self, rule_id: i64) -> Result<Vec<RuleRun>> {
        let rule = self.core.store().rule(RuleId(rule_id))?;
        let report = self.core.apply_rule_to_inbox(rule.id)?;
        Ok(rule_runs_for(&self.core, rule.account, &report))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rimu_core::ActionActivity;
    use rimu_store::{Flags, Location};

    /// A core in a fresh directory with one account and its Inbox.
    fn rimu_with_inbox() -> (tempfile::TempDir, std::sync::Arc<Rimu>, AccountId, MailboxId) {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let account = rimu.core.store().add_account("me@example.com", "Me").unwrap();
        let inbox = rimu.core.store().upsert_mailbox(account, "INBOX", Some(MailboxRole::Inbox)).unwrap();
        (dir, rimu, account, inbox)
    }

    /// A draft that stars mail from a sender.
    fn draft(account: AccountId, name: &str, from: &str) -> RuleDraftInfo {
        RuleDraftInfo {
            account_id: account.0,
            name: name.to_string(),
            enabled: true,
            mode: RuleMatchMode::All,
            conditions: vec![RuleConditionInfo {
                field: RuleField::From,
                test: RuleTest::Contains,
                text: from.to_string(),
            }],
            actions: vec![RuleActionInfo { kind: RuleActionKind::Star, mailbox_id: None }],
        }
    }

    /// Store a message in a mailbox.
    fn ingest(rimu: &Rimu, mailbox: MailboxId, uid: u32, from: &str, subject: &str) {
        let raw = format!("Message-ID: <{uid}@x>\r\nFrom: {from}\r\nSubject: {subject}\r\n\r\nHello.\r\n");
        let location = Location { mailbox, uid, flags: Flags::default(), modseq: None };
        rimu.core.ingest(&location, raw.as_bytes()).unwrap();
    }

    /// The activity of a skipped rule with the given actions.
    fn skipped(actions: Vec<rimu_store::RuleAction>) -> RuleActivity {
        RuleActivity {
            rule: RuleId(7),
            name: "Receipts".into(),
            matched: 2,
            acted: 0,
            actions: actions.into_iter().map(|action| ActionActivity { action, applied: 0, overridden: 0 }).collect(),
            skipped: Some(RuleSkip::MailboxMissing),
        }
    }

    /// Every enum crosses the bridge and comes back as itself.
    #[test]
    fn enums_cross_the_bridge_both_ways() {
        for mode in rimu_store::MatchMode::ALL {
            assert_eq!(rimu_store::MatchMode::from(RuleMatchMode::from(mode)), mode);
        }
        for field in rimu_store::RuleField::ALL {
            assert_eq!(rimu_store::RuleField::from(RuleField::from(field)), field);
            let tests: Vec<rimu_store::RuleTest> =
                rule_field_tests(field.into()).into_iter().map(rimu_store::RuleTest::from).collect();
            assert_eq!(tests, field.tests());
        }
        for test in rimu_store::RuleTest::ALL {
            assert_eq!(rimu_store::RuleTest::from(RuleTest::from(test)), test);
        }
        for kind in rimu_store::RuleActionKind::ALL {
            assert_eq!(rimu_store::RuleActionKind::from(RuleActionKind::from(kind)), kind);
            let action = kind.with_mailbox(Some(MailboxId(5)));
            assert_eq!(rimu_store::RuleAction::from(RuleActionInfo::from(action)), action);
        }
    }

    /// Every reason a rule is refused keeps its kind and position.
    #[test]
    fn problems_keep_their_kind_and_position() {
        let cases = [
            (rimu_store::RuleProblem::NoName, RuleProblem::NoName),
            (rimu_store::RuleProblem::NoConditions, RuleProblem::NoConditions),
            (rimu_store::RuleProblem::NoActions, RuleProblem::NoActions),
            (rimu_store::RuleProblem::NoText(2), RuleProblem::NoText { index: 2 }),
            (rimu_store::RuleProblem::TestNotAllowed(1), RuleProblem::TestNotAllowed { index: 1 }),
            (rimu_store::RuleProblem::NoMailbox(3), RuleProblem::NoMailbox { index: 3 }),
            (rimu_store::RuleProblem::TargetIsInbox(0), RuleProblem::TargetIsInbox { index: 0 }),
        ];
        for (store, bridge) in cases {
            assert_eq!(RuleProblem::from(store), bridge);
            let error = RuleError::from(rimu_store::RuleError::Invalid(store));
            assert_eq!(error, RuleError::Invalid { problem: bridge, message: store.to_string() });
        }
        let missing = RuleError::from(rimu_store::RuleError::Store(rimu_store::StoreError::NotFound("rule")));
        assert!(matches!(missing, RuleError::NotFound { .. }));
        let corrupt = RuleError::from(rimu_store::RuleError::Store(rimu_store::StoreError::Corrupt("x".into())));
        assert!(matches!(corrupt, RuleError::Storage { .. }));
    }

    /// Rules are created, listed, switched, edited, reordered and deleted through the bridge.
    #[test]
    fn rules_are_managed_through_the_bridge() {
        let (_dir, rimu, account, inbox) = rimu_with_inbox();
        let first = rimu.create_rule(draft(account, "GitHub", "github.com")).unwrap();
        let second = rimu.create_rule(draft(account, "News", "substack.com")).unwrap();
        let listed = rimu.rules(Some(account.0)).unwrap();
        assert_eq!(
            listed.iter().map(|r| (r.id, r.name.as_str())).collect::<Vec<_>>(),
            [(first, "GitHub"), (second, "News")]
        );
        assert_eq!(listed[0].conditions, draft(account, "", "github.com").conditions);
        assert_eq!(listed[0].actions, vec![RuleActionInfo { kind: RuleActionKind::Star, mailbox_id: None }]);
        assert_eq!(rimu.rules(None).unwrap(), listed);

        rimu.set_rule_enabled(first, false).unwrap();
        rimu.update_rule(second, draft(account, "Newsletters", "substack.com")).unwrap();
        rimu.reorder_rules(account.0, vec![second, first]).unwrap();
        let listed = rimu.rules(Some(account.0)).unwrap();
        assert_eq!(
            listed.iter().map(|r| (r.id, r.name.as_str(), r.enabled)).collect::<Vec<_>>(),
            [(second, "Newsletters", true), (first, "GitHub", false)]
        );

        // What cannot be saved says why, in a form the app can branch on.
        let nameless = rimu.create_rule(draft(account, " ", "github.com")).unwrap_err();
        assert!(matches!(nameless, RuleError::Invalid { problem: RuleProblem::NoName, .. }));
        let mut to_inbox = draft(account, "Loop", "github.com");
        to_inbox.actions = vec![RuleActionInfo { kind: RuleActionKind::MoveTo, mailbox_id: Some(inbox.0) }];
        let refused = rimu.create_rule(to_inbox).unwrap_err();
        assert!(matches!(refused, RuleError::Invalid { problem: RuleProblem::TargetIsInbox { index: 0 }, .. }));
        assert!(matches!(rimu.update_rule(9_999, draft(account, "X", "x")), Err(RuleError::NotFound { .. })));

        let removed = rimu.remove_rule(first).unwrap();
        assert_eq!(removed, Some(RemovedRule { rule: listed[1].clone(), before: vec![second] }));
        assert_eq!(rimu.remove_rule(first).unwrap(), None);
        let order = rimu.restore_rule(first, draft(account, "GitHub", "github.com"), vec![second]).unwrap();
        assert_eq!(order, [second, first]);
        assert_eq!(rimu.rules(None).unwrap().iter().map(|r| r.id).collect::<Vec<_>>(), order);
        assert!(rimu.remove_rule(first).unwrap().is_some());
        assert!(rimu.set_rule_enabled(first, true).is_err());
    }

    /// The count and "apply to Inbox" work on stored mail, and the report names the rule.
    #[test]
    fn a_rule_is_counted_and_applied_to_the_inbox() {
        let (_dir, rimu, account, inbox) = rimu_with_inbox();
        ingest(&rimu, inbox, 1, "notifications@github.com", "Build failed");
        ingest(&rimu, inbox, 2, "notifications@github.com", "Review requested");
        ingest(&rimu, inbox, 3, "friend@example.org", "Lunch");
        assert_eq!(rimu.count_matching_in_inbox(draft(account, "", "github.com")).unwrap(), 2);
        let mut incomplete = draft(account, "", "");
        incomplete.conditions[0].text = "  ".into();
        assert!(matches!(
            rimu.count_matching_in_inbox(incomplete),
            Err(RuleError::Invalid { problem: RuleProblem::NoText { index: 0 }, .. })
        ));

        let rule = rimu.create_rule(draft(account, "GitHub", "github.com")).unwrap();
        let runs = rimu.apply_rule_to_inbox(rule).unwrap();
        assert_eq!(runs, vec![RuleRun { rule_id: rule, name: "GitHub".into(), matched: 2, acted: 2, skipped: None }]);
        // Already starred: it matches again and changes nothing.
        let again = rimu.apply_rule_to_inbox(rule).unwrap();
        assert_eq!((again[0].matched, again[0].acted), (2, 0));
        assert!(rimu.apply_rule_to_inbox(rule + 1).is_err());
    }

    /// A skipped rule says what is missing: a deleted label without a name,
    /// the Inbox by name, and the Archive, Trash or Spam folder.
    #[test]
    fn a_skipped_rule_names_what_is_missing() {
        let (_dir, rimu, account, inbox) = rimu_with_inbox();
        let mailboxes = rimu.core.store().mailboxes(account).unwrap();
        let reason = |actions: Vec<rimu_store::RuleAction>| skip_reason(&skipped(actions), &mailboxes);
        let label = |name: Option<&str>| Some(RuleSkipReason::LabelMissing { name: name.map(str::to_string) });
        let folder = |name: Option<&str>| Some(RuleSkipReason::FolderMissing { name: name.map(str::to_string) });

        assert_eq!(reason(vec![rimu_store::RuleAction::Star, rimu_store::RuleAction::AddLabel(None)]), label(None));
        assert_eq!(reason(vec![rimu_store::RuleAction::AddLabel(Some(inbox))]), label(Some("INBOX")));
        assert_eq!(reason(vec![rimu_store::RuleAction::MoveTo(None)]), folder(None));
        assert_eq!(reason(vec![rimu_store::RuleAction::SkipInbox]), folder(Some("Archive")));
        assert_eq!(reason(vec![rimu_store::RuleAction::MoveToTrash]), folder(Some("Trash")));
        assert_eq!(reason(vec![rimu_store::RuleAction::MarkSpam]), folder(Some("Spam")));
        // Nothing explains the skip any more: still reported as skipped.
        assert_eq!(reason(vec![rimu_store::RuleAction::MarkRead]), folder(None));

        // Gmail archives to All Mail.
        rimu.core.store().upsert_mailbox(account, "[Gmail]/All Mail", Some(MailboxRole::All)).unwrap();
        let mailboxes = rimu.core.store().mailboxes(account).unwrap();
        let actions = vec![rimu_store::RuleAction::SkipInbox, rimu_store::RuleAction::MoveToTrash];
        assert_eq!(skip_reason(&skipped(actions), &mailboxes), folder(Some("Trash")));

        // A rule that ran has no reason, and the counts cross as they are.
        let mut ran = skipped(vec![rimu_store::RuleAction::Star]);
        ran.skipped = None;
        ran.acted = 2;
        let report = RulesReport {
            checked: 3,
            rules: vec![ran, skipped(vec![rimu_store::RuleAction::MoveTo(None)])],
            blocked: 0,
        };
        assert_eq!(
            rule_runs(&report, &mailboxes),
            vec![
                RuleRun { rule_id: 7, name: "Receipts".into(), matched: 2, acted: 2, skipped: None },
                RuleRun { rule_id: 7, name: "Receipts".into(), matched: 2, acted: 0, skipped: folder(None) },
            ]
        );
        assert!(rule_runs_for(&rimu.core, account, &RulesReport::default()).is_empty());
    }
}
