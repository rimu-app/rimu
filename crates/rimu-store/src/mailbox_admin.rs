//! Folder management on the store's side: the hierarchy of an account's
//! mailboxes, the guard that keeps a sync pass from undoing a rename, a move
//! or a delete, and the local half of renaming, moving and deleting.
//!
//! A folder the user renames, moves or deletes changes on the server first,
//! then in the store. A sync pass of the same account may be running meanwhile: it
//! reads the stored mailboxes, sends `LIST`, and then retires the stored
//! mailboxes the answer lacks and records the ones it names. A pass whose
//! reading and listing straddle the change would take the renamed folder for
//! a deleted one (and the new name for a new folder), or bring a deleted one
//! back. So every change runs under a [`MailboxAdminGuard`]: while one is
//! held, and for every pass that read its mailboxes before one was let go,
//! [`Store::apply_listing`] retires nothing and adds no mailbox; it only
//! updates the rows it finds by name. The next pass lists again and is
//! complete. The counts are kept in memory, like the removals of `fence.rs`:
//! passes do not outlive the process.
//!
//! Two changes of one account do not overlap either: the names one is worked
//! out from may be the ones the other is replacing. Each change, creating a
//! folder too, waits for its [`MailboxAdminTurn`] and holds it until the
//! store has the result. Sync passes take no turn and never wait for one.

use std::collections::HashMap;
use std::sync::Arc;

use rusqlite::{params, Connection, OptionalExtension, Transaction};

use crate::accounts::{delimiter_of_account, mailbox_from_row, mailbox_has_local_work, upsert_listed, MAILBOX_COLUMNS};
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::mailbox_name::decode_mailbox_name;
use crate::types::{AccountId, Mailbox, MailboxId, MailboxRole};

/// The delimiter taken for an account whose server has not told one yet.
pub const FALLBACK_DELIMITER: char = '/';

/// Folder changes under way and done, per account (see the module notes).
#[derive(Debug, Default)]
pub(crate) struct MailboxAdmin {
    /// Per account id: how many changes began or ended (the epoch), and how
    /// many are under way now.
    accounts: HashMap<i64, AdminState>,
    /// Per account id: the lock behind [`MailboxAdminTurn`].
    turns: HashMap<i64, Arc<tokio::sync::Mutex<()>>>,
}

/// One account's part of [`MailboxAdmin`].
#[derive(Debug, Default, Clone, Copy)]
struct AdminState {
    /// Counts every start and end of a change.
    epoch: u64,
    /// Changes started and not yet ended.
    in_flight: u32,
    /// Whether a Drafts mailbox turned out to be another kind, so that its
    /// mail may be no drafts after all.
    drafts_changed: bool,
}

/// What a sync pass saw of an account's folder changes when it read the
/// account's mailboxes ([`Store::mailbox_admin_epoch`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MailboxAdminEpoch(u64);

/// The right to change an account's folders, which one change at a time has
/// ([`Store::mailbox_admin_turn`]). Dropping it lets the next one go on.
#[derive(Debug)]
pub struct MailboxAdminTurn {
    /// The account's lock, held.
    _held: tokio::sync::OwnedMutexGuard<()>,
}

/// Held while a folder of an account is changed on the server and in the
/// store ([`Store::begin_mailbox_admin`]). Letting it go (dropping it) ends
/// the change, also when the change failed.
pub struct MailboxAdminGuard<'a> {
    /// The store whose counts it changed.
    store: &'a Store,
    /// The account.
    account: AccountId,
}

impl std::fmt::Debug for MailboxAdminGuard<'_> {
    /// Name the account the change is for.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("MailboxAdminGuard").field("account", &self.account).finish()
    }
}

impl Drop for MailboxAdminGuard<'_> {
    /// End the change: one fewer under way, and the epoch moves on.
    fn drop(&mut self) {
        let mut admin = self.store.admin();
        let state = admin.accounts.entry(self.account.0).or_default();
        state.in_flight = state.in_flight.saturating_sub(1);
        state.epoch += 1;
    }
}

/// One mailbox of a complete LIST answer, for [`Store::apply_listing`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ListedMailbox<'a> {
    /// The name as the server lists it.
    pub name: &'a str,
    /// Its role (declared, or found by name).
    pub role: Option<MailboxRole>,
    /// Its hierarchy delimiter, if the server gave one.
    pub delimiter: Option<char>,
}

/// What [`Store::apply_listing`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppliedListing {
    /// The mailboxes retired, in the order asked.
    pub retired: Vec<MailboxId>,
    /// Per listed mailbox, in order, its id; `None` for one that was not
    /// added because a folder change made the listing stale.
    pub mailboxes: Vec<Option<MailboxId>>,
    /// Whether a folder change was under way or happened since the pass
    /// read its mailboxes, so nothing was retired or added.
    pub stale: bool,
}

/// One folder a delete would take, and which mailbox it was then.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FolderToDelete {
    /// The folder.
    pub id: MailboxId,
    /// The UIDVALIDITY of the mailbox on the server. Another mailbox made
    /// with the same name has another one. `None` when no sync has opened
    /// the folder yet.
    pub uidvalidity: Option<u32>,
}

/// What deleting a folder would take with it ([`Store::mailbox_delete_summary`]).
///
/// It is also what the user approves: a delete is given the summary it was
/// asked for with, and takes nothing beyond it ([`Self::exceeds`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MailboxDeleteSummary {
    /// The folder, then its subfolders in the order of `subfolders`.
    pub folders: Vec<FolderToDelete>,
    /// Conversations with a copy in the folder or one of its subfolders.
    pub conversations: u64,
    /// The subfolders, as paths below the folder with their names decoded
    /// ("2026/Q1"), in tree order (each before its own subfolders).
    pub subfolders: Vec<String>,
    /// Rules with an action that files into the folder or a subfolder.
    pub rules: u64,
}

impl MailboxDeleteSummary {
    /// Whether a delete would take more than was approved.
    ///
    /// Input: the summary the user approved. Returns true when there is a
    /// folder that is not in it, or another mailbox in the place of one that
    /// is, when more rules file into the folders, or when there is mail and
    /// it had none. More mail in folders that were approved with mail is no
    /// reason to ask again: it arrives all the time. A folder approved
    /// without a UIDVALIDITY passes with any; whether it is still as empty as
    /// it was then is for the caller to look at.
    pub fn exceeds(&self, approved: &MailboxDeleteSummary) -> bool {
        let is_approved = |folder: &FolderToDelete| {
            approved
                .folder(folder.id)
                .is_some_and(|known| known.uidvalidity.is_none() || known.uidvalidity == folder.uidvalidity)
        };
        !self.folders.iter().all(is_approved)
            || self.rules > approved.rules
            || (approved.conversations == 0 && self.conversations > 0)
    }

    /// One of the folders.
    ///
    /// Input: its id. Returns it as it is in the summary, or `None`.
    pub fn folder(&self, id: MailboxId) -> Option<FolderToDelete> {
        self.folders.iter().copied().find(|folder| folder.id == id)
    }
}

/// What [`Store::rename_mailbox_tree`] changed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MailboxRenamed {
    /// The renamed mailboxes: the folder first, then its subfolders.
    pub mailboxes: Vec<MailboxId>,
    /// Saved searches whose query was rewritten to the new name.
    pub saved_searches: usize,
}

/// Mailbox ids as the inside of an SQL `IN (…)`.
///
/// Input: the mailboxes. Returns their numbers, separated by commas.
fn id_list(mailboxes: &[MailboxId]) -> String {
    mailboxes.iter().map(|id| id.0.to_string()).collect::<Vec<_>>().join(",")
}

/// Count the conversations with a copy in any of some mailboxes.
///
/// Inputs: the connection and the mailboxes. Returns the number.
fn count_conversations(conn: &Connection, mailboxes: &[MailboxId]) -> Result<u64> {
    let list = id_list(mailboxes);
    let count: i64 = conn.query_row(
        &format!(
            "SELECT COUNT(DISTINCT m.thread_id) FROM mailbox_message c JOIN message m ON m.id = c.message_id
             WHERE c.mailbox_id IN ({list})"
        ),
        [],
        |r| r.get(0),
    )?;
    Ok(count as u64)
}

/// Whether a mailbox name lies below another in the hierarchy.
///
/// Inputs: the name, the would-be ancestor and the delimiter, all as the
/// server lists them. Returns true when `name` starts with the ancestor and
/// the delimiter and has more after them.
pub fn is_below(name: &str, ancestor: &str, delimiter: char) -> bool {
    name.strip_prefix(ancestor).and_then(|rest| rest.strip_prefix(delimiter)).is_some_and(|rest| !rest.is_empty())
}

/// The delimiter to use for one of an account's mailboxes.
///
/// Inputs: the mailbox and all mailboxes of its account. Returns the
/// mailbox's own delimiter, else the account's
/// ([`Store::account_delimiter`]), else [`FALLBACK_DELIMITER`].
pub fn delimiter_for(mailbox: &Mailbox, account_mailboxes: &[Mailbox]) -> char {
    mailbox.delimiter.or_else(|| delimiter_of_account(account_mailboxes)).unwrap_or(FALLBACK_DELIMITER)
}

/// A mailbox and the stored mailboxes below it, in tree order.
///
/// Inputs: the mailbox and all mailboxes of its account. Returns the mailbox
/// first, then its descendants, each before its own descendants and
/// siblings by name.
pub fn subtree_of(mailbox: &Mailbox, account_mailboxes: &[Mailbox]) -> Vec<Mailbox> {
    let delimiter = delimiter_for(mailbox, account_mailboxes);
    let mut below: Vec<Mailbox> =
        account_mailboxes.iter().filter(|m| is_below(&m.name, &mailbox.name, delimiter)).cloned().collect();
    below.sort_by(|a, b| a.name.split(delimiter).cmp(b.name.split(delimiter)));
    let mut tree = vec![mailbox.clone()];
    tree.extend(below);
    tree
}

impl Store {
    /// The admin counts, locked.
    ///
    /// Returns the guard. Taken only for a moment, never while waiting for
    /// the write lock.
    fn admin(&self) -> std::sync::MutexGuard<'_, MailboxAdmin> {
        self.mailbox_admin.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    /// Note what a sync pass knows of an account's folder changes.
    ///
    /// Input: the account. Read right before the pass reads the account's
    /// mailboxes, and handed to [`Store::apply_listing`] with the listing.
    /// Returns the epoch.
    pub fn mailbox_admin_epoch(&self, account: AccountId) -> MailboxAdminEpoch {
        MailboxAdminEpoch(self.admin().accounts.get(&account.0).map_or(0, |state| state.epoch))
    }

    /// Whether a folder change of an account is under way.
    ///
    /// Input: the account. Returns true while a [`MailboxAdminGuard`] of it
    /// is held.
    pub fn mailbox_admin_active(&self, account: AccountId) -> bool {
        self.admin().accounts.get(&account.0).is_some_and(|state| state.in_flight > 0)
    }

    /// Wait until no other folder change of an account is under way.
    ///
    /// Input: the account. Take the turn before the change is worked out from
    /// the stored names, and hold it until the store has the result; take no
    /// second one meanwhile. Changes go in the order they asked. The wait
    /// blocks no thread and is as long as the changes before this one take,
    /// so whoever holds a turn limits the time of every server command.
    /// Returns the turn.
    pub async fn mailbox_admin_turn(&self, account: AccountId) -> MailboxAdminTurn {
        let turn = self.admin().turns.entry(account.0).or_default().clone();
        MailboxAdminTurn { _held: turn.lock_owned().await }
    }

    /// Start a folder change (rename, move, delete) of an account.
    ///
    /// Input: the account. Take it after the change's turn
    /// ([`Store::mailbox_admin_turn`]) and before the first
    /// command goes to the server, and hold it until the store has the result. Returns the guard.
    pub fn begin_mailbox_admin(&self, account: AccountId) -> MailboxAdminGuard<'_> {
        let mut admin = self.admin();
        let state = admin.accounts.entry(account.0).or_default();
        state.in_flight += 1;
        state.epoch += 1;
        MailboxAdminGuard { store: self, account }
    }

    /// Record a complete LIST answer: retire the mailboxes it shows gone and
    /// add or update the ones it names, in one transaction.
    ///
    /// Inputs: the account, the epoch the pass noted before it read its
    /// mailboxes ([`Store::mailbox_admin_epoch`]), the mailboxes to retire
    /// (as [`Store::retire_mailboxes`]) and every selectable mailbox of the
    /// answer. When a folder change of the account is under way, or one
    /// began or ended since that epoch, the answer and the stored mailboxes
    /// the pass compared it with may be from either side of the change:
    /// nothing is retired and no mailbox is added, and only rows that exist
    /// under a listed name get its role and delimiter. Returns what was done.
    pub fn apply_listing(
        &self,
        account: AccountId,
        seen: MailboxAdminEpoch,
        gone: &[MailboxId],
        listed: &[ListedMailbox<'_>],
    ) -> Result<AppliedListing> {
        self.write(|tx| {
            let stale = {
                let admin = self.admin();
                let state = admin.accounts.get(&account.0).copied().unwrap_or_default();
                state.in_flight > 0 || state.epoch != seen.0
            };
            self.note_former_drafts(tx, account, listed)?;
            if !stale {
                let retired = self.retire_in(tx, gone)?;
                let mut mailboxes = Vec::with_capacity(listed.len());
                for mailbox in listed {
                    mailboxes.push(Some(upsert_listed(tx, account, mailbox.name, mailbox.role, mailbox.delimiter)?));
                }
                return Ok(AppliedListing { retired, mailboxes, stale });
            }
            let mut mailboxes = Vec::with_capacity(listed.len());
            for mailbox in listed {
                let id: Option<i64> = tx
                    .query_row(
                        "UPDATE mailbox SET role = ?3, delimiter = ?4 WHERE account_id = ?1 AND name = ?2 RETURNING id",
                        params![
                            account.0,
                            mailbox.name,
                            mailbox.role.map(MailboxRole::as_str),
                            mailbox.delimiter.map(String::from)
                        ],
                        |row| row.get(0),
                    )
                    .optional()?;
                mailboxes.push(id.map(MailboxId));
            }
            Ok(AppliedListing { retired: Vec::new(), mailboxes, stale })
        })
    }

    /// Record the mailboxes of a LIST answer that a folder change is worked
    /// out from: add or update the ones it names, in one transaction.
    ///
    /// Inputs: the account and the mailboxes. For a change that has its turn
    /// and its guard ([`Store::mailbox_admin_turn`],
    /// [`Store::begin_mailbox_admin`]) since before it sent `LIST`, so no
    /// other change made the answer old. Retires nothing; that is left to
    /// the next sync pass ([`Store::apply_listing`]).
    pub fn record_listing(&self, account: AccountId, listed: &[ListedMailbox<'_>]) -> Result<()> {
        self.write(|tx| {
            self.note_former_drafts(tx, account, listed)?;
            for mailbox in listed {
                upsert_listed(tx, account, mailbox.name, mailbox.role, mailbox.delimiter)?;
            }
            Ok(())
        })
    }

    /// Remember that a listing has a stored Drafts mailbox as another kind.
    ///
    /// Inputs: the transaction, the account and the listing, before it is
    /// recorded. For [`Store::take_drafts_changed`].
    fn note_former_drafts(&self, tx: &Transaction<'_>, account: AccountId, listed: &[ListedMailbox<'_>]) -> Result<()> {
        let drafts = tx
            .prepare_cached("SELECT name FROM mailbox WHERE account_id = ?1 AND role = 'drafts'")?
            .query_map([account.0], |row| row.get(0))?
            .collect::<rusqlite::Result<Vec<String>>>()?;
        let is_former = |mailbox: &ListedMailbox<'_>| {
            mailbox.role != Some(MailboxRole::Drafts) && drafts.iter().any(|name| name == mailbox.name)
        };
        if listed.iter().any(is_former) {
            self.admin().accounts.entry(account.0).or_default().drafts_changed = true;
        }
        Ok(())
    }

    /// Whether a Drafts mailbox of an account became another kind since this
    /// was last asked.
    ///
    /// Input: the account. For a sync pass that has read every mailbox: which
    /// messages are still drafts is known then. Kept in memory only; when the
    /// app starts, all uncounted mail is looked at anyway.
    pub fn take_drafts_changed(&self, account: AccountId) -> bool {
        self.admin().accounts.get_mut(&account.0).is_some_and(|state| std::mem::take(&mut state.drafts_changed))
    }

    /// A mailbox and the stored mailboxes below it.
    ///
    /// Input: the mailbox. Returns it first, then its descendants in tree
    /// order ([`subtree_of`]), or [`StoreError::NotFound`].
    pub fn mailbox_subtree(&self, mailbox: MailboxId) -> Result<Vec<Mailbox>> {
        let row = self.mailbox(mailbox)?;
        let all = self.mailboxes(row.account)?;
        Ok(subtree_of(&row, &all))
    }

    /// Whether local work waits on any of some mailboxes.
    ///
    /// Input: the mailboxes. Returns true when one of them has a pending
    /// queued action from or into it, or a local placeholder copy: what
    /// [`Store::retire_mailboxes`] waits for, and why a folder is not
    /// renamed or deleted yet.
    pub fn mailboxes_have_local_work(&self, mailboxes: &[MailboxId]) -> Result<bool> {
        self.write(|tx| {
            for mailbox in mailboxes {
                if mailbox_has_local_work(tx, *mailbox)? {
                    return Ok(true);
                }
            }
            Ok(false)
        })
    }

    /// What deleting a folder would take with it.
    ///
    /// Input: the folder. Looks at the store only. Returns the conversations
    /// with a copy in it or below it, the folders with their UIDVALIDITY as of
    /// the last sync and the rules that file into any of them, or
    /// [`StoreError::NotFound`].
    pub fn mailbox_delete_summary(&self, mailbox: MailboxId) -> Result<MailboxDeleteSummary> {
        let row = self.mailbox(mailbox)?;
        let all = self.mailboxes(row.account)?;
        let delimiter = delimiter_for(&row, &all);
        let tree = subtree_of(&row, &all);
        let ids: Vec<MailboxId> = tree.iter().map(|m| m.id).collect();
        let list = id_list(&ids);
        let (conversations, rules) = self.read(|conn| {
            let conversations = count_conversations(conn, &ids)?;
            let rules: i64 = conn.query_row(
                &format!("SELECT COUNT(DISTINCT rule_id) FROM rule_action WHERE mailbox_id IN ({list})"),
                [],
                |r| r.get(0),
            )?;
            Ok((conversations, rules))
        })?;
        let prefix_len = row.name.len() + delimiter.len_utf8();
        let subfolders = tree[1..].iter().map(|m| decode_mailbox_name(&m.name[prefix_len..])).collect();
        let folders = tree.iter().map(|m| FolderToDelete { id: m.id, uidvalidity: m.uidvalidity }).collect();
        Ok(MailboxDeleteSummary { folders, conversations, subfolders, rules: rules as u64 })
    }

    /// How many conversations have a copy in any of some mailboxes.
    ///
    /// Input: the mailboxes. Returns the number, 0 for none.
    pub fn conversations_in(&self, mailboxes: &[MailboxId]) -> Result<u64> {
        self.read(|conn| count_conversations(conn, mailboxes))
    }

    /// Give a folder and its subfolders their names after a rename on the
    /// server (also one that moved the folder to another parent), and point
    /// saved searches at the new name, in one transaction.
    ///
    /// Inputs: the folder, its name as the caller read it (the rename is
    /// refused with [`StoreError::NotFound`] when the row has another name
    /// by now), the new name as the server lists it with the delimiter of its
    /// hierarchy (`None` keeps the stored one), and a function that
    /// rewrites a saved search's query for the new name (`None` when the
    /// query does not name the folder). Every stored mailbox below the old
    /// name (with the folder's delimiter, [`delimiter_for`]) has the old
    /// name at its start replaced. Copies, the sync cursor, rules and queued
    /// actions keep pointing at the same rows. A rewritten query that would
    /// equal another saved search with the same order is left as it was.
    /// A sync pass downloading one of the renamed folders finds its fence
    /// broken by the new name and leaves it. Returns the renamed mailboxes
    /// and how many saved searches were rewritten.
    pub fn rename_mailbox_tree(
        &self,
        mailbox: MailboxId,
        old_name: &str,
        (new_name, delimiter): (&str, Option<char>),
        rewrite_query: &dyn Fn(&str) -> Option<String>,
    ) -> Result<MailboxRenamed> {
        self.write(|tx| {
            let row = mailbox_in(tx, mailbox)?.ok_or(StoreError::NotFound("mailbox"))?;
            if row.name != old_name {
                return Err(StoreError::NotFound("mailbox"));
            }
            let all = mailboxes_in(tx, row.account)?;
            let tree = subtree_of(&row, &all);
            let renamed = tree.iter().map(|member| member.id).collect();
            // A folder that moves up can get the name of another one in the
            // tree ("A/A/A/z" that of "A/A/z" when "A/A" becomes "A"). That
            // name is shorter than its own, so with the shortest names first
            // it is free by then.
            let mut order: Vec<&Mailbox> = tree.iter().collect();
            order.sort_by_key(|member| member.name.len());
            for member in order {
                let name = format!("{new_name}{}", &member.name[old_name.len()..]);
                tx.execute(
                    "UPDATE mailbox SET name = ?2, delimiter = COALESCE(?3, delimiter) WHERE id = ?1",
                    params![member.id.0, name, delimiter.map(String::from)],
                )?;
            }
            let searches: Vec<(i64, String)> = {
                let mut stmt = tx.prepare("SELECT id, query FROM saved_search ORDER BY id")?;
                let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
                rows.collect::<rusqlite::Result<_>>()?
            };
            let mut saved_searches = 0;
            for (id, query) in searches {
                let Some(rewritten) = rewrite_query(&query) else { continue };
                if rewritten != query {
                    saved_searches += tx.execute(
                        "UPDATE OR IGNORE saved_search SET query = ?2 WHERE id = ?1",
                        params![id, rewritten],
                    )?;
                }
            }
            Ok(MailboxRenamed { mailboxes: renamed, saved_searches })
        })
    }
}

/// Read one mailbox inside a transaction.
///
/// Inputs: the transaction and the id. Returns the row, or `None`.
fn mailbox_in(tx: &Transaction<'_>, mailbox: MailboxId) -> Result<Option<Mailbox>> {
    let sql = format!("SELECT {MAILBOX_COLUMNS} FROM mailbox WHERE id = ?1");
    tx.query_row(&sql, [mailbox.0], mailbox_from_row).optional()?.transpose()
}

/// Read an account's mailboxes inside a transaction.
///
/// Inputs: the transaction and the account. Returns the rows by name.
fn mailboxes_in(tx: &Transaction<'_>, account: AccountId) -> Result<Vec<Mailbox>> {
    let sql = format!("SELECT {MAILBOX_COLUMNS} FROM mailbox WHERE account_id = ?1 ORDER BY name");
    let mut stmt = tx.prepare(&sql)?;
    let rows = stmt.query_map([account.0], mailbox_from_row)?.collect::<rusqlite::Result<Vec<_>>>()?;
    rows.into_iter().collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A stored mailbox of account 1.
    fn row(id: i64, name: &str, delimiter: Option<char>) -> Mailbox {
        Mailbox {
            id: MailboxId(id),
            account: AccountId(1),
            name: name.into(),
            role: None,
            uidvalidity: None,
            uidnext: None,
            highestmodseq: None,
            delimiter,
        }
    }

    #[test]
    fn below_means_under_the_delimiter_not_a_longer_name() {
        assert!(is_below("Projects/2026", "Projects", '/'));
        assert!(is_below("Projects/2026/Q1", "Projects", '/'));
        assert!(!is_below("Projects 2026", "Projects", '/'));
        assert!(!is_below("Projects", "Projects", '/'));
        assert!(!is_below("Projects/", "Projects", '/'));
        assert!(is_below("INBOX.Work", "INBOX", '.'));
        assert!(!is_below("INBOX/Work", "INBOX", '.'));
    }

    #[test]
    fn a_subtree_is_in_tree_order_and_uses_the_accounts_delimiter_when_its_own_is_unknown() {
        let all = [
            row(1, "A", None),
            row(2, "A.b", Some('.')),
            row(3, "A.b.c", Some('.')),
            row(4, "A-b", Some('.')),
            row(5, "A.a", Some('.')),
            row(6, "B", Some('.')),
        ];
        let names: Vec<String> = subtree_of(&all[0], &all).into_iter().map(|m| m.name).collect();
        assert_eq!(names, ["A", "A.a", "A.b", "A.b.c"]);
        assert_eq!(delimiter_for(&all[0], &all), '.');
        assert_eq!(delimiter_for(&row(9, "X", None), &[]), FALLBACK_DELIMITER);
    }
}
