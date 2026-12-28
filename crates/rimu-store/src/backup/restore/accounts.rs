//! Putting accounts back, with their sender addresses and folders.

use rusqlite::{params, OptionalExtension};

use super::super::data::{AccountData, MailboxData, ServerData};
use super::{count, AccountToSignIn, Origin, Restore};
use crate::accounts::{next_account_id, upsert_listed};
use crate::error::Result;
use crate::imap_security::ImapSecurity;
use crate::types::{AccountId, MailboxId, MailboxRole};

impl Restore<'_> {
    /// Add an account, or what an account the store has is missing.
    pub(super) fn account(&mut self, source: &AccountData) -> Result<()> {
        let (account, is_new) = match self.find_account(&source.email)? {
            Some(account) => {
                self.report.already_there.accounts += 1;
                (account, false)
            }
            None => (self.add_account(source)?, true),
        };
        self.fill_in(account, source, is_new)?;
        self.aliases(account, source)?;
        let no_mailboxes: bool = self.tx.query_row(
            "SELECT NOT EXISTS (SELECT 1 FROM mailbox WHERE account_id = ?1)",
            [account.0],
            |row| row.get(0),
        )?;
        if no_mailboxes {
            // So rules find their folders before the first sync, which takes
            // these rows over and drops those the server no longer has.
            for mailbox in &source.mailboxes {
                self.add_mailbox(account, mailbox)?;
            }
        }
        self.rules(account, &source.rules)?;
        self.snoozes(account, &source.snoozes)?;
        self.invite_answers(account, &source.invite_answers)?;
        for draft in &source.drafts {
            self.draft(account, draft)?;
        }
        for message in &source.outbox {
            self.outbox_message(account, message)?;
        }
        Ok(())
    }

    /// The account with an address, in any spelling of it.
    fn find_account(&self, email: &str) -> Result<Option<AccountId>> {
        let mut stmt = self.tx.prepare_cached("SELECT id, email FROM account ORDER BY id")?;
        let accounts = stmt
            .query_map([], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let wanted = rimu_model::mailbox_key(email);
        let found = accounts.into_iter().find(|(_, email)| rimu_model::mailbox_key(email) == wanted);
        Ok(found.map(|(id, _)| AccountId(id)))
    }

    /// Insert an account's row. Returns its id.
    fn add_account(&mut self, source: &AccountData) -> Result<AccountId> {
        let fresh = next_account_id(self.tx)?;
        let server = |server: &Option<ServerData>| server.as_ref().map(|server| (server.host.clone(), server.port));
        let security = source.imap_security.as_deref().and_then(ImapSecurity::parse).unwrap_or_default();
        let (id, imap, smtp) = match self.origin {
            Origin::Own => (fresh.max(source.id), server(&source.imap), server(&source.smtp)),
            Origin::ChosenFile => (fresh, None, None),
        };
        self.tx.execute(
            "INSERT INTO account (id, email, display_name, username, auth, imap_host, imap_port, imap_security,
                                  smtp_host, smtp_port)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
            params![
                id,
                source.email,
                source.display_name,
                source.username,
                source.auth,
                imap.as_ref().map(|(host, _)| host),
                imap.as_ref().map(|(_, port)| port),
                if imap.is_some() { security } else { ImapSecurity::default() }.as_str(),
                smtp.as_ref().map(|(host, _)| host),
                smtp.as_ref().map(|(_, port)| port),
            ],
        )?;
        self.report.added.accounts += 1;
        match self.origin {
            Origin::Own => {}
            Origin::ChosenFile => self.report.accounts_to_sign_in.push(AccountToSignIn {
                id: AccountId(id),
                email: source.email.clone(),
                imap: server(&source.imap),
                imap_security: security,
                smtp: server(&source.smtp),
            }),
        }
        Ok(AccountId(id))
    }

    /// Fill an account's empty names and its empty signature.
    ///
    /// The switches of the signature and the way of signing outgoing mail
    /// come with a new account only: an account in use has them as the user
    /// wants them.
    fn fill_in(&mut self, account: AccountId, source: &AccountData, is_new: bool) -> Result<()> {
        self.tx.execute(
            "UPDATE account SET display_name = CASE WHEN trim(display_name) = '' THEN ?2 ELSE display_name END,
                                label = CASE WHEN trim(label) = '' THEN ?3 ELSE label END WHERE id = ?1",
            params![account.0, source.display_name, source.label],
        )?;
        if !source.signature.trim().is_empty() {
            let filled = self.tx.execute(
                "UPDATE account SET signature = ?2 WHERE id = ?1 AND trim(signature) = ''",
                params![account.0, source.signature],
            )?;
            count(filled > 0, &mut self.report.added.signatures, &mut self.report.already_there.signatures);
        }
        if is_new {
            self.tx.execute(
                "UPDATE account SET signature_on_new = ?2, signature_on_replies = ?3, signature_on_forwards = ?4,
                                    signature_at_end = ?5, sign_outgoing = ?6 WHERE id = ?1",
                params![
                    account.0,
                    source.signature_on_new,
                    source.signature_on_replies,
                    source.signature_on_forwards,
                    source.signature_at_end,
                    source.sign_outgoing
                ],
            )?;
        }
        Ok(())
    }

    /// Add an account's sender addresses, and its default one when it has none.
    fn aliases(&mut self, account: AccountId, source: &AccountData) -> Result<()> {
        for alias in &source.aliases {
            if rimu_model::mailbox_key(&alias.email) == rimu_model::mailbox_key(&source.email) {
                continue;
            }
            let there = crate::senders::stored_alias(self.tx, account, &alias.email)?.is_some();
            if !there {
                self.tx.execute(
                    "INSERT INTO account_address (account_id, email, display_name) VALUES (?1, ?2, ?3)",
                    params![account.0, crate::senders::key(&alias.email), alias.display_name],
                )?;
                crate::addresses::became_own(self.tx, account, &alias.email)?;
            }
            count(!there, &mut self.report.added.aliases, &mut self.report.already_there.aliases);
        }
        if let Some(default) = &source.default_from {
            if let Some(default) = crate::senders::stored_alias(self.tx, account, default)? {
                let is_new = self.report.accounts_to_sign_in.iter().any(|added| added.id == account);
                if is_new || self.origin == Origin::Own {
                    self.tx
                        .execute("UPDATE account SET default_from = ?2 WHERE id = ?1", params![account.0, default])?;
                }
            }
        }
        Ok(())
    }

    /// Insert a mailbox no sync has seen. Returns its id.
    fn add_mailbox(&self, account: AccountId, mailbox: &MailboxData) -> Result<MailboxId> {
        let role = mailbox.role.as_deref().map(MailboxRole::parse).transpose()?;
        let delimiter = mailbox.delimiter.as_deref().and_then(|text| text.chars().next());
        upsert_listed(self.tx, account, &mailbox.name, role, delimiter)
    }

    /// The account's mailbox a rule names: by its server name, else the one
    /// with the same role (an archive is called something else elsewhere).
    pub(super) fn find_mailbox(&self, account: AccountId, wanted: &MailboxData) -> Result<Option<i64>> {
        let find = |column: &str, value: &str| -> Result<Option<i64>> {
            let sql = format!("SELECT id FROM mailbox WHERE account_id = ?1 AND {column} = ?2 ORDER BY id LIMIT 1");
            Ok(self.tx.query_row(&sql, params![account.0, value], |row| row.get(0)).optional()?)
        };
        match (find("name", &wanted.name)?, &wanted.role) {
            (Some(id), _) => Ok(Some(id)),
            (None, Some(role)) => find("role", role),
            (None, None) => Ok(None),
        }
    }
}
