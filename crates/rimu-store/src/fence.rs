//! Fences: what a sync pass read, checked again by each of its writes.
//!
//! Sync passes of one account overlap (a full pass, the live inbox watch, a
//! delivery pass), and a pass runs on for a while after it read its rows. In
//! that time another pass may renumber a mailbox (reset it and store the
//! server's new UIDVALIDITY), retire it, or the user may remove the account,
//! after which SQLite gives a new account the same id (mailbox ids are
//! never given out again since migration 0035, but the mailbox checks stay
//! as a second line). A pass
//! that wrote what it fetched under the old state would then file UIDs of
//! one numbering under another, or mail of a removed account under a new one.
//!
//! A [`PassFence`] holds what the pass relies on: its account, the moment
//! (removal epoch) it read it, and for a mailbox download the mailbox's
//! name and the UIDVALIDITY the pass works under. [`Store::fenced`] runs
//! writes with the fence in force: every write transaction they open first
//! checks the fence, under the write lock and inside the same transaction,
//! and stores nothing when it no longer holds. Removals are counted in
//! memory ([`Removals`]); passes do not outlive the process, so nothing
//! needs to survive a restart.

use std::cell::RefCell;
use std::collections::HashMap;

use rusqlite::{params, OptionalExtension, Transaction};

use crate::accounts::{mailbox_from_row, MAILBOX_COLUMNS};
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::types::{AccountId, Mailbox, MailboxId};

/// Why a fenced write was refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Superseded {
    /// The account was removed after the pass read it; its id may name
    /// another account by now. The pass has nothing left to do.
    AccountRemoved,
    /// The mailbox was retired after the pass read it, or another pass
    /// changed the UIDVALIDITY its copies are stored under: that pass owns
    /// the mailbox now.
    MailboxChanged,
}

/// The outcome of writes run under a fence ([`Store::fenced`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Fenced<T> {
    /// The fence held and the writes ran; their result.
    Done(T),
    /// The fence no longer held: the write that found out stored nothing.
    Superseded(Superseded),
}

/// What a sync pass read about its account and, during a mailbox download,
/// about that mailbox. Made by [`Store::fence_account`] and
/// [`Store::fence_mailbox`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PassFence {
    /// The account the pass works for.
    account: AccountId,
    /// The removal epoch when the pass read its rows ([`Removals`]).
    epoch: u64,
    /// The mailbox being downloaded, if any.
    mailbox: Option<FencedMailbox>,
}

/// The mailbox part of a [`PassFence`].
#[derive(Debug, Clone, PartialEq, Eq)]
struct FencedMailbox {
    /// Its row id.
    id: MailboxId,
    /// Its name as the server lists it.
    name: String,
    /// The UIDVALIDITY the pass expects to be stored for it.
    uidvalidity: Option<u32>,
}

impl PassFence {
    /// The account the fence is for.
    ///
    /// Returns its id.
    pub fn account(&self) -> AccountId {
        self.account
    }

    /// The UIDVALIDITY a mailbox fence expects to be stored for its mailbox.
    ///
    /// Returns it, or `None` when none is expected (and for a fence without
    /// a mailbox).
    pub fn uidvalidity(&self) -> Option<u32> {
        self.mailbox.as_ref().and_then(|mailbox| mailbox.uidvalidity)
    }

    /// The same fence after the pass itself changed its mailbox's UIDVALIDITY.
    ///
    /// Input: the UIDVALIDITY now stored (`None` after a reset, the server's
    /// after [`Store::begin_mailbox_generation`]). Returns the new fence; a
    /// fence without a mailbox is returned unchanged.
    pub fn with_uidvalidity(&self, uidvalidity: Option<u32>) -> PassFence {
        let mut fence = self.clone();
        if let Some(mailbox) = fence.mailbox.as_mut() {
            mailbox.uidvalidity = uidvalidity;
        }
        fence
    }
}

/// Accounts and mailboxes deleted while the process runs, by the removal
/// epoch at which each went. SQLite gives a later row the id of a deleted
/// one, so a fence taken before the deletion must not accept that id.
#[derive(Debug, Default)]
pub(crate) struct Removals {
    /// Counts deletions; a fence keeps the value it was taken at.
    epoch: u64,
    /// Removed account ids, with the epoch of their removal.
    accounts: HashMap<i64, u64>,
    /// Retired mailbox ids, with the epoch of their retirement.
    mailboxes: HashMap<i64, u64>,
}

impl Removals {
    /// Whether the account or mailbox of a fence was deleted after it was taken.
    ///
    /// Input: the fence. Returns the reason the fence no longer holds, or
    /// `None` when neither was deleted since.
    fn deleted_since(&self, fence: &PassFence) -> Option<Superseded> {
        let after = |at: Option<&u64>| at.is_some_and(|at| *at > fence.epoch);
        if after(self.accounts.get(&fence.account.0)) {
            return Some(Superseded::AccountRemoved);
        }
        match &fence.mailbox {
            Some(mailbox) if after(self.mailboxes.get(&mailbox.id.0)) => Some(Superseded::MailboxChanged),
            Some(_) | None => None,
        }
    }
}

/// The fence in force on this thread, and whether a write found it broken.
struct Active {
    /// The fence the writes are checked against.
    fence: PassFence,
    /// Set by the first write that found the fence broken.
    tripped: Option<Superseded>,
}

thread_local! {
    /// The fence of the [`Store::fenced`] call running on this thread, if any.
    /// A store write runs on the thread that asks for it, under the write
    /// lock, so the fence reaches every write of the call, also those made
    /// through other crates (the core's ingest).
    static ACTIVE: RefCell<Option<Active>> = const { RefCell::new(None) };
}

/// Puts back the fence that was in force before a [`Store::fenced`] call,
/// also when the call unwinds.
struct Restore(Option<Active>);

impl Drop for Restore {
    /// Reinstate the earlier fence (normally none).
    fn drop(&mut self) {
        let previous = self.0.take();
        ACTIVE.with(|active| *active.borrow_mut() = previous);
    }
}

impl Store {
    /// Take a fence on an account, for a sync pass that starts now.
    ///
    /// Inputs: the account id and, when the caller holds the account as it
    /// read it earlier, its address: an id whose account now has another
    /// address was reused after the caller's account was removed. Read
    /// under the write lock, so no removal falls between the check and the
    /// epoch taken. Returns the fence, or [`StoreError::NotFound`] when no
    /// such account exists (or it has another address).
    pub fn fence_account(&self, account: AccountId, email: Option<&str>) -> Result<PassFence> {
        self.write(|tx| {
            let stored: Option<String> =
                tx.query_row("SELECT email FROM account WHERE id = ?1", [account.0], |row| row.get(0)).optional()?;
            match (stored, email) {
                (Some(stored), Some(expected)) if stored != expected => Err(StoreError::NotFound("account")),
                (Some(_), _) => Ok(PassFence { account, epoch: self.removals().epoch, mailbox: None }),
                (None, _) => Err(StoreError::NotFound("account")),
            }
        })
    }

    /// Take a fence on one mailbox of a fenced account, and read its row.
    ///
    /// Inputs: the account's fence, the mailbox id the pass holds and the
    /// mailbox's name as the pass knows it. The id must still be that
    /// mailbox: the account not removed since the account's fence was
    /// taken, and the row with the id of that account and name (an account
    /// has one mailbox of a name). The id's history before now does not
    /// matter: a pass may read a mailbox's id after retiring others, whose
    /// ids SQLite then gives out again. Returns the mailbox's fence, which
    /// expects the UIDVALIDITY stored now and holds against removals from
    /// now on, with the row read in the same transaction; or why the pass
    /// cannot work on it.
    pub fn fence_mailbox(
        &self,
        fence: &PassFence,
        mailbox: MailboxId,
        name: &str,
    ) -> Result<Fenced<(PassFence, Mailbox)>> {
        self.write(|tx| {
            let account_fence = PassFence { mailbox: None, ..fence.clone() };
            if let Some(reason) = self.removals().deleted_since(&account_fence) {
                return Ok(Fenced::Superseded(reason));
            }
            let sql = format!("SELECT {MAILBOX_COLUMNS} FROM mailbox WHERE id = ?1");
            let row = match tx.query_row(&sql, [mailbox.0], mailbox_from_row).optional()? {
                Some(row) => row?,
                None => return Ok(Fenced::Superseded(missing_mailbox(tx, fence.account)?)),
            };
            if row.account != fence.account || row.name != name {
                return Ok(Fenced::Superseded(Superseded::MailboxChanged));
            }
            let taken = PassFence {
                account: fence.account,
                epoch: self.removals().epoch,
                mailbox: Some(FencedMailbox { id: mailbox, name: name.to_string(), uidvalidity: row.uidvalidity }),
            };
            Ok(Fenced::Done((taken, row)))
        })
    }

    /// Whether a fence was broken by a removal, without a transaction.
    ///
    /// Input: the fence. Only the in-memory removals are looked at: for
    /// checking, after reading rows by id, that they were the pass's own
    /// (a removal that made the rows read another account's was counted
    /// before it committed), and right before a command goes to the server.
    /// Returns why the fence no longer holds, or `None`.
    pub fn fence_broken(&self, fence: &PassFence) -> Option<Superseded> {
        self.removals().deleted_since(fence)
    }

    /// Whether a fence still holds, checked against the rows.
    ///
    /// Input: the fence. Makes the same check as every write under
    /// [`Store::fenced`], outside of one: for a pass that wants to know why
    /// the server refused something. Returns why the fence no longer holds,
    /// or `None`.
    pub fn fence_superseded(&self, fence: &PassFence) -> Result<Option<Superseded>> {
        self.write(|tx| self.fence_failure(tx, fence))
    }

    /// Run store writes under a fence.
    ///
    /// Inputs: the fence and a closure making the writes, through this store
    /// or the core around it. Each write transaction the closure opens
    /// checks the fence first, inside the transaction: the account still
    /// there and not removed since, and for a mailbox fence the mailbox not
    /// retired since, its row of the same account and name and with the
    /// UIDVALIDITY the fence expects. A write that finds it broken fails
    /// with [`StoreError::NotFound`] and stores nothing. Returns
    /// [`Fenced::Done`] with the closure's result, [`Fenced::Superseded`]
    /// when a write found the fence broken (whatever the closure made of
    /// that error), or the closure's own error.
    pub fn fenced<T, E>(
        &self,
        fence: &PassFence,
        write: impl FnOnce() -> std::result::Result<T, E>,
    ) -> std::result::Result<Fenced<T>, E> {
        let previous = ACTIVE.with(|active| active.replace(Some(Active { fence: fence.clone(), tripped: None })));
        let restore = Restore(previous);
        let outcome = write();
        let tripped = ACTIVE.with(|active| active.borrow().as_ref().and_then(|active| active.tripped));
        drop(restore);
        match (tripped, outcome) {
            (Some(reason), _) => Ok(Fenced::Superseded(reason)),
            (None, Ok(value)) => Ok(Fenced::Done(value)),
            (None, Err(e)) => Err(e),
        }
    }

    /// Check the fence in force on this thread, at the start of a write transaction.
    ///
    /// Input: the transaction just begun. Does nothing outside
    /// [`Store::fenced`]. Returns [`StoreError::NotFound`] when the fence no
    /// longer holds, after noting why for [`Store::fenced`].
    pub(crate) fn check_active_fence(&self, tx: &Transaction<'_>) -> Result<()> {
        let Some(fence) = ACTIVE.with(|active| active.borrow().as_ref().map(|active| active.fence.clone())) else {
            return Ok(());
        };
        let Some(reason) = self.fence_failure(tx, &fence)? else {
            return Ok(());
        };
        ACTIVE.with(|active| {
            if let Some(active) = active.borrow_mut().as_mut() {
                active.tripped = Some(reason);
            }
        });
        Err(StoreError::NotFound("the account or mailbox this sync pass read"))
    }

    /// Why a fence no longer holds, if it does not.
    ///
    /// Inputs: the write transaction and the fence. Returns the reason, or
    /// `None` when the rows are still the ones the pass read.
    fn fence_failure(&self, tx: &Transaction<'_>, fence: &PassFence) -> Result<Option<Superseded>> {
        if let Some(reason) = self.removals().deleted_since(fence) {
            return Ok(Some(reason));
        }
        let Some(expected) = &fence.mailbox else {
            let exists: bool =
                tx.query_row("SELECT EXISTS (SELECT 1 FROM account WHERE id = ?1)", [fence.account.0], |row| {
                    row.get(0)
                })?;
            return Ok((!exists).then_some(Superseded::AccountRemoved));
        };
        let row: Option<(i64, String, Option<u32>)> = tx
            .query_row("SELECT account_id, name, uidvalidity FROM mailbox WHERE id = ?1", [expected.id.0], |row| {
                Ok((row.get(0)?, row.get(1)?, row.get(2)?))
            })
            .optional()?;
        match row {
            None => Ok(Some(missing_mailbox(tx, fence.account)?)),
            Some((account, name, uidvalidity))
                if account == fence.account.0 && name == expected.name && uidvalidity == expected.uidvalidity =>
            {
                Ok(None)
            }
            Some(_) => Ok(Some(Superseded::MailboxChanged)),
        }
    }

    /// Count the removal of an account, inside the transaction that removes it.
    ///
    /// Input: the account. Noted before the commit, so no fence check that
    /// runs after the commit misses it; a rolled-back removal only makes
    /// fences taken before it give up early.
    pub(crate) fn note_removed_account(&self, account: AccountId) {
        let mut removals = self.removals();
        removals.epoch += 1;
        let epoch = removals.epoch;
        removals.accounts.insert(account.0, epoch);
    }

    /// Count the retirement of a mailbox, inside the transaction that deletes it.
    ///
    /// Input: the mailbox. As [`Store::note_removed_account`].
    pub(crate) fn note_retired_mailbox(&self, mailbox: MailboxId) {
        let mut removals = self.removals();
        removals.epoch += 1;
        let epoch = removals.epoch;
        removals.mailboxes.insert(mailbox.0, epoch);
    }

    /// The removal counts, locked.
    ///
    /// Returns the guard. Taken only for a moment, never while waiting for
    /// the write lock, so the two cannot deadlock.
    fn removals(&self) -> std::sync::MutexGuard<'_, Removals> {
        self.removals.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// Why a fenced mailbox's row is missing.
///
/// Inputs: the transaction and the fence's account. Returns
/// [`Superseded::AccountRemoved`] when the account went too, and
/// [`Superseded::MailboxChanged`] when only the mailbox did.
fn missing_mailbox(tx: &Transaction<'_>, account: AccountId) -> Result<Superseded> {
    let exists: bool =
        tx.query_row("SELECT EXISTS (SELECT 1 FROM account WHERE id = ?1)", params![account.0], |row| row.get(0))?;
    Ok(if exists { Superseded::MailboxChanged } else { Superseded::AccountRemoved })
}
