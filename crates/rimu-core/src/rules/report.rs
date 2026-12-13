//! What a run of the rules did, for the activity log.

use rimu_store::{Rule, RuleAction, RuleId};

/// Why a rule was not carried out on the messages it matched.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum RuleSkip {
    /// One of its actions needs a mailbox that is not there: the label or
    /// folder it names was deleted, or the account has no Archive, Trash or
    /// Junk mailbox for it. The rule is left out as a whole, so that mail is
    /// not, say, archived without the label that was meant to find it again.
    MailboxMissing,
}

impl RuleSkip {
    /// Every reason, for iteration in tests.
    pub const ALL: [RuleSkip; 1] = [RuleSkip::MailboxMissing];
}

/// What one action of a rule did during a run.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ActionActivity {
    /// The action.
    pub action: RuleAction,
    /// Messages it changed.
    pub applied: usize,
    /// Messages on which it was left out because an earlier action of this
    /// or another rule had already moved the message (only one move per
    /// message is carried out).
    pub overridden: usize,
}

/// What one rule did during a run.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RuleActivity {
    /// The rule.
    pub rule: RuleId,
    /// Its name when it ran.
    pub name: String,
    /// Messages that met its conditions.
    pub matched: usize,
    /// Messages it acted on: those of `matched` on which at least one of its
    /// actions changed something.
    pub acted: usize,
    /// Its actions in order, with what each did.
    pub actions: Vec<ActionActivity>,
    /// Set when the rule matched but was not carried out; `acted` is zero then.
    pub skipped: Option<RuleSkip>,
}

/// What a run of the rules did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RulesReport {
    /// Messages the rules were tried on.
    pub checked: usize,
    /// The rules that matched at least one message, in running order.
    pub rules: Vec<RuleActivity>,
    /// Messages from blocked senders that this run moved to Junk (queued
    /// for the server). They are not in `checked`: the rules skip them.
    pub blocked: usize,
}

impl RulesReport {
    /// How many times an action changed a message in this run, counting
    /// the moves of mail from blocked senders to Junk. Every one of them
    /// except "don't notify" is in the action queue for the server.
    pub fn applied(&self) -> usize {
        self.rules.iter().flat_map(|rule| &rule.actions).map(|action| action.applied).sum::<usize>() + self.blocked
    }

    /// Add another run's results to this one.
    ///
    /// Input: the other report. Counts of a rule in both are summed (the
    /// newer name, actions and skip reason are kept when the rule changed in
    /// between); other rules are appended.
    pub fn absorb(&mut self, other: RulesReport) {
        self.checked += other.checked;
        self.blocked += other.blocked;
        for theirs in other.rules {
            match self.rules.iter_mut().find(|ours| ours.rule == theirs.rule) {
                Some(ours) => {
                    let same_actions =
                        ours.actions.iter().map(|a| a.action).eq(theirs.actions.iter().map(|a| a.action));
                    let (matched, acted) = (ours.matched + theirs.matched, ours.acted + theirs.acted);
                    let mut merged = theirs;
                    if same_actions {
                        for (new, old) in merged.actions.iter_mut().zip(&ours.actions) {
                            new.applied += old.applied;
                            new.overridden += old.overridden;
                        }
                    }
                    merged.matched = matched;
                    merged.acted = acted;
                    *ours = merged;
                }
                None => self.rules.push(theirs),
            }
        }
    }
}

/// Counts what each rule does while a run goes over the messages.
pub(crate) struct Tally {
    /// One entry per rule of the run, in running order.
    entries: Vec<RuleActivity>,
    /// Messages tried so far.
    checked: usize,
}

impl Tally {
    /// Start counting.
    ///
    /// Input: the rules of the run with, for each, why it is skipped if it
    /// is. Returns a tally with every count at zero.
    pub(crate) fn new(rules: &[(&Rule, Option<RuleSkip>)]) -> Self {
        let entries = rules
            .iter()
            .map(|(rule, skipped)| RuleActivity {
                rule: rule.id,
                name: rule.name.clone(),
                matched: 0,
                acted: 0,
                actions: rule
                    .actions
                    .iter()
                    .map(|action| ActionActivity { action: *action, applied: 0, overridden: 0 })
                    .collect(),
                skipped: *skipped,
            })
            .collect();
        Self { entries, checked: 0 }
    }

    /// Count one more message tried.
    pub(crate) fn checked(&mut self) {
        self.checked += 1;
    }

    /// Count a message that met a rule's conditions. Input: the rule's place in the run.
    pub(crate) fn matched(&mut self, rule: usize) {
        self.entries[rule].matched += 1;
    }

    /// Count a message that a rule changed. Input: the rule's place in the run.
    pub(crate) fn acted(&mut self, rule: usize) {
        self.entries[rule].acted += 1;
    }

    /// Count an action that changed a message. Inputs: the rule's place in
    /// the run and the action's place in the rule.
    pub(crate) fn applied(&mut self, rule: usize, action: usize) {
        self.entries[rule].actions[action].applied += 1;
    }

    /// Count a move left out because the message was already moved. Inputs:
    /// the rule's place in the run and the action's place in the rule.
    pub(crate) fn overridden(&mut self, rule: usize, action: usize) {
        self.entries[rule].actions[action].overridden += 1;
    }

    /// Finish counting. Returns the report, without the rules that matched nothing.
    pub(crate) fn finish(self) -> RulesReport {
        RulesReport {
            checked: self.checked,
            rules: self.entries.into_iter().filter(|rule| rule.matched > 0).collect(),
            blocked: 0,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An activity of rule `id` with one "star" action.
    fn activity(id: i64, matched: usize, applied: usize) -> RuleActivity {
        RuleActivity {
            rule: RuleId(id),
            name: format!("Rule {id}"),
            matched,
            acted: applied,
            actions: vec![ActionActivity { action: RuleAction::Star, applied, overridden: 0 }],
            skipped: None,
        }
    }

    #[test]
    fn reports_add_up_per_rule() {
        let mut total = RulesReport { checked: 2, rules: vec![activity(1, 2, 1)], blocked: 0 };
        total.absorb(RulesReport { checked: 3, rules: vec![activity(2, 1, 1), activity(1, 3, 2)], blocked: 1 });
        assert_eq!(total, RulesReport { checked: 5, rules: vec![activity(1, 5, 3), activity(2, 1, 1)], blocked: 1 });
        assert_eq!(total.applied(), 5, "the blocked sender's move counts");

        // The rule was edited between the runs: the per-action counts start over.
        let mut edited = activity(1, 1, 1);
        edited.actions[0].action = RuleAction::MarkRead;
        total.absorb(RulesReport { checked: 1, rules: vec![edited], blocked: 0 });
        assert_eq!((total.rules[0].matched, total.rules[0].acted), (6, 4));
        assert_eq!(
            total.rules[0].actions,
            vec![ActionActivity { action: RuleAction::MarkRead, applied: 1, overridden: 0 }]
        );
    }
}
