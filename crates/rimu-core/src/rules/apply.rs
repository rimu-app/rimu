//! Carrying out the actions of the rules a message matched.
//!
//! Every change goes through the store's action queue with no undo delay, so
//! it shows locally at once and is replayed to the server like a user's own
//! action; "don't notify" is a local mark only.

use rimu_model::DocId;
use rimu_store::{Flags, Mailbox, MailboxId, MailboxRole, Rule, RuleAction, Store, StoreError};

use crate::actions::role_destination;
use crate::error::Result;
use crate::rules::report::Tally;

/// One rule action with everything it needs worked out.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Step {
    /// Add flags to the Inbox copy.
    Flag(Flags),
    /// Give the message a label.
    Label(MailboxId),
    /// Mark the message "don't notify".
    Quiet,
    /// Move the Inbox copy to a mailbox.
    Move(MailboxId),
}

/// Work out what a rule's actions do in an account, before any message is touched.
///
/// Inputs: the rule and the mailboxes of its account. Returns one step per
/// action in order, or `None` when an action's mailbox is not there: the
/// label or folder it names is gone (or is the Inbox itself), or the account
/// has no mailbox with the role the action moves to.
pub(crate) fn resolve(rule: &Rule, mailboxes: &[Mailbox]) -> Option<Vec<Step>> {
    let usable = |wanted: Option<MailboxId>| {
        mailboxes.iter().find(|m| Some(m.id) == wanted && m.role != Some(MailboxRole::Inbox)).map(|m| m.id)
    };
    rule.actions
        .iter()
        .map(|action| match action {
            RuleAction::AddLabel(label) => usable(*label).map(Step::Label),
            RuleAction::MoveTo(dest) => usable(*dest).map(Step::Move),
            RuleAction::SkipInbox => role_destination(mailboxes, MailboxRole::Archive).map(Step::Move),
            RuleAction::MoveToTrash => role_destination(mailboxes, MailboxRole::Trash).map(Step::Move),
            RuleAction::MarkSpam => role_destination(mailboxes, MailboxRole::Junk).map(Step::Move),
            RuleAction::MarkRead => Some(Step::Flag(Flags::SEEN)),
            RuleAction::Star => Some(Step::Flag(Flags::FLAGGED)),
            RuleAction::DontNotify => Some(Step::Quiet),
        })
        .collect()
}

/// Carry out the rules a message matched.
///
/// Inputs: the store, the Inbox mailbox and the message, the matching rules
/// in running order (each as its place in the run and its steps), the
/// current time in Unix seconds and the tally to count into. Flags, labels
/// and the quiet mark of every rule are applied first, to the Inbox copy;
/// then the first move among all the rules is made and the later ones are
/// counted as overridden. A message whose Inbox copy is gone meanwhile is
/// left as it is. Returns an error only when the store fails.
pub(crate) fn carry_out(
    store: &Store,
    mailbox: MailboxId,
    doc_id: DocId,
    matched: &[(usize, &[Step])],
    now: i64,
    tally: &mut Tally,
) -> Result<()> {
    let mut acted = vec![false; matched.len()];
    let mut winner: Option<(usize, usize, MailboxId)> = None;
    for (nth, (rule, steps)) in matched.iter().enumerate() {
        for (at, step) in steps.iter().enumerate() {
            let changed = match step {
                Step::Flag(flags) => {
                    still_there(store.enqueue_set_flags(mailbox, doc_id, *flags, Flags::default(), now, 0))?
                        .map(|action| action.is_some())
                }
                Step::Label(label) => still_there(store.enqueue_add_label(mailbox, doc_id, *label, now, 0))?
                    .map(|action| action.is_some()),
                Step::Quiet => Some(store.set_quiet(doc_id)?),
                Step::Move(dest) => {
                    if winner.is_none() {
                        winner = Some((nth, at, *dest));
                    } else {
                        tally.overridden(*rule, at);
                    }
                    Some(false)
                }
            };
            match changed {
                Some(true) => {
                    tally.applied(*rule, at);
                    acted[nth] = true;
                }
                Some(false) => {}
                // The copy left the Inbox under us: nothing more to do with this message.
                None => return count_acted(matched, &acted, tally),
            }
        }
    }
    if let Some((nth, at, dest)) = winner {
        if still_there(store.enqueue_move(mailbox, doc_id, dest, now, 0))?.is_some() {
            tally.applied(matched[nth].0, at);
            acted[nth] = true;
        }
    }
    count_acted(matched, &acted, tally)
}

/// Count, per rule, the message as acted on where an action changed it.
///
/// Inputs: the matching rules, which of them changed the message, and the
/// tally. Always returns `Ok`, so it can end [`carry_out`].
fn count_acted(matched: &[(usize, &[Step])], acted: &[bool], tally: &mut Tally) -> Result<()> {
    for ((rule, _), acted) in matched.iter().zip(acted) {
        if *acted {
            tally.acted(*rule);
        }
    }
    Ok(())
}

/// Tell "the copy is not there to act on" apart from a store failure.
///
/// Input: the result of queueing an action. Returns `None` when the message
/// has no confirmed copy in the mailbox any more or the action's mailbox
/// just went away, the value on success, and any other error unchanged.
pub(crate) fn still_there<T>(queued: rimu_store::Result<T>) -> Result<Option<T>> {
    match queued {
        Ok(value) => Ok(Some(value)),
        Err(StoreError::NotFound(_) | StoreError::MovePending) => Ok(None),
        Err(
            e @ (StoreError::Sqlite(_)
            | StoreError::Io { .. }
            | StoreError::SchemaTooNew { .. }
            | StoreError::NotDeletable
            | StoreError::Damaged(_)
            | StoreError::Corrupt(_)),
        ) => Err(e.into()),
    }
}

#[cfg(test)]
mod tests {
    use rimu_store::{AccountId, MatchMode, RuleActionKind, RuleCondition, RuleField, RuleId, RuleTest};

    use super::*;

    /// Build a mailbox row of account 1.
    fn mailbox(id: i64, role: Option<MailboxRole>) -> Mailbox {
        Mailbox {
            id: MailboxId(id),
            account: AccountId(1),
            name: format!("Box {id}"),
            role,
            uidvalidity: None,
            uidnext: None,
            highestmodseq: None,
            delimiter: None,
        }
    }

    /// Build a rule with the given actions.
    fn rule(actions: Vec<RuleAction>) -> Rule {
        Rule {
            id: RuleId(1),
            account: AccountId(1),
            name: "Test".into(),
            enabled: true,
            mode: MatchMode::All,
            position: 1,
            conditions: vec![RuleCondition {
                field: RuleField::HasAttachment,
                test: RuleTest::Yes,
                text: String::new(),
            }],
            actions,
        }
    }

    #[test]
    fn every_action_kind_resolves_to_its_step() {
        let boxes = [
            mailbox(1, Some(MailboxRole::Inbox)),
            mailbox(2, Some(MailboxRole::Archive)),
            mailbox(3, Some(MailboxRole::Trash)),
            mailbox(4, Some(MailboxRole::Junk)),
            mailbox(5, None),
        ];
        for kind in RuleActionKind::ALL {
            let expected = match kind {
                RuleActionKind::AddLabel => Step::Label(MailboxId(5)),
                RuleActionKind::SkipInbox => Step::Move(MailboxId(2)),
                RuleActionKind::MoveTo => Step::Move(MailboxId(5)),
                RuleActionKind::MarkRead => Step::Flag(Flags::SEEN),
                RuleActionKind::Star => Step::Flag(Flags::FLAGGED),
                RuleActionKind::MoveToTrash => Step::Move(MailboxId(3)),
                RuleActionKind::MarkSpam => Step::Move(MailboxId(4)),
                RuleActionKind::DontNotify => Step::Quiet,
            };
            let steps = resolve(&rule(vec![kind.with_mailbox(Some(MailboxId(5)))]), &boxes);
            assert_eq!(steps, Some(vec![expected]), "{kind:?}");
            assert_eq!(matches!(expected, Step::Move(_)), kind.is_move(), "{kind:?}");
        }
    }

    #[test]
    fn a_rule_whose_mailbox_is_not_there_does_not_resolve() {
        // Only an Inbox and All Mail: no Trash, no Junk, no label 5.
        let boxes = [mailbox(1, Some(MailboxRole::Inbox)), mailbox(2, Some(MailboxRole::All))];
        for kind in RuleActionKind::ALL {
            let resolves = match kind {
                RuleActionKind::AddLabel
                | RuleActionKind::MoveTo
                | RuleActionKind::MoveToTrash
                | RuleActionKind::MarkSpam => false,
                // Without an archive folder, archiving goes to All Mail (Gmail).
                RuleActionKind::SkipInbox
                | RuleActionKind::MarkRead
                | RuleActionKind::Star
                | RuleActionKind::DontNotify => true,
            };
            let gone = rule(vec![RuleAction::Star, kind.with_mailbox(Some(MailboxId(5)))]);
            assert_eq!(resolve(&gone, &boxes).is_some(), resolves, "{kind:?}");
            if kind.takes_mailbox() {
                assert_eq!(resolve(&rule(vec![kind.with_mailbox(None)]), &boxes), None, "{kind:?} deleted");
                assert_eq!(resolve(&rule(vec![kind.with_mailbox(Some(MailboxId(1)))]), &boxes), None, "{kind:?} Inbox");
            }
        }
        assert_eq!(resolve(&rule(vec![RuleAction::SkipInbox]), &[mailbox(1, Some(MailboxRole::Inbox))]), None);
    }
}
