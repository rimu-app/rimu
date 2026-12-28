//! The addresses an account can send from: its own address plus aliases.

use rusqlite::{params, OptionalExtension};

use crate::addresses::became_own;
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::types::AccountId;

/// One address an account can send from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SenderAddress {
    /// The address, as it is written into `From`.
    pub email: String,
    /// The name shown to recipients; may be empty.
    pub display_name: String,
    /// Whether this is the account's own address (it cannot be removed).
    pub is_main: bool,
    /// Whether new mail is sent from this address.
    pub is_default: bool,
}

/// The key an address is stored and compared by: trimmed, the domain
/// lower-cased, the local part lower-cased when it is ASCII and kept as
/// typed when it is not (see [`rimu_model::mailbox_as_kept`]; `Rémi@`
/// and `rémi@` are two mailboxes).
pub(crate) fn key(email: &str) -> String {
    rimu_model::mailbox_as_kept(email)
}

/// Whether two addresses are one mailbox ([`rimu_model::mailbox_key`]):
/// `bücher.example` and `xn--bcher-kva.example` are one domain, `Rémi@`
/// and `rémi@` two mailboxes.
///
/// Inputs: the two addresses, in any spelling. Returns whether they are
/// the same mailbox.
fn same_mailbox(one: &str, other: &str) -> bool {
    rimu_model::mailbox_key(one) == rimu_model::mailbox_key(other)
}

/// The alias of an account that is a given mailbox, as it is stored.
///
/// Inputs: the transaction, the account and an address in any spelling
/// of the mailbox. An alias stored exactly as asked comes first, so
/// that in a store that still holds one mailbox twice (see
/// [`reconcile_equivalent_aliases`]) an edit or a removal reaches the
/// row it names. Returns the stored spelling, or `None` when the
/// account has no such alias.
pub(crate) fn stored_alias(tx: &rusqlite::Transaction<'_>, account: AccountId, email: &str) -> Result<Option<String>> {
    let mut stmt = tx.prepare_cached("SELECT email FROM account_address WHERE account_id = ?1 ORDER BY email")?;
    let aliases = stmt.query_map([account.0], |row| row.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
    let exact = key(email);
    if aliases.contains(&exact) {
        return Ok(Some(exact));
    }
    Ok(aliases.into_iter().find(|alias| same_mailbox(alias, email)))
}

/// Make one alias of every mailbox an account has twice, once when the
/// store is opened.
///
/// Input: the connection, before the store is used. Versions before
/// mailboxes were compared as such could hold `rémi@bücher.example` and
/// `rémi@xn--bcher-kva.example` as two aliases of one account, or an
/// alias that is the account's own address spelled the other way. Of
/// such a group the alias that is the account's default is kept, with
/// its display name; without one, the first by address. The others are
/// deleted. An alias that is the account's own address is deleted, and
/// if it was the default the own address is the default again (it is
/// the same mailbox) and takes the alias's display name, also an empty
/// one: mail went out under that name, or without a name, by default,
/// and still does.
/// Returns how many aliases were deleted; nothing changes in a store
/// without such rows.
pub(crate) fn reconcile_equivalent_aliases(conn: &mut rusqlite::Connection) -> rusqlite::Result<usize> {
    let tx = conn.transaction()?;
    let rows: Vec<(i64, String, Option<String>, String, String)> = {
        let mut stmt = tx.prepare(
            "SELECT account.id, account.email, account.default_from, account_address.email,
                    account_address.display_name
             FROM account_address JOIN account ON account.id = account_address.account_id
             ORDER BY account.id, account_address.email",
        )?;
        let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?)))?;
        rows.collect::<rusqlite::Result<Vec<_>>>()?
    };
    // For each account and mailbox, the alias that stays.
    let mut kept: Vec<(i64, String, String)> = Vec::new();
    let mut deleted = 0usize;
    for (account, main, default_from, alias, name) in &rows {
        let mailbox = rimu_model::mailbox_key(alias);
        let is_default = default_from.as_deref() == Some(alias.as_str());
        if mailbox == rimu_model::mailbox_key(main) {
            // The account's own address: the alias goes.
            tx.execute("DELETE FROM account_address WHERE account_id = ?1 AND email = ?2", params![account, alias])?;
            if is_default {
                tx.execute("UPDATE account SET default_from = NULL WHERE id = ?1", [account])?;
                // The default sender's name goes with it; an empty one
                // too, which is the choice to send without a name.
                tx.execute("UPDATE account SET display_name = ?2 WHERE id = ?1", params![account, name.trim()])?;
            }
            deleted += 1;
            continue;
        }
        let known = kept.iter_mut().find(|(owner, known, _)| owner == account && *known == mailbox);
        let gone = match known {
            None => {
                kept.push((*account, mailbox, alias.clone()));
                continue;
            }
            // The default is the one that stays.
            Some((_, _, staying)) if is_default => std::mem::replace(staying, alias.clone()),
            Some(_) => alias.clone(),
        };
        tx.execute("DELETE FROM account_address WHERE account_id = ?1 AND email = ?2", params![account, gone])?;
        deleted += 1;
    }
    tx.commit()?;
    Ok(deleted)
}

impl Store {
    /// The addresses an account can send from: its own address first, then
    /// its aliases by address. Exactly one is the default.
    ///
    /// Input: the account. Returns [`StoreError::NotFound`] if it does not exist.
    pub fn sender_addresses(&self, account: AccountId) -> Result<Vec<SenderAddress>> {
        self.read(|conn| {
            let main: Option<(String, String, Option<String>)> = conn
                .query_row("SELECT email, display_name, default_from FROM account WHERE id = ?1", [account.0], |row| {
                    Ok((row.get(0)?, row.get(1)?, row.get(2)?))
                })
                .optional()?;
            let Some((email, display_name, default_from)) = main else {
                return Err(StoreError::NotFound("account"));
            };
            let mut stmt = conn.prepare_cached(
                "SELECT email, display_name FROM account_address WHERE account_id = ?1 ORDER BY email",
            )?;
            let aliases = stmt
                .query_map([account.0], |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            // A default that no longer names an alias falls back to the main address.
            let default = default_from.filter(|wanted| aliases.iter().any(|(alias, _)| alias == wanted));
            let mut all = vec![SenderAddress { email, display_name, is_main: true, is_default: default.is_none() }];
            all.extend(aliases.into_iter().map(|(email, display_name)| SenderAddress {
                is_default: default.as_deref() == Some(email.as_str()),
                email,
                display_name,
                is_main: false,
            }));
            Ok(all)
        })
    }

    /// The address to send from: the wanted one if the account has it,
    /// otherwise the account's default.
    ///
    /// Inputs: the account and the address a draft asks for, if any, in
    /// any spelling of the mailbox (the domain in its own letters or as
    /// A-labels). Returns the address as the account has it stored.
    pub fn sender_for(&self, account: AccountId, wanted: Option<&str>) -> Result<SenderAddress> {
        let all = self.sender_addresses(account)?;
        // The address stored exactly as asked first, then its mailbox in
        // another spelling.
        let chosen = wanted.and_then(|wanted| {
            let exact = all.iter().find(|address| address.email == key(wanted));
            exact.or_else(|| all.iter().find(|address| same_mailbox(&address.email, wanted))).cloned()
        });
        match chosen {
            Some(address) => Ok(address),
            None => all.into_iter().find(|address| address.is_default).ok_or(StoreError::NotFound("account")),
        }
    }

    /// Add an alias to an account, or change the display name of an existing alias.
    ///
    /// Inputs: the account, the address and the name shown to recipients.
    /// An address that is the mailbox of an alias the account has (the
    /// same domain spelled the other way) is that alias: its name
    /// changes and its stored spelling stays. Mail that came from it so far is
    /// counted again as sent (`addresses::became_own`). Returns false (and changes
    /// nothing) when the address is the account's own;
    /// [`StoreError::NotFound`] if the account does not exist.
    pub fn add_sender_address(&self, account: AccountId, email: &str, display_name: &str) -> Result<bool> {
        self.write(|tx| {
            let main: Option<String> =
                tx.query_row("SELECT email FROM account WHERE id = ?1", [account.0], |row| row.get(0)).optional()?;
            let Some(main) = main else {
                return Err(StoreError::NotFound("account"));
            };
            if same_mailbox(&main, email) || key(email).is_empty() {
                return Ok(false);
            }
            let email = stored_alias(tx, account, email)?.unwrap_or_else(|| key(email));
            tx.execute(
                "INSERT INTO account_address (account_id, email, display_name) VALUES (?1, ?2, ?3)
                 ON CONFLICT (account_id, email) DO UPDATE SET display_name = excluded.display_name",
                params![account.0, email, display_name.trim()],
            )?;
            became_own(tx, account, &email)?;
            Ok(true)
        })
    }

    /// Remove an alias; if it was the default, the account's own address
    /// becomes the default again.
    ///
    /// Inputs: the account and the address, in any spelling of the
    /// mailbox. Returns the alias as it was stored, for
    /// [`Store::restore_sender_address`], or `None` when there was none (the
    /// account's own address is never removed).
    pub fn remove_sender_address(&self, account: AccountId, email: &str) -> Result<Option<SenderAddress>> {
        self.write(|tx| {
            let Some(email) = stored_alias(tx, account, email)? else {
                return Ok(None);
            };
            let display_name = tx.query_row(
                "DELETE FROM account_address WHERE account_id = ?1 AND email = ?2 RETURNING display_name",
                params![account.0, email],
                |row| row.get(0),
            )?;
            let is_default = tx.execute(
                "UPDATE account SET default_from = NULL WHERE id = ?1 AND default_from = ?2",
                params![account.0, email],
            )? > 0;
            Ok(Some(SenderAddress { email, display_name, is_main: false, is_default }))
        })
    }

    /// Bring a removed alias back as it was, all of it or nothing. If it was
    /// the default it is that again, unless another alias was made the
    /// default since.
    ///
    /// Inputs: the account and what [`Store::remove_sender_address`]
    /// returned. An address the account has again already stays as it is.
    /// Returns [`StoreError::NotFound`] if the account does not exist.
    pub fn restore_sender_address(&self, account: AccountId, removed: &SenderAddress) -> Result<()> {
        self.write(|tx| {
            let main: Option<String> =
                tx.query_row("SELECT email FROM account WHERE id = ?1", [account.0], |row| row.get(0)).optional()?;
            let main = main.ok_or(StoreError::NotFound("account"))?;
            if same_mailbox(&main, &removed.email) || stored_alias(tx, account, &removed.email)?.is_some() {
                return Ok(());
            }
            tx.execute(
                "INSERT INTO account_address (account_id, email, display_name) VALUES (?1, ?2, ?3)",
                params![account.0, removed.email, removed.display_name],
            )?;
            became_own(tx, account, &removed.email)?;
            if removed.is_default {
                tx.execute(
                    "UPDATE account SET default_from = ?2 WHERE id = ?1 AND default_from IS NULL",
                    params![account.0, removed.email],
                )?;
            }
            Ok(())
        })
    }

    /// Choose the address new mail is sent from.
    ///
    /// Inputs: the account and one of its sender addresses, in any
    /// spelling of the mailbox. Returns [`StoreError::NotFound`] when the
    /// account does not have that address.
    pub fn set_default_sender(&self, account: AccountId, email: &str) -> Result<()> {
        self.write(|tx| {
            let main: Option<String> =
                tx.query_row("SELECT email FROM account WHERE id = ?1", [account.0], |row| row.get(0)).optional()?;
            let Some(main) = main else {
                return Err(StoreError::NotFound("account"));
            };
            if same_mailbox(&main, email) {
                tx.execute("UPDATE account SET default_from = NULL WHERE id = ?1", [account.0])?;
                return Ok(());
            }
            let Some(email) = stored_alias(tx, account, email)? else {
                return Err(StoreError::NotFound("sender address"));
            };
            tx.execute("UPDATE account SET default_from = ?2 WHERE id = ?1", params![account.0, email])?;
            Ok(())
        })
    }
}
