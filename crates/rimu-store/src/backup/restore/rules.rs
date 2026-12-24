//! Putting mail rules back.

use rusqlite::params;

use super::super::data::{RuleConditionData, RuleData};
use super::super::snapshot::tables;
use super::Restore;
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
    /// Add rules after the account's own. An equal rule is left alone,
    /// switched on or not; one that shares only its name with another is
    /// added switched off, so mail is never sorted twice unasked.
    pub(super) fn rules(&mut self, account: AccountId, rules: &[RuleData]) -> Result<()> {
        let mut known = self.known_rules(account)?;
        let parts_were_missing =
            [tables::RULE_CONDITION, tables::RULE_ACTION].iter().any(|table| self.incomplete.contains(table.name));
        for rule in rules {
            let mut actions = Vec::with_capacity(rule.actions.len());
            for action in &rule.actions {
                let mailbox = match &action.mailbox {
                    Some(mailbox) => self.find_mailbox(account, mailbox)?,
                    None => None,
                };
                actions.push((action.kind.clone(), mailbox));
            }
            let content = RuleContent { mode: rule.match_mode.clone(), conditions: rule.conditions.clone(), actions };
            if known.iter().any(|(name, other)| *name == rule.name && *other == content) {
                self.report.already_there.rules += 1;
                if rule.enabled && parts_were_missing {
                    // It was salvaged switched off, for a part might have been
                    // missing; the backup shows that it is whole.
                    self.tx.execute(
                        "UPDATE rule SET enabled = 1 WHERE account_id = ?1 AND name = ?2",
                        params![account.0, rule.name],
                    )?;
                }
                continue;
            }
            let clash = known.iter().any(|(name, _)| name.to_lowercase() == rule.name.to_lowercase());
            self.tx.execute(
                "INSERT INTO rule (account_id, name, enabled, match_mode, position)
                 VALUES (?1, ?2, ?3, ?4, (SELECT coalesce(max(position), 0) + 1 FROM rule WHERE account_id = ?1))",
                params![account.0, rule.name, rule.enabled && !clash, rule.match_mode],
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
            known.push((rule.name.clone(), content));
            self.report.added.rules += 1;
            self.report.rules_switched_off += usize::from(clash && rule.enabled);
            self.report.rules_without_folder += usize::from(without_folder);
        }
        Ok(())
    }

    /// The names and contents of an account's rules.
    fn known_rules(&self, account: AccountId) -> Result<Vec<(String, RuleContent)>> {
        let mut stmt = self.tx.prepare("SELECT id, name, match_mode FROM rule WHERE account_id = ?1")?;
        let rules = stmt
            .query_map([account.0], |row| Ok((row.get::<_, i64>(0)?, row.get(1)?, row.get(2)?)))?
            .collect::<rusqlite::Result<Vec<(i64, String, String)>>>()?;
        let mut conditions =
            self.tx.prepare("SELECT field, test, text FROM rule_condition WHERE rule_id = ?1 ORDER BY ord")?;
        let mut actions = self.tx.prepare("SELECT kind, mailbox_id FROM rule_action WHERE rule_id = ?1 ORDER BY ord")?;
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
