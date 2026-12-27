//! Putting mail rules back.

use rusqlite::params;

use super::super::data::{RuleConditionData, RuleData};
use super::{Origin, Restore};
use crate::error::Result;
use crate::rules::RuleActionKind;
use crate::types::AccountId;

/// What makes two rules of one name the same rule.
#[derive(Debug, Clone, PartialEq)]
struct RuleContent {
    /// Whether all conditions must match or any.
    mode: String,
    /// The conditions.
    conditions: Vec<RuleConditionData>,
    /// The actions: kind and mailbox.
    actions: Vec<(String, Option<i64>)>,
}

impl Restore<'_> {
    /// Add rules after the account's own.
    ///
    /// In a recovery a rule is there only under its permanent key, and one
    /// whose folder is not there is switched off. From a chosen file an
    /// equal rule is left alone, switched on or not, and stands for one of the
    /// file only; one that shares its name with a rule that was there before is
    /// added switched off, so mail is never sorted twice unasked.
    pub(super) fn rules(&mut self, account: AccountId, rules: &[RuleData]) -> Result<()> {
        let before = self.known_rules(account)?;
        let mut free: Vec<&(String, RuleContent)> = before.iter().collect();
        for rule in rules {
            let mut actions = Vec::with_capacity(rule.actions.len());
            for action in &rule.actions {
                let mailbox = match &action.mailbox {
                    Some(mailbox) => self.find_mailbox(account, mailbox)?,
                    None => None,
                };
                actions.push((action.kind.clone(), mailbox));
            }
            let mut folders = rule.actions.iter().map(|action| &action.mailbox).zip(&actions);
            let is_placed = folders.all(|(wanted, (_, found))| wanted.is_none() || found.is_some());
            let content = RuleContent { mode: rule.match_mode.clone(), conditions: rule.conditions.clone(), actions };
            let is_there = match self.origin {
                Origin::Own => !rule.key.is_empty() && self.keys_before.contains(&rule.key),
                Origin::ChosenFile => {
                    let equal = free.iter().position(|(name, other)| *name == rule.name && *other == content);
                    equal.map(|at| free.remove(at)).is_some()
                }
            };
            if is_there {
                self.report.already_there.rules += 1;
                continue;
            }
            let (clash, enabled) = match self.origin {
                Origin::Own => (false, rule.enabled && is_placed),
                Origin::ChosenFile => {
                    let clash = before.iter().any(|(name, _)| name.to_lowercase() == rule.name.to_lowercase());
                    (clash, rule.enabled && !clash)
                }
            };
            let key = self.permanent_key(&rule.key);
            self.tx.execute(
                "INSERT INTO rule (account_id, name, enabled, match_mode, position, key)
                 VALUES (?1, ?2, ?3, ?4, (SELECT coalesce(max(position), 0) + 1 FROM rule WHERE account_id = ?1), ?5)",
                params![account.0, rule.name, enabled, rule.match_mode, key],
            )?;
            let id = self.tx.last_insert_rowid();
            for (ord, condition) in rule.conditions.iter().enumerate() {
                self.tx.execute(
                    "INSERT INTO rule_condition (rule_id, ord, field, test, text) VALUES (?1, ?2, ?3, ?4, ?5)",
                    params![id, ord as i64, condition.field, condition.test, condition.text],
                )?;
            }
            let mut without_folder = false;
            for (ord, (kind, mailbox)) in content.actions.iter().enumerate() {
                without_folder |= mailbox.is_none() && RuleActionKind::parse(kind)?.takes_mailbox();
                self.tx.execute(
                    "INSERT INTO rule_action (rule_id, ord, kind, mailbox_id) VALUES (?1, ?2, ?3, ?4)",
                    params![id, ord as i64, kind, mailbox],
                )?;
            }
            if !key.is_empty() && !rule.revision.is_empty() && !rule.is_partial && self.has_folders(account, rule)? {
                // The parts are the same, so the same backup can give them again.
                self.tx.execute("UPDATE rule SET revision = ?2 WHERE id = ?1", params![id, rule.revision])?;
            }
            self.report.added.rules += 1;
            self.report.rules_switched_off += usize::from(clash && rule.enabled);
            self.report.rules_without_folder += usize::from(without_folder);
        }
        Ok(())
    }

    /// Whether an account has every folder a rule names, by that very name.
    fn has_folders(&self, account: AccountId, rule: &RuleData) -> Result<bool> {
        for folder in rule.actions.iter().filter_map(|action| action.mailbox.as_ref()) {
            let sql = "SELECT id FROM mailbox WHERE account_id = ?1 AND name = ?2";
            if self.ids(sql, params![account.0, folder.name])?.is_empty() {
                return Ok(false);
            }
        }
        Ok(true)
    }

    /// The names and contents of an account's rules.
    fn known_rules(&self, account: AccountId) -> Result<Vec<(String, RuleContent)>> {
        let mut stmt = self.tx.prepare("SELECT id, name, match_mode FROM rule WHERE account_id = ?1")?;
        let rules = stmt
            .query_map([account.0], |row| Ok((row.get::<_, i64>(0)?, row.get(1)?, row.get(2)?)))?
            .collect::<rusqlite::Result<Vec<(i64, String, String)>>>()?;
        let mut conditions =
            self.tx.prepare("SELECT field, test, text FROM rule_condition WHERE rule_id = ?1 ORDER BY ord")?;
        let mut actions =
            self.tx.prepare("SELECT kind, mailbox_id FROM rule_action WHERE rule_id = ?1 ORDER BY ord")?;
        let mut known = Vec::with_capacity(rules.len());
        for (id, name, mode) in rules {
            let conditions = conditions
                .query_map([id], |row| {
                    Ok(RuleConditionData { field: row.get(0)?, test: row.get(1)?, text: row.get(2)? })
                })?
                .collect::<rusqlite::Result<_>>()?;
            let actions =
                actions.query_map([id], |row| Ok((row.get(0)?, row.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
            known.push((name, RuleContent { mode, conditions, actions }));
        }
        Ok(known)
    }
}
