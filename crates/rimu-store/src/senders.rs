//! The addresses an account can send from: its own address plus aliases.

use rusqlite::{params, OptionalExtension};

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
fn key(email: &str) -> String {
    rimu_model::mailbox_as_kept(email)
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
    /// Inputs: the account and the address a draft asks for, if any.
    pub fn sender_for(&self, account: AccountId, wanted: Option<&str>) -> Result<SenderAddress> {
        let all = self.sender_addresses(account)?;
        let wanted = wanted.map(key);
        let chosen = wanted.and_then(|wanted| all.iter().find(|address| key(&address.email) == wanted).cloned());
        match chosen {
            Some(address) => Ok(address),
            None => all.into_iter().find(|address| address.is_default).ok_or(StoreError::NotFound("account")),
        }
    }

    /// Add an alias to an account, or change the display name of an existing alias.
    ///
    /// Inputs: the account, the address and the name shown to recipients.
    /// Returns false (and changes nothing) when the address is the account's
    /// own; [`StoreError::NotFound`] if the account does not exist.
    pub fn add_sender_address(&self, account: AccountId, email: &str, display_name: &str) -> Result<bool> {
        self.write(|tx| {
            let main: Option<String> =
                tx.query_row("SELECT email FROM account WHERE id = ?1", [account.0], |row| row.get(0)).optional()?;
            let Some(main) = main else {
                return Err(StoreError::NotFound("account"));
            };
            if key(&main) == key(email) || key(email).is_empty() {
                return Ok(false);
            }
            tx.execute(
                "INSERT INTO account_address (account_id, email, display_name) VALUES (?1, ?2, ?3)
                 ON CONFLICT (account_id, email) DO UPDATE SET display_name = excluded.display_name",
                params![account.0, key(email), display_name.trim()],
            )?;
            Ok(true)
        })
    }

    /// Remove an alias; if it was the default, the account's own address
    /// becomes the default again.
    ///
    /// Inputs: the account and the address. Returns whether an alias was
    /// removed (the account's own address never is).
    pub fn remove_sender_address(&self, account: AccountId, email: &str) -> Result<bool> {
        self.write(|tx| {
            let removed = tx.execute(
                "DELETE FROM account_address WHERE account_id = ?1 AND email = ?2",
                params![account.0, key(email)],
            )? > 0;
            if removed {
                tx.execute(
                    "UPDATE account SET default_from = NULL WHERE id = ?1 AND default_from = ?2",
                    params![account.0, key(email)],
                )?;
            }
            Ok(removed)
        })
    }

    /// Choose the address new mail is sent from.
    ///
    /// Inputs: the account and one of its sender addresses. Returns
    /// [`StoreError::NotFound`] when the account does not have that address.
    pub fn set_default_sender(&self, account: AccountId, email: &str) -> Result<()> {
        self.write(|tx| {
            let main: Option<String> =
                tx.query_row("SELECT email FROM account WHERE id = ?1", [account.0], |row| row.get(0)).optional()?;
            let Some(main) = main else {
                return Err(StoreError::NotFound("account"));
            };
            if key(&main) == key(email) {
                tx.execute("UPDATE account SET default_from = NULL WHERE id = ?1", [account.0])?;
                return Ok(());
            }
            let known: bool = tx.query_row(
                "SELECT EXISTS (SELECT 1 FROM account_address WHERE account_id = ?1 AND email = ?2)",
                params![account.0, key(email)],
                |row| row.get(0),
            )?;
            if !known {
                return Err(StoreError::NotFound("sender address"));
            }
            tx.execute("UPDATE account SET default_from = ?2 WHERE id = ?1", params![account.0, key(email)])?;
            Ok(())
        })
    }
}
