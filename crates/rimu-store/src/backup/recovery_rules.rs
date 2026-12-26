//! Which rules of a backup a recovery takes, and which conditions and actions
//! it gives back to those that were read.
//!
//! Rules act on mail, so one runs again only if it is certain to be what the
//! user left. The permanent key says which rule is meant, and the revision,
//! which is another one after every change of a part, whether the backup has the
//! parts it had last. Where they may be of an older version, or the database
//! or the backup is from before the keys, the rule gets them all the same,
//! for the user to look at, and stays switched off (`RuleData::is_partial`).

use std::collections::{BTreeSet, HashMap};

use super::data::{AccountData, LocalData, RuleActionData, RuleData};
use super::snapshot::tables;

/// Settle which rules there are, before anything is put back.
///
/// Inputs: the data read from the damaged database, that of the backup and
/// the tables that could not be read whole. For each account that both have,
/// the parts that are missing are given to the rules of the first, and the
/// rules of the second that were not read are put among them, where they
/// stood; none of its rules is left in the second. One that is not among those
/// read was deleted since, if they could all be read. Returns how many rules
/// are taken from the backup so.
pub(super) fn settle(salvaged: &mut LocalData, backup: &mut LocalData, incomplete: &BTreeSet<String>) -> usize {
    let mut taken = 0;
    let missing = |table: &super::raw_table::Table| incomplete.contains(table.name);
    for account in &mut backup.accounts {
        let address = rimu_model::mailbox_key(&account.email);
        let read = salvaged.accounts.iter_mut().find(|one| rimu_model::mailbox_key(&one.email) == address);
        let Some(read) = read else { continue };
        let old = std::mem::take(&mut account.rules);
        let pairs = pair(&old, &read.rules);
        for (old, at) in old.iter().zip(&pairs) {
            if let Some(at) = at.filter(|at| read.rules[*at].is_partial) {
                complete(&mut read.rules[at], old, incomplete);
                if missing(&tables::MAILBOX) {
                    add_folders(read, old);
                }
            }
        }
        if !missing(&tables::RULE) {
            continue;
        }
        // Without keys, one that was read and is not known may be a later
        // version of one that seems to be missing.
        let has_unknown = (0..read.rules.len()).any(|at| !pairs.contains(&Some(at)));
        let has_keys = read.rules.iter().chain(&old).all(|rule| !rule.key.is_empty());
        let mut after = 0;
        let mut places: Vec<Vec<RuleData>> = vec![Vec::new(); read.rules.len() + 1];
        for (mut rule, at) in old.into_iter().zip(pairs) {
            if let Some(at) = at {
                after = at + 1;
                continue;
            }
            rule.is_partial |= has_unknown && !has_keys;
            if missing(&tables::MAILBOX) {
                add_folders(read, &rule);
            }
            places[after].push(rule);
            taken += 1;
        }
        let mut places = places.into_iter();
        let mut rules = places.next().unwrap_or_default();
        for (rule, following) in std::mem::take(&mut read.rules).into_iter().zip(places) {
            rules.push(rule);
            rules.extend(following);
        }
        read.rules = rules;
    }
    taken
}

/// Put every rule in doubt, where an earlier version read the damaged database.
///
/// It left out rules of which a part was missing and did not mark the others.
/// Inputs: the salvaged data, that of the backup and the tables that could not
/// be read whole. When one with a part of a rule is among these, that of the
/// rules is added to them, for some of its rows were passed over.
pub(super) fn doubt_all(salvaged: &mut LocalData, backup: &mut LocalData, incomplete: &mut BTreeSet<String>) {
    let parts = [tables::RULE_CONDITION, tables::RULE_ACTION, tables::MAILBOX];
    if parts.iter().any(|table| incomplete.contains(table.name)) {
        incomplete.insert(tables::RULE.name.to_string());
        let accounts = salvaged.accounts.iter_mut().chain(&mut backup.accounts);
        accounts.flat_map(|account| &mut account.rules).for_each(|rule| rule.is_partial = true);
    }
}

/// Find the rules of the backup among those of the same account that were read.
///
/// Inputs: both. Returns the place of each in the second. They are the same
/// by their keys; where one has none, if they are equal, or by their name
/// if there are as many of that name on both sides, in their order.
fn pair(old: &[RuleData], read: &[RuleData]) -> Vec<Option<usize>> {
    let mut pairs: Vec<Option<usize>> = old
        .iter()
        .map(|rule| read.iter().position(|one| !rule.key.is_empty() && one.key == rule.key))
        .collect();
    let may_be = |old: &RuleData, new: &RuleData| old.key.is_empty() || new.key.is_empty();
    let is_equal = |old: &RuleData, new: &RuleData| {
        (&old.name, &old.match_mode) == (&new.name, &new.match_mode)
            && (&old.conditions, &old.actions) == (&new.conditions, &new.actions)
    };
    for at in 0..old.len() {
        if pairs[at].is_none() {
            pairs[at] = (0..read.len()).find(|new| {
                !pairs.contains(&Some(*new)) && may_be(&old[at], &read[*new]) && is_equal(&old[at], &read[*new])
            });
        }
    }
    let mut by_name: HashMap<&str, (Vec<usize>, Vec<usize>)> = HashMap::new();
    for at in (0..old.len()).filter(|at| pairs[*at].is_none()) {
        by_name.entry(&old[at].name).or_default().0.push(at);
    }
    for new in (0..read.len()).filter(|new| !pairs.contains(&Some(*new))) {
        by_name.entry(&read[new].name).or_default().1.push(new);
    }
    for (old_ones, new_ones) in by_name.into_values().filter(|(old, new)| old.len() == new.len()) {
        for (at, new) in old_ones.into_iter().zip(new_ones) {
            pairs[at] = Some(new).filter(|new| may_be(&old[at], &read[*new]));
        }
    }
    pairs
}

/// Give a rule its missing parts from the backup.
///
/// Inputs: the rule as it was read, with its present name and switch, the
/// same one of the backup and the tables that could not be read whole. It is
/// whole then if both have the same revision. Otherwise it takes a list of
/// parts that could not be read only where all that was read is in it.
fn complete(rule: &mut RuleData, old: &RuleData, incomplete: &BTreeSet<String>) {
    let missing = |table: &super::raw_table::Table| incomplete.contains(table.name);
    if !rule.revision.is_empty() && rule.revision == old.revision {
        rule.conditions.clone_from(&old.conditions);
        rule.actions.clone_from(&old.actions);
        rule.is_partial = false;
        return;
    }
    if missing(&tables::RULE_CONDITION) && is_within(&rule.conditions, &old.conditions, |read, old| read == old) {
        rule.conditions.clone_from(&old.conditions);
    }
    let is_same = |read: &RuleActionData, old: &RuleActionData| {
        read.kind == old.kind && (read.mailbox.is_none() || read.mailbox == old.mailbox)
    };
    // With the list of actions whole, only their folders may be missing.
    let may_be = missing(&tables::RULE_ACTION) || rule.actions.len() == old.actions.len();
    if may_be && is_within(&rule.actions, &old.actions, is_same) {
        rule.actions.clone_from(&old.actions);
    }
}

/// Whether a list is another one with some of its items missing. Inputs: both
/// and what makes two items the same.
fn is_within<T>(part: &[T], whole: &[T], is_same: impl Fn(&T, &T) -> bool) -> bool {
    let mut rest = whole.iter();
    part.iter().all(|item| rest.any(|other| is_same(item, other)))
}

/// Add the folders a rule names to those of its account, where the list of
/// folders could not be read whole.
fn add_folders(account: &mut AccountData, rule: &RuleData) {
    for folder in rule.actions.iter().filter_map(|action| action.mailbox.as_ref()) {
        if !account.mailboxes.iter().any(|one| one.name == folder.name) {
            account.mailboxes.push(folder.clone());
        }
    }
}
