//! The address book built from mail history, for recipient autocomplete and
//! the details of a contact.

use std::collections::HashSet;

use rimu_model::{mailbox_key, Address, DocId, ParsedMessage};
use rusqlite::{params, OptionalExtension, Transaction};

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
    /// E-mail address, as mail has it.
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

/// How the people of a message are counted (`message.counted`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Counted {
    /// Not at all: a draft, or stored before messages were counted one by one.
    Not,
    /// Its authors, as mail received.
    Received,
    /// The recipients it names, as mail sent.
    Sent,
    /// Everybody it was delivered to from here, blind copies included, as mail sent.
    Delivered,
}

impl Counted {
    /// The value stored for it.
    fn as_i64(self) -> i64 {
        match self {
            Counted::Not => 0,
            Counted::Received => 1,
            Counted::Sent => 2,
            Counted::Delivered => 3,
        }
    }

    /// Store it for a message.
    ///
    /// Inputs: the transaction and the message.
    fn store(self, tx: &Transaction<'_>, message: i64) -> Result<()> {
        tx.prepare_cached("UPDATE message SET counted = ?2 WHERE id = ?1")?.execute(params![message, self.as_i64()])?;
        Ok(())
    }
}

/// Whether a message `m` is to be counted: it is not yet, and one of its
/// copies is no draft (8 is `Flags::DRAFT`).
const COUNTABLE: &str = "m.counted = 0 AND EXISTS (
    SELECT 1 FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
    WHERE mm.message_id = m.id AND b.role IS NOT 'drafts' AND mm.flags & 8 = 0)";

/// The mailboxes an account sends from ([`mailbox_key`]): its own address and its aliases.
///
/// Inputs: the transaction and the account. Returns their keys.
fn own_mailboxes(tx: &Transaction<'_>, account: i64) -> Result<HashSet<String>> {
    let mut stmt = tx.prepare_cached(
        "SELECT email FROM account WHERE id = ?1 UNION ALL SELECT email FROM account_address WHERE account_id = ?1",
    )?;
    let rows = stmt.query_map([account], |row| row.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(rows.iter().map(|email| mailbox_key(email)).collect())
}

/// The mailboxes a list of people names, each once, without the account's own.
///
/// Inputs: the people and the account's own mailboxes. Returns the mailbox,
/// its first spelling and the first name it is given.
fn distinct<'a>(
    people: impl Iterator<Item = &'a Address>,
    own: &HashSet<String>,
) -> Vec<(String, &'a str, Option<&'a str>)> {
    let mut met: Vec<(String, &str, Option<&str>)> = Vec::new();
    for person in people {
        let Some(email) = person.email.as_deref() else { continue };
        let mailbox = mailbox_key(email);
        if own.contains(&mailbox) {
            continue;
        }
        match met.iter_mut().find(|(known, _, _)| *known == mailbox) {
            Some((_, _, name)) => *name = name.or(person.name.as_deref()),
            None => met.push((mailbox, email, person.name.as_deref())),
        }
    }
    met
}

/// Everybody a message names as a recipient.
fn recipients(parsed: &ParsedMessage) -> impl Iterator<Item = &Address> {
    parsed.to.iter().chain(&parsed.cc).chain(&parsed.bcc)
}

/// Add one message to what is counted for some mailboxes.
///
/// Inputs: the transaction, the account, the mailboxes ([`distinct`]), whether
/// the user sent it (otherwise it was received) and its date.
fn credit(
    tx: &Transaction<'_>,
    account: i64,
    people: &[(String, &str, Option<&str>)],
    sent: bool,
    date: Option<i64>,
) -> Result<()> {
    let mut stmt = tx.prepare_cached(
        "INSERT INTO address (account_id, mailbox, email, lowered, name, received, sent, last_seen)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
         ON CONFLICT (account_id, mailbox) DO UPDATE SET
             received = received + excluded.received,
             sent = sent + excluded.sent,
             name = CASE WHEN excluded.name IS NOT NULL AND excluded.last_seen >= last_seen THEN excluded.name
                         ELSE coalesce(name, excluded.name) END,
             last_seen = max(last_seen, excluded.last_seen)",
    )?;
    for (mailbox, email, name) in people {
        stmt.execute(params![account, mailbox, email, email.to_lowercase(), name, !sent, sent, date.unwrap_or(0)])?;
    }
    Ok(())
}

/// Count the people of a stored message in the address book, once.
///
/// Inputs: the transaction, the message and its parsed form. If one of the
/// account's sender addresses wrote it, everybody it names as a recipient
/// counts as "sent to", in whichever fields and however often they are named;
/// otherwise its authors count as "received from". The account's own addresses
/// are not counted. A message that is counted already, that only exists as a
/// draft or that is unknown is passed over. Returns an error if a statement fails.
pub(crate) fn count_people(tx: &Transaction<'_>, message: i64, parsed: &ParsedMessage) -> Result<()> {
    let account: Option<i64> = tx
        .prepare_cached(&format!("SELECT m.account_id FROM message m WHERE m.id = ?1 AND {COUNTABLE}"))?
        .query_row([message], |row| row.get(0))
        .optional()?;
    let Some(account) = account else { return Ok(()) };
    let own = own_mailboxes(tx, account)?;
    if parsed.from.iter().any(|author| author.email.as_deref().is_some_and(|email| own.contains(&mailbox_key(email)))) {
        credit(tx, account, &distinct(recipients(parsed), &own), true, parsed.date)?;
        return Counted::Sent.store(tx, message);
    }
    let authors = distinct(parsed.from.iter(), &own);
    credit(tx, account, &authors, false, parsed.date)?;
    let listed = parsed.from.first().and_then(|author| author.email.as_deref()).map(mailbox_key);
    if authors.iter().any(|(mailbox, _, _)| Some(mailbox) != listed.as_ref()) {
        let mut stmt = tx.prepare_cached("INSERT INTO message_author (message_id, mailbox) VALUES (?1, ?2)")?;
        for (mailbox, _, _) in &authors {
            stmt.execute(params![message, mailbox])?;
        }
    }
    Counted::Received.store(tx, message)
}

/// Count a message sent from here for everybody it was delivered to.
///
/// Inputs: the transaction, the message, its parsed form and the recipients
/// of its outbox entry. The user sent it, whichever addresses are theirs by
/// now. Who is counted for it already, because the server's copy was stored
/// first, is not counted again. Does nothing the second time.
pub(crate) fn count_delivered(
    tx: &Transaction<'_>,
    message: i64,
    parsed: &ParsedMessage,
    envelope: &[Address],
) -> Result<()> {
    let (account, counted): (i64, i64) =
        tx.query_row("SELECT account_id, counted FROM message WHERE id = ?1", [message], |row| {
            Ok((row.get(0)?, row.get(1)?))
        })?;
    if counted == Counted::Delivered.as_i64() {
        return Ok(());
    }
    let own = own_mailboxes(tx, account)?;
    let mut people = distinct(recipients(parsed).chain(envelope), &own);
    if counted == Counted::Sent.as_i64() {
        let named: HashSet<String> =
            distinct(recipients(parsed), &own).into_iter().map(|(mailbox, _, _)| mailbox).collect();
        people.retain(|(mailbox, _, _)| !named.contains(mailbox));
    } else if counted == Counted::Received.as_i64() {
        take_back(tx, account, message, parsed.from.first().and_then(|author| author.email.as_deref()))?;
    }
    credit(tx, account, &people, true, parsed.date)?;
    Counted::Delivered.store(tx, message)
}

/// Take a received message away from the authors it is counted for.
///
/// Inputs: the transaction, the account, the message and the address its row
/// has or had. An address with no mail left leaves the address book.
fn take_back(tx: &Transaction<'_>, account: i64, message: i64, listed: Option<&str>) -> Result<()> {
    let mut authors = tx
        .prepare_cached("DELETE FROM message_author WHERE message_id = ?1 RETURNING mailbox")?
        .query_map([message], |row| row.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if authors.is_empty() {
        authors.extend(listed.map(mailbox_key));
    }
    for mailbox in authors {
        tx.prepare_cached(
            "UPDATE address SET received = received - 1 WHERE account_id = ?1 AND mailbox = ?2 AND received > 0",
        )?
        .execute(params![account, mailbox])?;
        forget_unused(tx, account, &mailbox)?;
    }
    Ok(())
}

/// Take a mailbox no mail is counted for out of the address book.
///
/// Inputs: the transaction, the account and the mailbox.
fn forget_unused(tx: &Transaction<'_>, account: i64, mailbox: &str) -> Result<()> {
    tx.prepare_cached("DELETE FROM address WHERE account_id = ?1 AND mailbox = ?2 AND received = 0 AND sent = 0")?
        .execute(params![account, mailbox])?;
    Ok(())
}

/// Count a message again whose sender's address was stored wrong.
///
/// Inputs: the transaction, the message, the address its row had and its
/// parsed form. The old address loses the mail it was counted for. A message
/// counted for its recipients stays as it is.
pub(crate) fn recount_sender(
    tx: &Transaction<'_>,
    message: i64,
    old: Option<&str>,
    parsed: &ParsedMessage,
) -> Result<()> {
    let (account, counted): (i64, i64) =
        tx.query_row("SELECT account_id, counted FROM message WHERE id = ?1", [message], |row| {
            Ok((row.get(0)?, row.get(1)?))
        })?;
    if counted == Counted::Received.as_i64() {
        take_back(tx, account, message, old)?;
        Counted::Not.store(tx, message)?;
    } else if let Some(old) = old {
        // Not counted since an upgrade, which kept the name.
        forget_unused(tx, account, &mailbox_key(old))?;
    }
    count_people(tx, message, parsed)
}

/// Take an address out of the address book that the account sends from now.
///
/// Inputs: the transaction, the account and the address. The mail it wrote,
/// alone or with others, is the user's own: it is taken back from its authors
/// and waits to be counted for its recipients ([`Store::uncounted_messages`]).
pub(crate) fn became_own(tx: &Transaction<'_>, account: AccountId, email: &str) -> Result<()> {
    let mailbox = mailbox_key(email);
    let known =
        tx.execute("DELETE FROM address WHERE account_id = ?1 AND mailbox = ?2", params![account.0, mailbox])?;
    if known == 0 {
        return Ok(());
    }
    let written_with_others = tx
        .prepare_cached(
            "SELECT m.id FROM message_author a JOIN message m ON m.id = a.message_id
             WHERE a.mailbox = ?2 AND m.account_id = ?1",
        )?
        .query_map(params![account.0, mailbox], |row| row.get::<_, i64>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for message in written_with_others {
        take_back(tx, account.0, message, None)?;
        Counted::Not.store(tx, message)?;
    }
    let received = Counted::Received.as_i64();
    let mut stmt = tx.prepare_cached(
        "SELECT DISTINCT from_email FROM message WHERE account_id = ?1 AND counted = ?2 AND from_email IS NOT NULL",
    )?;
    let senders = stmt
        .query_map(params![account.0, received], |row| row.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for sender in senders.iter().filter(|sender| mailbox_key(sender) == mailbox) {
        tx.execute(
            "UPDATE message SET counted = ?4 WHERE account_id = ?1 AND from_email = ?2 AND counted = ?3",
            params![account.0, sender, received, Counted::Not.as_i64()],
        )?;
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
        let rows: Vec<(AddressSuggestion, i64, String)> = self.read(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT name, email, sent, received, last_seen, mailbox FROM address
                 WHERE lowered LIKE ?1 || '%' ESCAPE '\\'
                    OR lowered LIKE '%@' || ?1 || '%' ESCAPE '\\'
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
                        row.get(4)?,
                        row.get(5)?,
                    ))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })?;
        let mut scored: Vec<(f64, AddressSuggestion, String)> = rows
            .into_iter()
            .map(|(suggestion, last_seen, mailbox)| {
                let age_days = (now - last_seen).max(0) as f64 / 86_400.0;
                let weight = f64::from(suggestion.sent) * SENT_WEIGHT + f64::from(suggestion.received);
                (weight * 0.5f64.powf(age_days / HALF_LIFE_DAYS), suggestion, mailbox)
            })
            .collect();
        scored.sort_by(|a, b| b.0.total_cmp(&a.0).then_with(|| a.1.email.cmp(&b.1.email)));
        // The same person may appear under several accounts; show each address once.
        let mut seen = HashSet::new();
        let first = scored.into_iter().filter(|(_, _, mailbox)| seen.insert(mailbox.clone()));
        Ok(first.map(|(_, suggestion, _)| suggestion).take(limit).collect())
    }

    /// What the address book holds about an address.
    ///
    /// Input: the address, in any spelling of the mailbox ([`mailbox_key`]).
    /// Mail counted for it stays counted when it is deleted. Returns `None` for
    /// an address no mail is counted for.
    pub fn contact(&self, email: &str) -> Result<Option<Contact>> {
        let mailbox = mailbox_key(email);
        let rows: Vec<(Option<String>, u32, u32, i64)> = self.read(|conn| {
            // By account too: the table's key begins with it.
            let mut stmt = conn.prepare_cached(
                "SELECT name, received, sent, last_seen FROM address
                 WHERE account_id IN (SELECT id FROM account) AND mailbox = ?1
                   AND received + sent > 0
                 ORDER BY last_seen DESC",
            )?;
            let rows = stmt
                .query_map([&mailbox], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)))?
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

    /// Stored messages whose people are not in the address book yet.
    ///
    /// Inputs: the id to go on after (0 to begin) and the most ids wanted.
    /// Messages that only exist as drafts are left out. Returns them, ascending.
    pub fn uncounted_messages(&self, after: DocId, limit: usize) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let sql = format!("SELECT m.id FROM message m WHERE m.id > ?1 AND {COUNTABLE} ORDER BY m.id LIMIT ?2");
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt
                .query_map([after as i64, limit as i64], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Count the people of stored messages in the address book, in one transaction.
    ///
    /// Input: the messages with their parsed form, of which only the header is
    /// used. One that is counted by now is not counted again.
    pub fn count_message_people(&self, messages: &[(DocId, ParsedMessage)]) -> Result<()> {
        self.write(|tx| messages.iter().try_for_each(|(id, parsed)| count_people(tx, *id as i64, parsed)))
    }

    /// Ids of every stored message, ascending.
    pub fn all_message_ids(&self) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let mut stmt = conn.prepare("SELECT id FROM message ORDER BY id")?;
            let rows = stmt
                .query_map([], |row| row.get::<_, i64>(0).map(|id| id as DocId))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }
}
