//! The address book built from mail history, for recipient autocomplete and
//! the details of a contact.

use rimu_model::ParsedMessage;
use rusqlite::{params, Transaction};

use crate::db::Store;
use crate::error::Result;
use crate::types::AccountId;

/// Candidates fetched from the database before ranking.
const CANDIDATE_LIMIT: usize = 500;
/// Days after which a contact's weight has halved.
const HALF_LIFE_DAYS: f64 = 180.0;
/// How much more a message the user sent counts than one they received.
const SENT_WEIGHT: f64 = 4.0;

/// One autocomplete suggestion.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AddressSuggestion {
    /// Display name, if one was ever seen.
    pub name: Option<String>,
    /// E-mail address, lower-cased.
    pub email: String,
    /// Messages the user sent to this address.
    pub sent: u32,
    /// Messages received from this address.
    pub received: u32,
}

/// What the address book holds about one address, over all accounts.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Contact {
    /// Display name, if one was ever seen; the one of the account that saw the address last.
    pub name: Option<String>,
    /// Messages received from this address.
    pub received: u32,
    /// Messages the user sent to this address.
    pub sent: u32,
    /// Date of the newest of them, Unix seconds; `None` when none had a date.
    pub last_message: Option<i64>,
}

/// Count the people of one new message in the address book.
///
/// Inputs: the transaction, the owning account and the parsed message. If the
/// user wrote the message, its recipients count as "sent to"; otherwise its
/// sender counts as "received from". Returns an error if a statement fails.
pub(crate) fn record_addresses(tx: &Transaction<'_>, account: AccountId, parsed: &ParsedMessage) -> Result<()> {
    let me: String = tx.query_row("SELECT lower(email) FROM account WHERE id = ?1", [account.0], |row| row.get(0))?;
    let is_me = |email: &str| email.eq_ignore_ascii_case(&me);
    let from_me = parsed.from.iter().any(|a| a.email.as_deref().is_some_and(is_me));
    let date = parsed.date.unwrap_or(0);
    let people = if from_me {
        parsed.to.iter().chain(&parsed.cc).chain(&parsed.bcc).collect::<Vec<_>>()
    } else {
        parsed.from.iter().collect()
    };
    let (received, sent) = if from_me { (0, 1) } else { (1, 0) };
    let mut stmt = tx.prepare_cached(
        "INSERT INTO address (account_id, email, name, received, sent, last_seen) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
         ON CONFLICT (account_id, email) DO UPDATE SET
             received = received + excluded.received,
             sent = sent + excluded.sent,
             name = CASE WHEN excluded.name IS NOT NULL AND excluded.last_seen >= last_seen THEN excluded.name
                         ELSE coalesce(name, excluded.name) END,
             last_seen = max(last_seen, excluded.last_seen)",
    )?;
    for person in people {
        let Some(email) = person.email.as_deref() else { continue };
        if is_me(email) {
            continue;
        }
        stmt.execute(params![account.0, email.to_lowercase(), person.name, received, sent, date])?;
    }
    Ok(())
}

impl Store {
    /// Suggest recipients for what the user has typed.
    ///
    /// Inputs: the typed text (matched against the start of the address, of
    /// its domain, and of any word of the name, ignoring case), the maximum
    /// number of suggestions and the current time in Unix seconds. People
    /// the user writes to often and recently come first: each contact's
    /// weight is its sent count (times four) plus its received count, halved
    /// for every 180 days since it was last seen. Returns the suggestions,
    /// best first; an empty query returns the overall best contacts.
    pub fn suggest_addresses(&self, query: &str, limit: usize, now: i64) -> Result<Vec<AddressSuggestion>> {
        let needle = query.trim().to_lowercase().replace('\\', "\\\\").replace('%', "\\%").replace('_', "\\_");
        let rows: Vec<(AddressSuggestion, i64)> = self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT name, email, sent, received, last_seen FROM address
                 WHERE email LIKE ?1 || '%' ESCAPE '\\'
                    OR email LIKE '%@' || ?1 || '%' ESCAPE '\\'
                    OR lower(name) LIKE ?1 || '%' ESCAPE '\\'
                    OR lower(name) LIKE '% ' || ?1 || '%' ESCAPE '\\'
                 ORDER BY sent DESC, last_seen DESC
                 LIMIT ?2",
            )?;
            let rows = stmt
                .query_map(params![needle, CANDIDATE_LIMIT as i64], |row| {
                    Ok((
                        AddressSuggestion {
                            name: row.get(0)?,
                            email: row.get(1)?,
                            sent: row.get(2)?,
                            received: row.get(3)?,
                        },
                        row.get::<_, i64>(4)?,
                    ))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })?;
        let mut scored: Vec<(f64, AddressSuggestion)> = rows
            .into_iter()
            .map(|(suggestion, last_seen)| {
                let age_days = (now - last_seen).max(0) as f64 / 86_400.0;
                let weight = f64::from(suggestion.sent) * SENT_WEIGHT + f64::from(suggestion.received);
                (weight * 0.5f64.powf(age_days / HALF_LIFE_DAYS), suggestion)
            })
            .collect();
        scored.sort_by(|a, b| b.0.total_cmp(&a.0).then_with(|| a.1.email.cmp(&b.1.email)));
        // The same person may appear under several accounts; show each address once.
        let mut seen = std::collections::HashSet::new();
        Ok(scored.into_iter().map(|(_, s)| s).filter(|s| seen.insert(s.email.clone())).take(limit).collect())
    }

    /// What the address book holds about an address.
    ///
    /// Input: the address, in any letter case. Mail counted for it stays
    /// counted when it is deleted. Returns `None` for an address that never
    /// wrote to the user and was never written to.
    pub fn contact(&self, email: &str) -> Result<Option<Contact>> {
        let email = email.trim().to_lowercase();
        let rows: Vec<(Option<String>, u32, u32, i64)> = self.read(|conn| {
            // By account too: the table's key begins with it.
            let mut stmt = conn.prepare_cached(
                "SELECT name, received, sent, last_seen FROM address
                 WHERE account_id IN (SELECT id FROM account) AND email = ?1
                 ORDER BY last_seen DESC",
            )?;
            let rows = stmt
                .query_map([&email], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })?;
        let Some(&(_, _, _, last_seen)) = rows.first() else { return Ok(None) };
        Ok(Some(Contact {
            received: rows.iter().map(|row| row.1).sum(),
            sent: rows.iter().map(|row| row.2).sum(),
            last_message: Some(last_seen).filter(|date| *date > 0),
            name: rows.into_iter().find_map(|row| row.0),
        }))
    }

    /// Whether the address book has any entries.
    pub fn has_addresses(&self) -> Result<bool> {
        self.read(|conn| Ok(conn.query_row("SELECT EXISTS (SELECT 1 FROM address)", [], |row| row.get(0))?))
    }

    /// Count the people of an already stored message in the address book.
    ///
    /// Inputs: the owning account and the parsed message. Used to build the
    /// address book for mail stored before the address book existed.
    pub fn record_message_addresses(&self, account: AccountId, parsed: &ParsedMessage) -> Result<()> {
        self.write(|tx| record_addresses(tx, account, parsed))
    }

    /// Ids of every stored message, ascending.
    pub fn all_message_ids(&self) -> Result<Vec<rimu_model::DocId>> {
        self.read(|conn| {
            let mut stmt = conn.prepare("SELECT id FROM message ORDER BY id")?;
            let rows = stmt
                .query_map([], |row| row.get::<_, i64>(0).map(|id| id as rimu_model::DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }
}
