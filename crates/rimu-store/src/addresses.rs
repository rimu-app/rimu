//! The address book built from mail history, for recipient autocomplete and
//! the details of a contact.

use std::collections::HashSet;

use rimu_model::{mailbox_key, same_mailbox, Address, DocId, ParsedMessage};
use rusqlite::{params, Connection, OptionalExtension, Transaction};

use crate::db::Store;
use crate::error::Result;
use crate::outgoing_threads::SENT_UNDER;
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
    /// Display name, if one was ever seen: the one the newest message gave that had one.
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

/// People of a message ([`distinct`]): the mailbox, its spelling and the name given.
type People<'a> = [(String, &'a str, Option<&'a str>)];

/// Whether a message `m` is to be counted: it is not yet, and one of its
/// copies is no draft (8 is `Flags::DRAFT`). A former Drafts mailbox tells only
/// once it was read again ([`Store::settle_former_drafts`]).
const COUNTABLE: &str = "m.counted = 0 AND EXISTS (
    SELECT 1 FROM mailbox_message mm JOIN mailbox b ON b.id = mm.mailbox_id
    WHERE mm.message_id = m.id AND b.role IS NOT 'drafts' AND b.was_drafts = 0 AND mm.flags & 8 = 0)";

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
fn credit(tx: &Transaction<'_>, account: i64, people: &People<'_>, sent: bool, date: Option<i64>) -> Result<()> {
    let mut stmt = tx.prepare_cached(
        "INSERT INTO address (account_id, mailbox, email, lowered, name, received, sent, last_seen, named)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, iif(?5 IS NULL, 0, ?8))
         ON CONFLICT (account_id, mailbox) DO UPDATE SET
             received = received + excluded.received,
             sent = sent + excluded.sent,
             name = CASE WHEN excluded.name IS NOT NULL AND (name IS NULL OR excluded.named >= named)
                         THEN excluded.name ELSE name END,
             named = max(named, excluded.named),
             last_seen = max(last_seen, excluded.last_seen)",
    )?;
    for (mailbox, email, name) in people {
        stmt.execute(params![account, mailbox, email, email.to_lowercase(), name, !sent, sent, date.unwrap_or(0)])?;
    }
    Ok(())
}

/// Remember whom a message is counted for.
///
/// Inputs: the transaction, the message and the people.
fn note_people(tx: &Transaction<'_>, message: i64, people: &People<'_>) -> Result<()> {
    let mut stmt =
        tx.prepare_cached("INSERT OR IGNORE INTO message_person (message_id, mailbox, name) VALUES (?1, ?2, ?3)")?;
    for (mailbox, _, name) in people {
        stmt.execute(params![message, mailbox, name])?;
    }
    Ok(())
}

/// Count a sent message for those of some people it is not counted for yet.
///
/// Inputs: the transaction, the account, the message, the people and its date.
fn credit_others(
    tx: &Transaction<'_>,
    account: i64,
    message: i64,
    mut people: Vec<(String, &str, Option<&str>)>,
    date: Option<i64>,
) -> Result<()> {
    let known = tx
        .prepare_cached("SELECT mailbox FROM message_person WHERE message_id = ?1")?
        .query_map([message], |row| row.get(0))?
        .collect::<rusqlite::Result<HashSet<String>>>()?;
    people.retain(|(mailbox, _, _)| !known.contains(mailbox));
    credit(tx, account, &people, true, date)?;
    note_people(tx, message, &people)
}

/// Count the people of a stored message in the address book, once.
///
/// Inputs: the transaction, the message and its parsed form. If one of the
/// account's sender addresses wrote it, everybody it names as a recipient
/// counts as "sent to", in whichever fields and however often they are named.
/// For one sent from here, so does everybody it was delivered to
/// ([`keep_envelope`]). Otherwise its authors count as "received from". The
/// account's own addresses are not counted. Several stored copies of one
/// message sent count once for everybody any of them names. A message that is counted already,
/// that only exists as a draft or that is unknown is passed over. Returns an
/// error if a statement fails.
pub(crate) fn count_people(tx: &Transaction<'_>, message: i64, parsed: &ParsedMessage) -> Result<()> {
    let account: Option<i64> = tx
        .prepare_cached(&format!("SELECT m.account_id FROM message m WHERE m.id = ?1 AND {COUNTABLE}"))?
        .query_row([message], |row| row.get(0))
        .optional()?;
    let Some(account) = account else { return Ok(()) };
    let own = own_mailboxes(tx, account)?;
    let envelope = take_envelope(tx, account, message, parsed)?;
    if !envelope.is_empty() {
        return count_delivered(tx, message, parsed, &envelope);
    }
    let is_own =
        parsed.from.iter().any(|author| author.email.as_deref().is_some_and(|email| own.contains(&mailbox_key(email))));
    // Also when the address it was sent from is not the account's any more.
    let copy = counted_copy(tx, message, parsed)?;
    if is_own {
        // This copy may name somebody the other one does not.
        let counted_for = copy.map_or(message, |(copy, _)| copy);
        credit_others(tx, account, counted_for, distinct(recipients(parsed), &own), parsed.date)?;
    }
    if is_own || copy.is_some() {
        return Counted::Sent.store(tx, message);
    }
    let authors = distinct(parsed.from.iter(), &own);
    credit(tx, account, &authors, false, parsed.date)?;
    // The message's row says as much when it has one author, named at once.
    let first = parsed.from.first();
    let listed = first.and_then(|author| author.email.as_deref()).map(mailbox_key);
    let name = first.and_then(|author| author.name.as_deref());
    if authors.iter().any(|(mailbox, _, given)| Some(mailbox) != listed.as_ref() || *given != name) {
        note_people(tx, message, &authors)?;
    }
    Counted::Received.store(tx, message)
}

/// Keep whom a message was delivered to until its copy on the server is stored.
///
/// Inputs: the transaction, the account, the message's Message-ID and the
/// recipients of its outbox entry. For a message the account has nowhere to
/// file yet. If the server's copy is counted already, it is counted for them now.
pub(crate) fn keep_envelope(
    tx: &Transaction<'_>,
    account: AccountId,
    parsed: &ParsedMessage,
    envelope: &[Address],
) -> Result<()> {
    let sender = parsed.from.iter().find_map(|author| author.email.as_deref()).unwrap_or_default();
    let counted = tx
        .prepare_cached(&format!(
            "SELECT id, coalesce(from_email, '') FROM message WHERE id IN ({SENT_UNDER}) AND counted != 0"
        ))?
        .query_map(params![account.0, parsed.message_id], |row| Ok((row.get(0)?, row.get(1)?)))?
        .collect::<rusqlite::Result<Vec<(i64, String)>>>()?;
    if let Some((message, _)) = counted.iter().find(|(_, author)| same_mailbox(author, sender)) {
        return count_delivered(tx, *message, parsed, envelope);
    }
    let mut stmt = tx.prepare_cached(
        "INSERT OR IGNORE INTO sent_envelope (account_id, message_id, sender, email) VALUES (?1, ?2, ?3, ?4)",
    )?;
    for email in envelope.iter().filter_map(|person| person.email.as_deref()) {
        stmt.execute(params![account.0, parsed.message_id, sender, email])?;
    }
    Ok(())
}

/// Whether what [`keep_envelope`] kept under a Message-ID is a message's.
///
/// Inputs: the transaction, the account, the Message-ID and the message that
/// has it. Others can write that id too, so its author has to be the sender,
/// whether or not the account still sends from that address.
fn is_kept_for(tx: &Transaction<'_>, account: i64, message_id: &str, parsed: &ParsedMessage) -> Result<bool> {
    let sender: Option<String> = tx
        .prepare_cached("SELECT sender FROM sent_envelope WHERE account_id = ?1 AND message_id = ?2 LIMIT 1")?
        .query_row(params![account, message_id], |row| row.get(0))
        .optional()?;
    let mut authors = parsed.from.iter().filter_map(|author| author.email.as_deref());
    Ok(sender.is_some_and(|sender| authors.any(|author| same_mailbox(author, &sender))))
}

/// Take what [`keep_envelope`] kept for a stored message.
///
/// Inputs: the transaction, the account, the message and its parsed form. It
/// is kept under the Message-ID the message was sent with, which the server
/// may have replaced. Returns the recipients; none when nothing was kept.
fn take_envelope(tx: &Transaction<'_>, account: i64, message: i64, parsed: &ParsedMessage) -> Result<Vec<Address>> {
    let original: Option<String> =
        tx.prepare_cached("SELECT sent_as FROM message WHERE id = ?1")?.query_row([message], |row| row.get(0))?;
    for id in [Some(&parsed.message_id), original.as_ref()].into_iter().flatten() {
        if is_kept_for(tx, account, id, parsed)? {
            let kept = tx
                .prepare_cached("DELETE FROM sent_envelope WHERE account_id = ?1 AND message_id = ?2 RETURNING email")?
                .query_map(params![account, id], |row| Ok(Address { name: None, email: Some(row.get(0)?) }))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            return Ok(kept);
        }
    }
    Ok(Vec::new())
}

/// Another stored copy of a sent message, which is counted already.
///
/// Inputs: the transaction, the message and its parsed form. A server may
/// change a copy, so that it is stored as a message of its own; it still has
/// the Message-ID it was sent with, or names it, and the sender. Returns the
/// copy and whether people are counted for it: there are none in mail the user
/// sent only to themselves. Returns `None` when people are counted for the
/// message itself, or no copy is counted.
fn counted_copy(tx: &Transaction<'_>, message: i64, parsed: &ParsedMessage) -> Result<Option<(i64, bool)>> {
    let sent_as: Option<(i64, String)> = tx
        .prepare_cached(
            "SELECT account_id, coalesce(sent_as, message_id) FROM message m WHERE id = ?1 AND message_id != ''
               AND NOT (counted IN (2, 3) AND EXISTS (SELECT 1 FROM message_person p WHERE p.message_id = m.id))",
        )?
        .query_row([message], |row| Ok((row.get(0)?, row.get(1)?)))
        .optional()?;
    let Some((account, original)) = sent_as else { return Ok(None) };
    let copies = tx
        .prepare_cached(&format!(
            "SELECT c.id, EXISTS (SELECT 1 FROM message_person p WHERE p.message_id = c.id) AS named,
                 coalesce(c.from_email, '')
             FROM message c WHERE c.id IN ({SENT_UNDER}) AND c.id != ?3 AND c.counted IN (2, 3)
             ORDER BY named DESC, c.id"
        ))?
        .query_map(params![account, original, message], |row| Ok(((row.get(0)?, row.get(1)?), row.get(2)?)))?
        .collect::<rusqlite::Result<Vec<((i64, bool), String)>>>()?;
    let is_author = |sender: &str| {
        parsed.from.iter().filter_map(|author| author.email.as_deref()).any(|author| same_mailbox(author, sender))
    };
    Ok(copies.into_iter().find(|(_, sender)| is_author(sender)).map(|(copy, _)| copy))
}

/// Count a message sent from here for everybody it was delivered to.
///
/// Inputs: the transaction, the message, its parsed form and the recipients
/// of its outbox entry. The user sent it, whichever addresses are theirs by
/// now. Who is counted for it already, because the server's copy was stored
/// first, is not counted again, also when that is another message here
/// ([`counted_copy`]). Does nothing the second time.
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
    let copy = counted_copy(tx, message, parsed)?;
    if let Some((copy, _)) = copy.filter(|(_, has_people)| *has_people || counted != Counted::Sent.as_i64()) {
        if counted == Counted::Received.as_i64() {
            let listed = parsed.from.first().and_then(|author| author.email.as_deref());
            for mailbox in take_back(tx, account, message, listed)? {
                look_again(tx, account, &mailbox)?;
            }
        }
        Counted::Sent.store(tx, message)?;
        return count_delivered(tx, copy, parsed, envelope);
    }
    let own = own_mailboxes(tx, account)?;
    if counted == Counted::Received.as_i64() {
        let listed = parsed.from.first().and_then(|author| author.email.as_deref());
        for mailbox in take_back(tx, account, message, listed)? {
            look_again(tx, account, &mailbox)?;
        }
    }
    credit_others(tx, account, message, distinct(recipients(parsed).chain(envelope), &own), parsed.date)?;
    Counted::Delivered.store(tx, message)
}

/// Take a received message away from the authors it is counted for.
///
/// Inputs: the transaction, the account, the message and the address its row
/// has or had. The message is not counted any more. Returns the mailboxes of
/// the authors, for [`look_again`].
fn take_back(tx: &Transaction<'_>, account: i64, message: i64, listed: Option<&str>) -> Result<Vec<String>> {
    let mut authors = tx
        .prepare_cached("DELETE FROM message_person WHERE message_id = ?1 RETURNING mailbox")?
        .query_map([message], |row| row.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    if authors.is_empty() {
        authors.extend(listed.map(mailbox_key));
    }
    for mailbox in &authors {
        tx.prepare_cached(
            "UPDATE address SET received = received - 1 WHERE account_id = ?1 AND mailbox = ?2 AND received > 0",
        )?
        .execute(params![account, mailbox])?;
    }
    Counted::Not.store(tx, message)?;
    Ok(authors)
}

/// Bring a mailbox's name and last date in line after mail was taken back from it.
///
/// Inputs: the transaction, the account and the mailbox. Both come from the
/// mail it is still counted for, stored or not ([`remember_gone`]). A mailbox
/// with no mail left leaves the address book.
fn look_again(tx: &Transaction<'_>, account: i64, mailbox: &str) -> Result<()> {
    if forget_unused(tx, account, mailbox)? {
        return Ok(());
    }
    let mut mail: Vec<(i64, Option<String>)> = tx
        .prepare_cached(
            "SELECT coalesce(m.date, 0), p.name FROM message_person p JOIN message m ON m.id = p.message_id
             WHERE p.mailbox = ?2 AND m.account_id = ?1 AND m.counted != 0",
        )?
        .query_map(params![account, mailbox], |row| Ok((row.get(0)?, row.get(1)?)))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let past: Option<(Option<String>, i64, i64)> = tx
        .prepare_cached("SELECT past_name, past_named, past_seen FROM address WHERE account_id = ?1 AND mailbox = ?2")?
        .query_row(params![account, mailbox], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))
        .optional()?;
    let Some((past_name, past_named, past_seen)) = past else { return Ok(()) };
    mail.extend([(past_named, past_name), (past_seen, None)]);
    let mut by_sender = tx.prepare_cached(
        "SELECT coalesce(m.date, 0), m.from_name FROM message m
         WHERE m.account_id = ?1 AND m.from_email = ?2 AND m.counted = ?3
           AND NOT EXISTS (SELECT 1 FROM message_person p WHERE p.message_id = m.id)",
    )?;
    for sender in received_as(tx, account, mailbox)? {
        let rows = by_sender
            .query_map(params![account, sender, Counted::Received.as_i64()], |row| Ok((row.get(0)?, row.get(1)?)))?;
        mail.extend(rows.collect::<rusqlite::Result<Vec<_>>>()?);
    }
    let Some(last) = mail.iter().map(|(date, _)| *date).max() else { return Ok(()) };
    let named = mail.into_iter().filter_map(|(date, name)| name.map(|name| (date, name))).max_by_key(|(date, _)| *date);
    let (named, name) = named.map_or((0, None), |(date, name)| (date, Some(name)));
    tx.prepare_cached(
        "UPDATE address SET name = ?3, last_seen = max(?4, 0), named = max(?5, 0)
         WHERE account_id = ?1 AND mailbox = ?2",
    )?
    .execute(params![account, mailbox, name, last, named])?;
    Ok(())
}

/// A counted copy of a sent message that stays when others are deleted.
///
/// Inputs: the transaction, the account, the message and all those about to
/// be deleted. Returns `None` for mail received, and when no copy stays.
fn remaining_copy(tx: &Transaction<'_>, account: i64, message: i64, deleted: &HashSet<i64>) -> Result<Option<i64>> {
    let sent: Option<(String, String)> = tx
        .prepare_cached(
            "SELECT coalesce(sent_as, message_id), coalesce(from_email, '') FROM message
             WHERE id = ?1 AND counted IN (2, 3) AND message_id != ''",
        )?
        .query_row([message], |row| Ok((row.get(0)?, row.get(1)?)))
        .optional()?;
    let Some((original, author)) = sent else { return Ok(None) };
    let copies = tx
        .prepare_cached(&format!(
            "SELECT id, coalesce(from_email, '') FROM message
             WHERE id IN ({SENT_UNDER}) AND id != ?3 AND counted IN (2, 3) ORDER BY id"
        ))?
        .query_map(params![account, original, message], |row| Ok((row.get(0)?, row.get(1)?)))?
        .collect::<rusqlite::Result<Vec<(i64, String)>>>()?;
    let stays = |(id, sender): &(i64, String)| !deleted.contains(id) && same_mailbox(sender, &author);
    Ok(copies.into_iter().find(stays).map(|(id, _)| id))
}

/// Keep the names and dates of counted mail that is about to be deleted.
///
/// Inputs: the transaction, the account and the messages. The mail stays in
/// the counts of its people, so [`look_again`] goes by it as well. When
/// another copy of a sent message stays, its people are counted for that one
/// from now on, so that they do not count again if this one comes back.
pub(crate) fn remember_gone(tx: &Transaction<'_>, account: i64, messages: &[i64]) -> Result<()> {
    let mut row =
        tx.prepare_cached("SELECT coalesce(date, 0), counted, from_email, from_name FROM message WHERE id = ?1")?;
    let mut named = tx.prepare_cached("SELECT mailbox, name FROM message_person WHERE message_id = ?1")?;
    let mut keep = tx.prepare_cached(
        "UPDATE address SET past_seen = max(past_seen, ?4),
             past_name = CASE WHEN ?3 IS NOT NULL AND ?4 >= past_named THEN ?3 ELSE past_name END,
             past_named = CASE WHEN ?3 IS NOT NULL THEN max(past_named, ?4) ELSE past_named END
         WHERE account_id = ?1 AND mailbox = ?2",
    )?;
    let deleted: HashSet<i64> = messages.iter().copied().collect();
    for message in messages {
        if let Some(copy) = remaining_copy(tx, account, *message, &deleted)? {
            tx.execute(
                "UPDATE OR IGNORE message_person SET message_id = ?2 WHERE message_id = ?1",
                params![message, copy],
            )?;
            tx.execute(
                "UPDATE message SET counted = max(counted, (SELECT counted FROM message WHERE id = ?1)) WHERE id = ?2",
                params![message, copy],
            )?;
            continue;
        }
        let (date, counted, email, name): (i64, i64, Option<String>, Option<String>) =
            row.query_row([message], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)))?;
        let mut people = named
            .query_map([message], |row| Ok((row.get(0)?, row.get(1)?)))?
            .collect::<rusqlite::Result<Vec<(String, Option<String>)>>>()?;
        if people.is_empty() && counted == Counted::Received.as_i64() {
            people.extend(email.map(|email| (mailbox_key(&email), name)));
        }
        for (mailbox, name) in people {
            keep.execute(params![account, mailbox, name, date])?;
        }
    }
    Ok(())
}

/// The spellings a mailbox has as the listed sender of mail counted as received.
///
/// Inputs: the transaction, the account and the mailbox. Returns them.
fn received_as(tx: &Transaction<'_>, account: i64, mailbox: &str) -> Result<Vec<String>> {
    let mut stmt = tx.prepare_cached(
        "SELECT DISTINCT from_email FROM message WHERE account_id = ?1 AND counted = ?2 AND from_email IS NOT NULL",
    )?;
    let mut senders = stmt
        .query_map(params![account, Counted::Received.as_i64()], |row| row.get::<_, String>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    senders.retain(|sender| mailbox_key(sender) == mailbox);
    Ok(senders)
}

/// Take a mailbox no mail is counted for out of the address book.
///
/// Inputs: the transaction, the account and the mailbox. Returns whether it left.
fn forget_unused(tx: &Transaction<'_>, account: i64, mailbox: &str) -> Result<bool> {
    let left = tx
        .prepare_cached("DELETE FROM address WHERE account_id = ?1 AND mailbox = ?2 AND received = 0 AND sent = 0")?
        .execute(params![account, mailbox])?;
    Ok(left > 0)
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
        for mailbox in take_back(tx, account, message, old)? {
            look_again(tx, account, &mailbox)?;
        }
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
            "SELECT m.id FROM message_person p JOIN message m ON m.id = p.message_id
             WHERE p.mailbox = ?2 AND m.account_id = ?1 AND m.counted = ?3",
        )?
        .query_map(params![account.0, mailbox, Counted::Received.as_i64()], |row| row.get::<_, i64>(0))?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    let mut others: HashSet<String> = HashSet::new();
    for message in written_with_others {
        others.extend(take_back(tx, account.0, message, None)?);
    }
    for sender in received_as(tx, account.0, &mailbox)? {
        tx.execute(
            "UPDATE message SET counted = ?4 WHERE account_id = ?1 AND from_email = ?2 AND counted = ?3",
            params![account.0, sender, Counted::Received.as_i64(), Counted::Not.as_i64()],
        )?;
    }
    for other in others.iter().filter(|other| **other != mailbox) {
        look_again(tx, account.0, other)?;
    }
    Ok(())
}

/// The name the newest message gave a mailbox, in any account.
///
/// Inputs: a connection and the mailbox. Returns `None` when none gave one.
fn newest_name(conn: &Connection, mailbox: &str) -> Result<Option<String>> {
    Ok(conn
        .prepare_cached(
            "SELECT name FROM address
             WHERE account_id IN (SELECT id FROM account) AND mailbox = ?1 AND name IS NOT NULL
             ORDER BY named DESC, last_seen DESC LIMIT 1",
        )?
        .query_row([mailbox], |row| row.get(0))
        .optional()?)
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
        let first = scored.into_iter().filter(|(_, _, mailbox)| seen.insert(mailbox.clone())).take(limit);
        self.read(|conn| {
            first
                .map(|(_, person, mailbox)| Ok(AddressSuggestion { name: newest_name(conn, &mailbox)?, ..person }))
                .collect()
        })
    }

    /// What the address book holds about an address.
    ///
    /// Input: the address, in any spelling of the mailbox ([`mailbox_key`]).
    /// Mail counted for it stays counted when it is deleted. Returns `None` for
    /// an address no mail is counted for.
    pub fn contact(&self, email: &str) -> Result<Option<Contact>> {
        let mailbox = mailbox_key(email);
        let (rows, name): (Vec<(u32, u32, i64)>, Option<String>) = self.read(|conn| {
            // By account too: the table's key begins with it.
            let mut stmt = conn.prepare_cached(
                "SELECT received, sent, last_seen FROM address
                 WHERE account_id IN (SELECT id FROM account) AND mailbox = ?1
                   AND received + sent > 0
                 ORDER BY last_seen DESC",
            )?;
            let rows = stmt
                .query_map([&mailbox], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok((rows, newest_name(conn, &mailbox)?))
        })?;
        let Some(&(_, _, last_seen)) = rows.first() else { return Ok(None) };
        Ok(Some(Contact {
            received: rows.iter().map(|row| row.0).sum(),
            sent: rows.iter().map(|row| row.1).sum(),
            last_message: Some(last_seen).filter(|date| *date > 0),
            name,
        }))
    }

    /// Stored messages whose people are not in the address book yet.
    ///
    /// Inputs: the id to go on after (0 to begin) and the most ids wanted.
    /// Messages that only exist as drafts are left out. Returns them, ascending.
    pub fn uncounted_messages(&self, after: DocId, limit: usize) -> Result<Vec<DocId>> {
        self.uncounted(None, after, limit)
    }

    /// [`Store::uncounted_messages`] of one account.
    ///
    /// Inputs: the account, then as there.
    pub fn uncounted_messages_of(&self, account: AccountId, after: DocId, limit: usize) -> Result<Vec<DocId>> {
        self.uncounted(Some(account), after, limit)
    }

    /// [`Store::uncounted_messages`] of one account or of all.
    fn uncounted(&self, account: Option<AccountId>, after: DocId, limit: usize) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let sql = format!(
                "SELECT m.id FROM message m
                 WHERE m.id > ?1 AND (?3 IS NULL OR m.account_id = ?3) AND {COUNTABLE} ORDER BY m.id LIMIT ?2"
            );
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt
                .query_map(params![after as i64, limit as i64, account.map(|account| account.0)], |row| {
                    row.get::<_, i64>(0).map(|id| id as DocId)
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            Ok(rows)
        })
    }

    /// Those of some messages whose people are to be counted.
    ///
    /// Input: the messages. Leaves out what is counted, only exists as a draft
    /// or is unknown.
    pub fn waiting_to_be_counted(&self, ids: &[DocId]) -> Result<Vec<DocId>> {
        self.read(|conn| {
            let sql = format!("SELECT EXISTS (SELECT 1 FROM message m WHERE m.id = ?1 AND {COUNTABLE})");
            let mut stmt = conn.prepare_cached(&sql)?;
            let mut waiting = Vec::new();
            for &id in ids {
                if stmt.query_row([id as i64], |row| row.get(0))? {
                    waiting.push(id);
                }
            }
            Ok(waiting)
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
