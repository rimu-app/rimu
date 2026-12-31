//! One full sync pass of an account over IMAP.
//!
//! The algorithm works on every server: compare UID lists, download what is
//! missing newest-first, drop what is gone and refresh flags. A mailbox that
//! is certain to be unchanged is skipped (see [`is_unchanged`]).

use std::collections::{HashMap, HashSet};

use async_imap::imap_proto::{MailboxDatum, MailboxListData, Response, Status};
use async_imap::types::Flag;
use async_imap::Session;
use rimu_core::{Core, RulesReport};
use rimu_store::{
    AccountId, Arrival, Fenced, Flags, ListedMailbox, Location, Mailbox, MailboxId, MailboxRole, OutboxId, PassFence,
    StoreError, Superseded, SyncCursor,
};

use crate::actions::flush_fenced;
use crate::commands::{self, refusal, Fetched};
use crate::connect::ImapStream;
use crate::copied_moves;
use crate::drafts::{settle_drafts, sync_drafts_to};
use crate::error::{Result, SyncError};
use crate::forwarded::is_forwarded_keyword;
use crate::kept_files;
use crate::roles::{classify, roles_by_name, Listing};
use crate::smtp::{read_failure, ReadFailure};
use crate::timeout::{self, within};

/// Most messages downloaded per FETCH command.
const FETCH_BATCH: usize = 50;
/// Most bytes downloaded per FETCH command, so a run of large attachments
/// is not held in memory all at once. One message alone may exceed it.
const FETCH_BATCH_BYTES: u64 = 16 * 1024 * 1024;
/// UIDs per command when asking for message sizes.
const SIZE_CHUNK: usize = 1000;

/// What one sync pass did.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SyncReport {
    /// Mailboxes visited.
    pub mailboxes: usize,
    /// Mailboxes the server refused to open (NO or BAD). Their stored mail
    /// and cursor are as they were; the next pass tries them again.
    pub mailboxes_refused: usize,
    /// Local drafts dropped, or kept as a message of their own, because
    /// another client changed, sent or deleted them.
    pub drafts_settled: usize,
    /// Copies downloaded.
    pub downloaded: usize,
    /// Downloads that were new messages (not just another copy).
    pub new_messages: usize,
    /// Copies whose flags changed.
    pub flag_changes: usize,
    /// Copies that disappeared from a mailbox.
    pub removed_copies: usize,
    /// Messages deleted because no copy was left anywhere.
    pub deleted_messages: usize,
    /// Messages the server returned that could not be parsed.
    pub unparseable: usize,
    /// Queued user actions the server accepted.
    pub actions_applied: usize,
    /// Queued user actions the server refused (rolled back locally), and
    /// undone ones that stand because nothing told which copy they had made.
    pub actions_rejected: usize,
    /// Sent messages copied into the Sent mailbox.
    pub sent_copies: usize,
    /// The outbox entries of sent messages that could not be copied because
    /// their stored file is missing or damaged. They were delivered; the
    /// copy is tried again at every pass.
    pub sent_copies_unreadable: Vec<OutboxId>,
    /// Draft versions uploaded to the Drafts mailbox.
    pub drafts_uploaded: usize,
    /// Sent or discarded drafts removed from the Drafts mailbox.
    pub drafts_removed: usize,
    /// Copies recorded without downloading, because the server proved they
    /// are a message already stored (Gmail labels).
    pub linked: usize,
    /// Copies stored from files that were still on this Mac, after the
    /// database was made anew, instead of being downloaded.
    pub kept: usize,
    /// The mailboxes in which moves without `MOVE` left a copy that the
    /// server never named, one for each message. The copies stay: nothing
    /// tells them from another client's.
    pub copies_left: Vec<MailboxId>,
    /// Mailboxes deleted from the store because the server no longer lists
    /// them (deleted or renamed elsewhere; see `gone_from_listing`).
    pub mailboxes_retired: usize,
    /// What the account's mail rules did with the new mail in the Inbox:
    /// per rule, how many messages it matched and acted on. The rules have
    /// run by the time the report is returned, so a message a rule archived
    /// or marked "don't notify" is no longer among
    /// `Store::inbox_messages_after`.
    pub rules: RulesReport,
}

/// Sync every mailbox of an account once.
///
/// Inputs: the core to write into, the account the session belongs to and an
/// authenticated session. Queued user actions that are due are sent first;
/// the download itself opens mailboxes read-only. New mail in the Inbox goes
/// through the account's rules (see `sync_mailbox`) and what they queued
/// is sent before the other mailboxes are looked at. Messages that lost their last copy are deleted at the end
/// of the pass, which lets a move between mailboxes keep the stored message.
/// A mailbox the server refuses to open is logged and left as it is, and the
/// others are synced ([`SyncReport::mailboxes_refused`]). Returns a report of
/// what changed, or an error when the connection is lost or a time limit
/// passes, and also when the Inbox, or every mailbox, was refused: the
/// account is not up to date then, though the others were synced.
pub async fn sync_account<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
) -> Result<SyncReport> {
    sync_account_with(core, account, session, &|_| {}).await
}

/// How far a sync pass has come.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SyncProgress {
    /// The mailbox being worked on.
    pub mailbox: String,
    /// Messages stored locally so far, across the account. On Gmail, where
    /// one message appears in several label folders, each message counts
    /// once; elsewhere every folder's copy counts.
    pub done: u64,
    /// Messages the server holds, across the account, counted the same way
    /// when the pass started. Mail arriving during the pass is not added, so
    /// `done` is capped at this value.
    pub total: u64,
}

/// Counts stored messages during a pass and reports them.
pub(crate) struct Tracker<'a> {
    /// Where progress goes.
    on_progress: &'a (dyn Fn(&SyncProgress) + Send + Sync),
    /// Messages stored so far.
    done: u64,
    /// Messages on the server.
    total: u64,
    /// Whether a copy linked to an already stored message counts as
    /// progress: yes when every folder copy counts, no when each message
    /// counts once (Gmail).
    pub(crate) counts_links: bool,
}

impl<'a> Tracker<'a> {
    /// A tracker that reports to `on_progress`, starting from given counts.
    ///
    /// Inputs: where progress goes, what is stored and what the server holds
    /// (in the same unit), and whether linked copies count.
    pub(crate) fn new(
        on_progress: &'a (dyn Fn(&SyncProgress) + Send + Sync),
        done: u64,
        total: u64,
        counts_links: bool,
    ) -> Self {
        Self { on_progress, done, total, counts_links }
    }

    /// Add newly stored copies and report.
    ///
    /// Inputs: the mailbox being synced and how many copies were just stored.
    pub(crate) fn advance(&mut self, mailbox: &str, stored: usize) {
        self.done += stored as u64;
        (self.on_progress)(&SyncProgress {
            mailbox: mailbox.to_string(),
            done: self.done.min(self.total),
            total: self.total,
        });
    }
}

/// Order in which mailboxes are synced: what the user looks at first comes first.
fn sync_rank(role: Option<MailboxRole>) -> u8 {
    match role {
        Some(MailboxRole::Inbox) => 0,
        Some(MailboxRole::Sent) => 1,
        Some(MailboxRole::Drafts) => 2,
        None => 3,
        Some(MailboxRole::Archive) => 4,
        Some(MailboxRole::All) => 5,
        Some(MailboxRole::Junk) => 6,
        Some(MailboxRole::Trash) => 7,
    }
}

/// Sync every mailbox of an account once, reporting progress.
///
/// Like [`sync_account`], with a callback that is called after every batch
/// of downloaded messages and after every mailbox. The inbox is synced first
/// and each mailbox newest first, so the caller can index and show mail
/// while the pass is still running. The pass is for the account that has
/// this id when it starts (see `sync_fenced`).
pub async fn sync_account_with<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    on_progress: &(dyn Fn(&SyncProgress) + Send + Sync),
) -> Result<SyncReport> {
    let fence = blocking(|| core.store().fence_account(account, None))?;
    sync_fenced(core, &fence, session, on_progress).await
}

/// [`sync_account_with`] for the account of a fence.
///
/// Inputs: the fence taken on the account before the pass read anything of
/// it ([`rimu_store::Store::fence_account`]), the session and the progress
/// callback. Every store write of the pass is checked against the fence
/// (each mailbox's download against a fence of its own, see
/// [`sync_mailbox`]): once the account was removed (and its ids possibly
/// given to a new account) the pass stores nothing more and ends with
/// [`StoreError::NotFound`]. Returns as [`sync_account_with`].
pub(crate) async fn sync_fenced<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    session: &mut Session<S>,
    on_progress: &(dyn Fn(&SyncProgress) + Send + Sync),
) -> Result<SyncReport> {
    let account = fence.account();
    let mut report = SyncReport::default();
    // Local changes go up first, so the download below sees their result.
    let flushed = flush_fenced(core, fence, session, unix_now()).await?;
    report.actions_applied = flushed.applied;
    report.actions_rejected = flushed.rejected;
    // Noted before the mailboxes are read: a folder the user renames or
    // deletes from here on makes this pass's listing stale (see
    // `Store::apply_listing`), whichever side of the change it saw.
    let admin_epoch = core.store().mailbox_admin_epoch(account);
    // Read before LIST is sent: a folder the app creates meanwhile (its row
    // appears once the server took the CREATE) may be missing from the
    // answer, and only mailboxes known here can be retired below.
    let known = blocking(|| core.store().mailboxes(account))?;
    let listing_start = blocking(|| core.store().start_reading())?;
    let names = within("listing mailboxes", timeout::COMMAND, list_mailboxes(session)).await?;
    // Record every mailbox before touching any, so a first sync already
    // knows where Sent is.
    let listed = listed_roles(&names);
    let delimiters: HashMap<&str, Option<char>> =
        names.iter().map(|(name, listing)| (name.as_str(), listing.delimiter)).collect();
    // Mailboxes deleted or renamed elsewhere go now, before any mailbox is
    // synced, so this pass's rules already see their folder gone and the
    // purge at the end takes the messages that were only there. Retiring
    // and recording happen in one transaction, which a folder change made
    // by this app meanwhile turns into an update of known rows only.
    let gone = gone_from_listing(&known, &listed);
    let entries: Vec<ListedMailbox<'_>> = listed
        .iter()
        .map(|(name, role)| ListedMailbox { name, role: *role, delimiter: delimiters.get(name).copied().flatten() })
        .collect();
    let applied = account_write(core, fence, || core.store().apply_listing(account, admin_epoch, &gone, &entries))?;
    if applied.stale {
        tracing::info!(
            "a folder was renamed or deleted during the listing; new and gone folders wait for the next sync"
        );
    }
    for id in &applied.retired {
        let name = known.iter().find(|m| m.id == *id).map_or("", |m| m.name.as_str());
        tracing::info!(mailbox = name, "mailbox no longer on the server, removed");
    }
    report.mailboxes_retired = applied.retired.len();
    // Sent mail is filed where the server says Sent is now: a stored Sent it
    // replaced may still be here, kept for a copy waiting on it.
    let listed_sent = listed.iter().find(|(_, role)| *role == Some(MailboxRole::Sent)).map(|(name, _)| *name);
    let listed_drafts = listed.iter().find(|(_, role)| *role == Some(MailboxRole::Drafts)).map(|(name, _)| *name);
    let mut selectable = Vec::new();
    for ((name, role), mailbox) in listed.iter().zip(applied.mailboxes) {
        if let Some(mailbox) = mailbox {
            selectable.push((sync_rank(*role), mailbox, *name));
        }
    }
    selectable.sort_by_key(|(rank, mailbox, _)| (*rank, mailbox.0));
    // Sent mail and drafts are read by account id and go to this server:
    // not once the id may be another account's.
    if core.store().fence_broken(fence).is_some() {
        return Err(account_removed());
    }
    let filed = file_sent_mail(core, account, session, listed_sent).await?;
    report.sent_copies = filed.copied;
    report.sent_copies_unreadable = filed.unreadable;
    let drafts = sync_drafts_to(core, account, session, listed_drafts).await?;
    report.drafts_uploaded = drafts.uploaded;
    report.drafts_removed = drafts.removed;
    let gmail = is_gmail(session).await?;
    // Count what the server holds and what is already here, for progress.
    // On Gmail every message is in All Mail, Spam or Trash exactly once and
    // again under each of its labels, so only those three are counted and
    // progress is in messages; elsewhere every folder's copies are counted.
    let roles = blocking(|| core.store().mailboxes(account))?;
    let role_of = |id: MailboxId| roles.iter().find(|m| m.id == id).and_then(|m| m.role);
    let each_message_once = gmail && selectable.iter().any(|(_, id, _)| role_of(*id) == Some(MailboxRole::All));
    let (mut done, mut total) = (0u64, 0u64);
    for (_, mailbox, name) in &selectable {
        let holds_each_once =
            matches!(role_of(*mailbox), Some(MailboxRole::All | MailboxRole::Junk | MailboxRole::Trash));
        if each_message_once && !holds_each_once {
            continue;
        }
        let counting = within("counting messages", timeout::COMMAND, session.status(name, "(MESSAGES)")).await;
        let status = match refusal(counting)? {
            Ok(status) => status,
            Err(reason) => {
                // Only the progress needs the count: opening it is tried below.
                tracing::warn!(mailbox = name, reason, "the server refused to count a mailbox's messages");
                continue;
            }
        };
        total += u64::from(status.exists);
        if !each_message_once {
            done += u64::from(blocking(|| core.store().mailbox_counts(*mailbox))?.0);
        }
    }
    if each_message_once {
        done = blocking(|| core.store().account_message_count(account))?;
    }
    let mut tracker = Tracker::new(on_progress, done, total, !each_message_once);
    // New mail stored up to here that this pass does not find in the Inbox
    // (synced first) never was there: rules will not run on it later.
    let stored_before = blocking(|| core.store().latest_message_id())?;
    // What is in a mailbox that is not read to its end is not known, so
    // nothing is given up for not being there. Those the server no longer
    // lists hold nothing.
    if !applied.stale {
        account_write(core, fence, || core.store().mailboxes_are_gone(&gone, listing_start))?;
    }
    let mut all_searched = true;
    let mut inbox_refused: Option<SyncError> = None;
    let mut last_refused: Option<SyncError> = None;
    for (_, mailbox, name) in selectable {
        let started = std::time::Instant::now();
        let ran_before = report.rules.applied();
        let is_inbox = role_of(mailbox) == Some(MailboxRole::Inbox);
        match sync_mailbox(core, fence, mailbox, name, gmail, session, &mut report, &mut tracker).await? {
            Visit::Searched => {
                if blocking(|| core.store().settle_former_drafts(mailbox))? {
                    blocking(|| core.count_people_of(account))?;
                }
                if is_inbox {
                    account_write(core, fence, || core.store().settle_fresh_arrivals(account, stored_before))?;
                }
            }
            Visit::Cut => all_searched = false,
            Visit::Refused(e) => {
                tracing::warn!(mailbox = name, error = %e, "the server refused to open a mailbox; left for the next sync");
                report.mailboxes_refused += 1;
                all_searched = false;
                if is_inbox {
                    inbox_refused = Some(e);
                } else {
                    last_refused = Some(e);
                }
                continue;
            }
        }
        if role_of(mailbox) == Some(MailboxRole::Drafts) {
            // Sent was synced before it, so a draft sent elsewhere is known.
            report.drafts_settled += settle_drafts(core, account, session, mailbox, name).await?;
        }
        if is_inbox && report.rules.applied() > ran_before {
            // What the rules queued goes up now, so the server (and the
            // other mailboxes of this pass) see the labels and moves.
            let flushed = flush_fenced(core, fence, session, unix_now()).await?;
            report.actions_applied += flushed.applied;
            report.actions_rejected += flushed.rejected;
        }
        tracker.advance(name, 0);
        tracing::debug!(mailbox = name, elapsed = ?started.elapsed(), "mailbox synced");
        report.mailboxes += 1;
    }
    // A move undone while it was sent goes back once its new place is known.
    let undone = account_write(core, fence, || core.store().settle_undone_actions(account))?;
    report.actions_rejected += undone.given_up;
    if undone.ready > 0 {
        let flushed = flush_fenced(core, fence, session, unix_now()).await?;
        report.actions_applied += flushed.applied;
        report.actions_rejected += flushed.rejected;
    }
    // Nor does a copy stay that a refused move made. A pass that fails below
    // reports nothing, so what it would tell waits for the next one.
    report.copies_left = copied_moves::settle(core, fence, session, account, inbox_refused.is_none()).await?;
    let purge = || if all_searched { core.purge_deleted(account) } else { core.purge_deleted_so_far(account) };
    report.deleted_messages = account_write(core, fence, purge)?.len();
    // An account whose Inbox (or nothing at all) could be read is not up to
    // date, whatever the other mailboxes brought: the round failed.
    match (inbox_refused, last_refused) {
        (Some(e), _) => Err(e),
        (None, Some(e)) if report.mailboxes == 0 => Err(e),
        (None, Some(_) | None) => Ok(report),
    }
}

/// The error that ends a pass whose account was removed while it ran.
///
/// Returns [`StoreError::NotFound`] for the account, as the store gives for
/// any write to a removed account.
pub(crate) fn account_removed() -> SyncError {
    StoreError::NotFound("account").into()
}

/// Run account-wide store writes of a pass under its fence.
///
/// Inputs: the core, the pass's fence on its account and the writes (store
/// or core calls). Returns their result, their own error, or
/// [`account_removed`] when the account was removed since the fence was taken.
fn account_write<T, E>(core: &Core, fence: &PassFence, write: impl FnOnce() -> std::result::Result<T, E>) -> Result<T>
where
    SyncError: From<E>,
{
    match blocking(|| core.store().fenced(fence, write))? {
        Fenced::Done(value) => Ok(value),
        Fenced::Superseded(Superseded::AccountRemoved | Superseded::MailboxChanged) => Err(account_removed()),
    }
}

/// Run one store write of a mailbox's download under the mailbox's fence.
///
/// Inputs: the core, the mailbox's fence, its name (for the log) and the
/// write. Returns `Some` with the write's result; `None` when another pass
/// renumbered or retired the mailbox since the fence was taken, after which
/// this pass leaves the mailbox alone; or an error (the account removed
/// meanwhile is [`account_removed`]).
pub(crate) fn mailbox_write<T, E>(
    core: &Core,
    fence: &PassFence,
    name: &str,
    write: impl FnOnce() -> std::result::Result<T, E>,
) -> Result<Option<T>>
where
    SyncError: From<E>,
{
    match blocking(|| core.store().fenced(fence, write))? {
        Fenced::Done(value) => Ok(Some(value)),
        Fenced::Superseded(reason) => superseded(reason, name).map(|()| None),
    }
}

/// What a pass does when a fence of its no longer holds.
///
/// Inputs: why, and the mailbox's name for the log. A mailbox another pass
/// renumbered or retired is left to that pass: this one stops working on it
/// and goes on with the next. A removed account ends the pass. Returns
/// `Ok(())` to go on, or [`account_removed`].
pub(crate) fn superseded(reason: Superseded, name: &str) -> Result<()> {
    match reason {
        Superseded::AccountRemoved => Err(account_removed()),
        Superseded::MailboxChanged => {
            tracing::info!(mailbox = name, "the mailbox changed under another sync; leaving it to that one");
            Ok(())
        }
    }
}

/// List every mailbox of the account: `LIST "" "*"`, read to its end.
///
/// Input: the session. `Session::list` of async-imap ends its stream at the
/// command's tagged answer whatever it says and also when the connection
/// closes between two lines, so a refused or cut-off listing would look
/// like a complete one with mailboxes missing. This reads the answer itself
/// and returns the names only once the server ended it with OK. Returns each
/// mailbox's name as listed and what its attributes say ([`classify`]); a
/// NO or BAD answer is [`async_imap::error::Error::No`] or `Bad`, and a
/// connection that closes first is `ConnectionLost`.
pub(crate) async fn list_mailboxes<S: ImapStream>(session: &mut Session<S>) -> Result<Vec<(String, Listing)>> {
    let tag = session.run_command("LIST \"\" \"*\"").await?;
    let mut names = Vec::new();
    loop {
        let Some(response) = session.read_response().await? else {
            return Err(async_imap::error::Error::ConnectionLost.into());
        };
        match response.parsed() {
            Response::MailboxData(MailboxDatum::List(MailboxListData { name_attributes, name, delimiter })) => {
                let mut listing = classify(name, name_attributes);
                listing.delimiter = delimiter.as_deref().and_then(|text| text.chars().next());
                names.push((name.to_string(), listing));
            }
            Response::Done { tag: done, status, outcome } if *done == tag => {
                let said = outcome.information.as_deref().unwrap_or_default().to_string();
                return match status {
                    Status::Ok => Ok(names),
                    Status::No => Err(async_imap::error::Error::No(said).into()),
                    Status::Bad | Status::PreAuth | Status::Bye => Err(async_imap::error::Error::Bad(said).into()),
                };
            }
            // Anything else the server says meanwhile (new mail in a
            // selected mailbox, another command's answer) is not part of
            // the listing; `Response` is an open set from imap-proto.
            _ => {}
        }
    }
}

/// The mailboxes of a LIST answer that hold mail, with their roles.
///
/// Input: every mailbox of the answer. Leaves out the containers (not
/// selectable). A role is the one the server declares or, as a server that
/// marks no archive (some iCloud accounts) or none of its folders still has
/// folders with the usual names, the one the name stands for
/// ([`roles_by_name`]). Returns the names with their roles, in order.
pub(crate) fn listed_roles(names: &[(String, Listing)]) -> Vec<(&str, Option<MailboxRole>)> {
    let mut listed: Vec<(&str, Option<MailboxRole>)> = names
        .iter()
        .filter(|(_, listing)| listing.selectable)
        .map(|(name, listing)| (name.as_str(), listing.role))
        .collect();
    roles_by_name(&mut listed, listing_delimiter(names));
    listed
}

/// The hierarchy delimiter of an account, from a LIST answer.
///
/// Input: every mailbox of the answer. Returns the Inbox's delimiter when
/// the answer gives it one, else the one most mailboxes have (the smallest
/// character on a tie), or `None` when no line has one.
pub(crate) fn listing_delimiter(names: &[(String, Listing)]) -> Option<char> {
    if let Some(inbox) = names.iter().find(|(_, listing)| listing.role == Some(MailboxRole::Inbox)) {
        if inbox.1.delimiter.is_some() {
            return inbox.1.delimiter;
        }
    }
    let mut counts: Vec<(char, usize)> = Vec::new();
    for delimiter in names.iter().filter_map(|(_, listing)| listing.delimiter) {
        match counts.iter_mut().find(|(c, _)| *c == delimiter) {
            Some((_, count)) => *count += 1,
            None => counts.push((delimiter, 1)),
        }
    }
    counts.sort_by(|(a, count_a), (b, count_b)| count_b.cmp(count_a).then(a.cmp(b)));
    counts.first().map(|(c, _)| *c)
}

/// The stored mailboxes a complete LIST answer shows to be gone from the server.
///
/// Inputs: the account's mailboxes as stored before LIST was sent, and every
/// selectable mailbox of the answer with its role (after the archive found
/// by name). An answer without the Inbox is not trusted to be the whole
/// account (every account has one), so it gives nothing. Otherwise a stored
/// mailbox the answer does not name (exactly, as the store keeps it; a
/// `\Noselect` or `\NonExistent` entry holds no mail and does not count) is
/// gone, except:
/// - the Inbox, never;
/// - a mailbox with another role (Sent, Drafts, Archive, All Mail, Junk,
///   Trash) only when the answer names another mailbox with that role. The
///   app files sent mail, drafts and archived, deleted or spam mail by role,
///   and on Gmail All Mail holds every archived message: a role mailbox that
///   merely went missing (hidden from IMAP, a listing quirk) keeps its mail,
///   while one that was replaced (renamed, or Gmail's names after a language
///   change) goes.
///
/// Whether local work still waits on a mailbox is checked by
/// [`rimu_store::Store::retire_mailboxes`]. Returns the ids of the gone
/// mailboxes.
fn gone_from_listing(known: &[Mailbox], listed: &[(&str, Option<MailboxRole>)]) -> Vec<MailboxId> {
    let lists_role = |role: MailboxRole| listed.iter().any(|(_, listed_role)| *listed_role == Some(role));
    if !lists_role(MailboxRole::Inbox) {
        return Vec::new();
    }
    known
        .iter()
        .filter(|mailbox| !listed.iter().any(|(name, _)| *name == mailbox.name))
        .filter(|mailbox| match mailbox.role {
            None => true,
            Some(MailboxRole::Inbox) => false,
            Some(
                role @ (MailboxRole::Sent
                | MailboxRole::Drafts
                | MailboxRole::Trash
                | MailboxRole::Junk
                | MailboxRole::Archive
                | MailboxRole::All),
            ) => lists_role(role),
        })
        .map(|mailbox| mailbox.id)
        .collect()
}

/// What [`file_sent_mail`] did.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
struct FiledSentMail {
    /// Copies uploaded.
    copied: usize,
    /// Messages whose stored file could not be read; they wait.
    unreadable: Vec<OutboxId>,
}

/// Upload sent messages that still need a copy in the Sent mailbox.
///
/// Inputs: the core, the account, the session and the name of the mailbox
/// this pass's LIST gave the Sent role, if any. Only that one is a target:
/// a stored Sent mailbox the listing does not name was replaced, deleted or
/// hidden on the server (and stays in the store while its placeholder of
/// sent mail waits), so the entries wait for a pass whose listing has a
/// Sent mailbox. Servers such as Gmail file sent mail themselves and never
/// have entries here. An account that never had a Sent mailbox drops the
/// entries, since the message itself has been delivered. An APPEND the
/// server refuses (`NO`, `BAD`, before or after the message went) leaves
/// the entry waiting for the next pass and does not stop this one, and so
/// does a message whose stored file cannot be read: the entry stays as the
/// record that it was sent. A lost connection, a time limit or a failure of
/// the database does stop it. Returns what was done.
async fn file_sent_mail<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    listed_sent: Option<&str>,
) -> Result<FiledSentMail> {
    let mut filed = FiledSentMail::default();
    let waiting = blocking(|| core.store().outgoing_awaiting_copy(account))?;
    if waiting.is_empty() {
        return Ok(filed);
    }
    if listed_sent.is_none()
        && blocking(|| core.store().mailboxes(account))?.iter().any(|m| m.role == Some(MailboxRole::Sent))
    {
        tracing::warn!("the server lists no Sent mailbox; sent messages wait for their copy");
        return Ok(filed);
    }
    for item in waiting {
        if let Some(sent) = listed_sent {
            let raw = match blocking(|| core.store().outgoing_raw(item.id)) {
                Ok(raw) => raw,
                Err(e) => match read_failure(&e) {
                    ReadFailure::Gone => continue,
                    ReadFailure::Unreadable => {
                        tracing::warn!(outbox = item.id.0, error = %e, "a message was sent, but its copy could not be read");
                        filed.unreadable.push(item.id);
                        continue;
                    }
                    ReadFailure::Store => return Err(e.into()),
                },
            };
            let appended = commands::append(session, "copying a sent message", sent, "(\\Seen)", &raw).await;
            if let Err(reason) = refusal(appended)? {
                tracing::warn!(outbox = item.id.0, mailbox = sent, reason, "the server refused the sent copy");
                continue;
            }
            filed.copied += 1;
        } else {
            tracing::warn!(outbox = item.id.0, "no Sent mailbox; the sent message is not kept on the server");
        }
        blocking(|| core.store().finish_outgoing(item.id))?;
    }
    Ok(filed)
}

/// Sync one mailbox: download new copies, drop vanished ones, refresh flags;
/// for the Inbox, then run the account's rules on its new mail.
///
/// Inputs: the core, the pass's fence on its account, the mailbox's store
/// id and server name, whether the server is Gmail (see [`is_gmail`]), the
/// session, the report to add to and the progress tracker. The mailbox's
/// row is read with a fence of its own ([`rimu_store::Store::fence_mailbox`]),
/// which every write of the download is checked against: a mailbox that
/// another pass renumbered or retired meanwhile is left to that pass. The
/// rules step ([`Core::run_pending_rules`]) runs after every sync of the
/// Inbox, also one that found nothing, so mail left waiting by a crash is
/// picked up; it is left out when the server refused to open the Inbox, and
/// mail not found there waits on when the Inbox was not read to the end.
/// Returns how far it got, or an error on a lost
/// connection, a time limit or a store failure (a search or fetch the
/// server refuses is logged instead, see [`download_mailbox`]), and
/// [`account_removed`] once the account was removed; work done before the
/// failure is kept.
#[allow(clippy::too_many_arguments)]
pub(crate) async fn sync_mailbox<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    mailbox: MailboxId,
    name: &str,
    gmail: bool,
    session: &mut Session<S>,
    report: &mut SyncReport,
    tracker: &mut Tracker<'_>,
) -> Result<Visit> {
    let (mailbox_fence, stored) = match blocking(|| core.store().fence_mailbox(fence, mailbox, name))? {
        Fenced::Done(taken) => taken,
        Fenced::Superseded(reason) => return superseded(reason, name).map(|()| Visit::Cut),
    };
    // Both before the mailbox is opened: a flush beside this pass may record
    // a copy or have its last word on one from here on.
    let (start, local) =
        blocking(|| Ok::<_, StoreError>((core.store().start_reading()?, core.store().mailbox_copies(mailbox)?)))?;
    let status = match open_mailbox(core, &mailbox_fence, name, session).await? {
        Opening::Open(status) => status,
        Opening::Left => return Ok(Visit::Cut),
        Opening::Refused(e) => return Ok(Visit::Refused(e)),
    };
    let uidvalidity = status.uid_validity;
    let local = local.into_iter().collect();
    let visit =
        download_mailbox(core, &mailbox_fence, &stored, local, name, status, gmail, session, report, tracker).await?;
    if matches!(visit, Visit::Searched) {
        account_write(core, fence, || core.store().mailbox_was_read(mailbox, start, uidvalidity))?;
    }
    if stored.role == Some(MailboxRole::Inbox) {
        let run = || match visit {
            Visit::Searched => core.run_pending_rules(stored.account),
            Visit::Cut | Visit::Refused(_) => core.run_pending_rules_so_far(stored.account),
        };
        report.rules.absorb(account_write(core, fence, run)?);
    }
    Ok(visit)
}

/// Whether a pass got to read a mailbox.
#[derive(Debug)]
pub(crate) enum Visit {
    /// To the end: what the server has there is here now, and nothing else is.
    Searched,
    /// Only a part, because the server refused a search or a fetch, or not at
    /// all, because the mailbox was renamed, deleted or renumbered meanwhile.
    /// What is not here may be there.
    Cut,
    /// The server refused to open it, with this answer (NO or BAD). Nothing
    /// stored of it was touched.
    Refused(SyncError),
}

/// How opening a mailbox for its download ended.
enum Opening {
    /// It is open; what the server said about it.
    Open(async_imap::types::Mailbox),
    /// The app renamed or deleted it meanwhile: there is nothing to do.
    Left,
    /// The server refused to open it, with this answer (NO or BAD).
    Refused(SyncError),
}

/// Open a mailbox read-only for its download.
///
/// Inputs: the core, the mailbox's fence, its server name and the session.
/// After a refusal the connection is read up to the answer of a `NOOP`:
/// async-imap also takes an untagged NO, which is only a warning, for the
/// answer, and the rest of the real one must not be read as another
/// mailbox's. Returns how it ended, or an error on a lost connection, a time
/// limit or an answer without a UIDVALIDITY.
async fn open_mailbox<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    name: &str,
    session: &mut Session<S>,
) -> Result<Opening> {
    use async_imap::error::Error as ImapError;
    let status = match within("opening a mailbox", timeout::COMMAND, session.examine(name)).await {
        Ok(status) => status,
        Err(SyncError::Imap(e @ (ImapError::No(_) | ImapError::Bad(_)))) => {
            within("checking the connection", timeout::COMMAND, commands::noop(session)).await?;
            if matches!(e, ImapError::No(_)) && renamed_or_deleted(core, fence)? {
                // The user renamed or deleted it after this pass read its row:
                // the new name is synced next time, a deleted one is gone.
                tracing::info!(mailbox = name, error = %e, "the mailbox was renamed or deleted meanwhile; left");
                return Ok(Opening::Left);
            }
            return Ok(Opening::Refused(e.into()));
        }
        Err(e) => return Err(e),
    };
    if status.uid_validity.is_none() {
        // Every server gives it; a connection that closed during EXAMINE
        // reads as an empty answer, which must not pass for an empty mailbox.
        return Err(SyncError::Protocol(format!("no UIDVALIDITY for the mailbox {name}")));
    }
    Ok(Opening::Open(status))
}

/// How a copy found by a sync of a mailbox is to be stored: as new mail, or
/// as mail that was already there.
///
/// Inputs: the mailbox's stored UIDVALIDITY, whether a download of it ran to
/// the end under that one ([`Mailbox::download_finished`]; the cursor is
/// written last) and the UIDVALIDITY the server reports now. Without a
/// finished download this is the mailbox's first one, or one that was
/// interrupted and goes on: everything it finds was there before. The same
/// holds after the server renumbered the mailbox and it is downloaded again.
/// Returns [`Arrival::New`] only for a mailbox synced to the end before with
/// the same UIDVALIDITY.
fn arrival_for(stored_uidvalidity: Option<u32>, download_finished: bool, server_uidvalidity: Option<u32>) -> Arrival {
    if download_finished && stored_uidvalidity.is_some() && stored_uidvalidity == server_uidvalidity {
        Arrival::New
    } else {
        Arrival::Existing
    }
}

/// Whether the copies stored for a mailbox are of an earlier numbering of it.
///
/// Inputs: the stored UIDVALIDITY, the highest UID among the stored copies
/// (none without copies) and the UIDVALIDITY and UIDNEXT the server reports
/// now. With a UIDVALIDITY stored, any other one (or none) means the server
/// renumbered the mailbox. Copies without one were left by an earlier version
/// of the app, which stored it only at the end of a download: a first
/// download that did not finish. Their numbering is unknown: they are
/// certainly renumbered when one has a UID the server has not given out yet
/// (at or above its UIDNEXT); otherwise this cannot tell, and
/// [`stored_copies_match`] decides. Returns true when the copies must go.
fn renumbered(
    stored_uidvalidity: Option<u32>,
    highest_stored_uid: Option<u32>,
    server_uidvalidity: Option<u32>,
    server_uidnext: Option<u32>,
) -> bool {
    match (stored_uidvalidity, highest_stored_uid, server_uidnext) {
        (Some(stored), _, _) => server_uidvalidity != Some(stored),
        (None, Some(highest), Some(next)) => highest >= next,
        (None, Some(_), None) | (None, None, _) => false,
    }
}

/// What [`stored_copies_match`] found about copies stored without a
/// UIDVALIDITY.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CopiesCheck {
    /// Every copy the server answered for is the message stored for it, and
    /// every UID a queued action names was answered for: the copies are kept.
    Match,
    /// A copy is another message on the server now, or a UID a queued action
    /// names is gone: the mailbox is reset and downloaded again.
    Differ,
    /// The server refused part of the check and nothing it did answer
    /// differs: the mailbox is left as it is until the next pass.
    Unverified,
}

/// Whether copies an earlier version stored without a UIDVALIDITY are the
/// messages the server has under their UIDs now.
///
/// Inputs: the core, the mailbox, whether the server is Gmail and the
/// session, with the mailbox open. For every UID the store holds a copy of,
/// or a queued action names ([`rimu_store::Store::copy_identities`]), the
/// server is asked for the message's size, its `Message-ID` (in `ENVELOPE`)
/// and on Gmail its `X-GM-MSGID`, and each must be what the store has for
/// that message (a stored message without a `Message-ID` has a synthetic
/// one; the server's must be empty then). A copy the server no longer has
/// is not held against them (the sync drops it), but a UID a queued action
/// names must be there. No body is downloaded. The FETCH is read to its
/// tagged answer ([`commands::uid_fetch`]), so a cut-off answer is an error
/// rather than a short one. Returns [`CopiesCheck::Match`] when everything
/// matches (also when nothing is stored); [`CopiesCheck::Differ`] on any
/// difference, or a value the server leaves out of a response, after which
/// the copies are downloaded again; [`CopiesCheck::Unverified`] when the
/// server refused (NO or BAD) a FETCH whose whole responses showed no
/// difference, since a passing refusal should not force a download. A lost
/// connection, a time limit or a store failure is an error.
async fn stored_copies_match<S: ImapStream>(
    core: &Core,
    mailbox: MailboxId,
    gmail: bool,
    session: &mut Session<S>,
) -> Result<CopiesCheck> {
    let stored = blocking(|| core.store().copy_identities(mailbox))?;
    if stored.is_empty() {
        return Ok(CopiesCheck::Match);
    }
    let items = if gmail { "(UID RFC822.SIZE ENVELOPE X-GM-MSGID)" } else { "(UID RFC822.SIZE ENVELOPE)" };
    let by_uid: HashMap<u32, &rimu_store::CopyIdentity> = stored.iter().map(|copy| (copy.uid, copy)).collect();
    let mut answered: HashSet<u32> = HashSet::with_capacity(stored.len());
    let mut refused = false;
    for chunk in stored.chunks(SIZE_CHUNK) {
        let uids: Vec<u32> = chunk.iter().map(|copy| copy.uid).collect();
        let set = uid_set(&uids);
        let asking = commands::uid_fetch(session, &set, items);
        let answer = within("checking stored copies", timeout::TRANSFER, asking).await?;
        for fetch in &answer.fetches {
            let Some(uid) = fetch.uid else { continue };
            // A FETCH nobody asked for (a flag change) is not an answer.
            let Some(copy) = by_uid.get(&uid) else { continue };
            let same_id = same_message_id(&copy.message_id, fetch.envelope_message_id());
            let same_gmail_id = match (gmail, copy.gmail_id, fetch.gmail_msg_id()) {
                (true, Some(stored_id), Some(server_id)) => stored_id == *server_id,
                (true, Some(_), None) => false,
                (true, None, _) | (false, _, _) => true,
            };
            if fetch.size.map(u64::from) != Some(copy.size) || !same_id || !same_gmail_id {
                tracing::info!(mailbox = mailbox.0, uid, "a stored copy is another message on the server now");
                return Ok(CopiesCheck::Differ);
            }
            answered.insert(uid);
        }
        if let Some(reason) = &answer.refused {
            tracing::warn!(mailbox = mailbox.0, reason, "the server refused to describe stored copies");
            refused = true;
        }
    }
    if refused {
        return Ok(CopiesCheck::Unverified);
    }
    if stored.iter().any(|copy| copy.acted_on && !answered.contains(&copy.uid)) {
        return Ok(CopiesCheck::Differ);
    }
    Ok(CopiesCheck::Match)
}

/// Whether a stored `Message-ID` is the one the server reports.
///
/// Inputs: the stored id (bare, or synthetic for a message without one)
/// and the server's raw `ENVELOPE` value, if any, which is compared as ids
/// are stored ([`rimu_model::message_id_as_kept`]). Returns true when they
/// are the same id, or both say the message has none.
fn same_message_id(stored: &str, server: Option<&[u8]>) -> bool {
    let server = server.map(|raw| String::from_utf8_lossy(raw).into_owned()).unwrap_or_default();
    let server = rimu_model::message_id_as_kept(&server);
    // A draft made from such a message was uploaded with the synthetic id.
    server == stored || (server.is_empty() && rimu_model::synthetic_id_tail(stored).is_some())
}

/// Whether a mailbox the server refused to open was renamed or deleted by
/// the app after the pass read its row.
///
/// Inputs: the core and the mailbox's fence. Returns true while a folder
/// change of the account is under way, or once the fence no longer holds
/// (the row has another name, or was retired).
fn renamed_or_deleted(core: &Core, fence: &PassFence) -> Result<bool> {
    if core.store().mailbox_admin_active(fence.account()) {
        return Ok(true);
    }
    Ok(blocking(|| core.store().fence_superseded(fence))?.is_some())
}

/// The download half of [`sync_mailbox`].
///
/// Inputs: as [`sync_mailbox`], with the mailbox's fence and its stored row
/// (read together) in place of its id, the flags of the copies stored before
/// it was opened, and what the server said when it was
/// opened ([`open_mailbox`]). Only those copies can turn out to be gone: the
/// server need not name one that was made since. Copies found by a later sync of a
/// mailbox are stored as new mail ([`arrival_for`]), which is what marks
/// Inbox mail for the rules. The server's UIDVALIDITY is stored before any
/// copy is (see [`rimu_store::Store::begin_mailbox_generation`]), so a
/// download that is interrupted leaves its copies with the numbering they
/// belong to, and the next one drops them if the server has renumbered the
/// mailbox since ([`renumbered`]), or, for copies an earlier version left
/// without a UIDVALIDITY, if they are not the messages the server has under
/// their UIDs ([`stored_copies_match`]; when the server does not answer that
/// check in full, the mailbox is left as it is until the next pass). Every
/// write (the reset, the UIDVALIDITY, each copy, flag change and removal,
/// the cursor) is checked in its transaction against the fence, which the
/// reset and the UIDVALIDITY this pass stores move along: when another pass
/// (the live inbox sync beside a full one) renumbered or retired the mailbox
/// since, nothing more is stored and the download ends there. Copies are
/// removed only after a `UID SEARCH` the server answered with OK, and the
/// cursor is written last, only when every FETCH of the mailbox was answered
/// with OK (see [`commands`]). A search or fetch the server refuses leaves
/// the mailbox as far as it got, without its cursor, and the pass goes on
/// with the next one. A stored copy whose message file is missing or damaged
/// is downloaded once more, which writes the file again and leaves the
/// message as it is ([`rimu_store::Store::copies_to_download_again`]).
/// Returns [`Visit::Searched`] when the server listed the mailbox and handed
/// over all of it, else [`Visit::Cut`]; or an error on a lost connection, a time limit or a store failure.
#[allow(clippy::too_many_arguments)]
async fn download_mailbox<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    stored: &Mailbox,
    mut local: HashMap<u32, Flags>,
    name: &str,
    status: async_imap::types::Mailbox,
    gmail: bool,
    session: &mut Session<S>,
    report: &mut SyncReport,
    tracker: &mut Tracker<'_>,
) -> Result<Visit> {
    let mailbox = stored.id;
    let arrival = arrival_for(stored.uidvalidity, stored.download_finished(), status.uid_validity);
    let mut reset = renumbered(stored.uidvalidity, local.keys().max().copied(), status.uid_validity, status.uid_next);
    if !reset && stored.uidvalidity.is_none() {
        // Copies (or actions) an earlier version left without a UIDVALIDITY
        // are kept only if each is the message the server has under its UID.
        match stored_copies_match(core, mailbox, gmail, session).await? {
            CopiesCheck::Match => {}
            CopiesCheck::Differ => reset = true,
            CopiesCheck::Unverified => {
                // Nothing is adopted or dropped on a partial answer.
                tracing::warn!(mailbox = name, "stored copies could not be checked; left for the next sync");
                return Ok(Visit::Cut);
            }
        }
    }
    let mut fence = fence.clone();
    if reset {
        // The server renumbered the mailbox: every stored UID is meaningless.
        tracing::info!(mailbox = name, "UIDVALIDITY changed, resyncing mailbox");
        if mailbox_write(core, &fence, name, || core.store().reset_mailbox(mailbox))?.is_none() {
            return Ok(Visit::Cut);
        }
        fence = fence.with_uidvalidity(None);
        local.clear();
    }
    if let Some(uidvalidity) = status.uid_validity.filter(|_| fence.uidvalidity().is_none()) {
        // Before any copy of this numbering is stored. Copies already here
        // were checked above: they are taken as this numbering's.
        match mailbox_write(core, &fence, name, || core.store().begin_mailbox_generation(mailbox, uidvalidity, true))? {
            Some(true) => fence = fence.with_uidvalidity(Some(uidvalidity)),
            Some(false) => return superseded(Superseded::MailboxChanged, name).map(|()| Visit::Cut),
            None => return Ok(Visit::Cut),
        }
    }

    // Copies with a queued action keep their local state until it is sent.
    let pending = blocking(|| core.store().pending_uids(mailbox))?;
    let cursor =
        SyncCursor { uidvalidity: status.uid_validity, uidnext: status.uid_next, highestmodseq: status.highest_modseq };
    let stored_cursor =
        SyncCursor { uidvalidity: stored.uidvalidity, uidnext: stored.uidnext, highestmodseq: stored.highestmodseq };
    // Stored copies whose message file is missing or damaged: fetched again.
    let mut again = blocking(|| core.store().copies_to_download_again(mailbox))?;
    again.retain(|uid| local.contains_key(uid) && !pending.contains(uid));
    date_by_arrival(core, &fence, mailbox, name, session).await?;
    if pending.is_empty() && again.is_empty() && is_unchanged(&stored_cursor, &cursor, status.exists, local.len()) {
        return Ok(Visit::Searched);
    }
    // A copy marked `\Deleted` counts as gone: a server that can neither
    // move nor expunge one message keeps it that way, and so do some clients.
    // Asked even of an empty mailbox: the search's OK is what shows the
    // connection still there before copies are removed.
    let searched = within("listing message ids", timeout::TRANSFER, commands::uid_search(session, "UNDELETED")).await;
    let server: HashSet<u32> = match refusal(searched)? {
        Ok(uids) => uids,
        Err(reason) => {
            tracing::warn!(mailbox = name, reason, "the server refused to list the mailbox; left as it is");
            return Ok(Visit::Cut);
        }
    };
    let mut complete = true;

    for uid in local.keys().filter(|uid| !server.contains(uid) && !pending.contains(uid)) {
        if mailbox_write(core, &fence, name, || core.store().remove_copy(mailbox, *uid))?.is_none() {
            return Ok(Visit::Cut);
        }
        report.removed_copies += 1;
    }

    let known: Vec<u32> = local.keys().copied().filter(|uid| server.contains(uid)).collect();
    if !known.is_empty() {
        let fetching = commands::uid_fetch(session, "1:*", "(UID FLAGS)");
        let answer = within("fetching flags", timeout::TRANSFER, fetching).await?;
        complete &= answer.complete(name, "flags");
        for fetch in &answer.fetches {
            let Some(uid) = fetch.uid else { continue };
            let flags = flags_of(fetch);
            let Some(old) = local.get(&uid).filter(|old| **old != flags) else { continue };
            if !pending.contains(&uid) {
                let write = || core.store().set_flags(mailbox, uid, flags, fetch.modseq);
                let Some(message) = mailbox_write(core, &fence, name, write)? else { return Ok(Visit::Cut) };
                report.flag_changes += 1;
                // A draft no more: mail that was sent or received after all.
                if old.contains(Flags::DRAFT) && !flags.contains(Flags::DRAFT) {
                    blocking(|| core.count_people(message.as_slice()))?;
                }
            }
        }
    }

    again.retain(|uid| server.contains(uid));
    let mut missing: Vec<u32> =
        server.iter().copied().filter(|uid| !local.contains_key(uid) && !pending.contains(uid)).collect();
    missing.extend(&again);
    missing.sort_unstable_by(|a, b| b.cmp(a));
    let account = stored.account;
    let sizes = message_sizes(session, &missing).await?;
    // Empty except after the database was made anew.
    let kept = blocking(|| core.store().kept_file_sizes(account))?;
    // Messages the server lists but did not send when asked.
    let mut without_body: HashSet<u32> = HashSet::new();
    for batch in batches(&missing, &sizes) {
        let batch = batch.as_slice();
        // On Gmail the same message sits in several label folders. Ask for
        // Gmail's id first and only download what is not stored yet.
        let mut stored_in_batch = 0usize;
        let mut to_download: Vec<u32> = batch.to_vec();
        if gmail {
            let set = uid_set(batch);
            let probing = commands::uid_fetch(session, &set, "(UID FLAGS X-GM-MSGID)");
            let answer = within("checking Gmail ids", timeout::TRANSFER, probing).await?;
            complete &= answer.complete(name, "Gmail ids");
            for fetch in &answer.fetches {
                let (Some(uid), Some(gmail_id)) = (fetch.uid, fetch.gmail_msg_id().copied()) else { continue };
                if again.contains(&uid) {
                    // It is stored and linked; its bytes are what is missing.
                    continue;
                }
                if let Some(doc_id) = blocking(|| core.store().find_by_gmail_id(account, gmail_id))? {
                    let location = Location { mailbox, uid, flags: flags_of(fetch), modseq: fetch.modseq };
                    if mailbox_write(core, &fence, name, || core.store().link_copy_as(&location, doc_id, arrival))?
                        .is_none()
                    {
                        return Ok(Visit::Cut);
                    }
                    // So far it may have been a draft only.
                    blocking(|| core.count_people(&[doc_id]))?;
                    to_download.retain(|u| *u != uid);
                    report.linked += 1;
                    stored_in_batch += usize::from(tracker.counts_links);
                }
            }
            if to_download.is_empty() {
                tracker.advance(name, stored_in_batch);
                continue;
            }
        }
        let fresh: Vec<u32> = to_download.iter().copied().filter(|uid| !again.contains(uid)).collect();
        let place = kept_files::Place { account, mailbox, name, fence: &fence, arrival, gmail };
        let Some(taken) = kept_files::take(core, &place, session, &fresh, &sizes, &kept).await? else {
            return Ok(Visit::Cut);
        };
        to_download.retain(|uid| !taken.uids.contains(uid));
        report.kept += taken.uids.len();
        report.new_messages += taken.new_messages;
        stored_in_batch += taken.uids.len();
        if to_download.is_empty() {
            tracker.advance(name, stored_in_batch);
            continue;
        }
        let set = uid_set(&to_download);
        let items = if gmail { "(UID FLAGS X-GM-MSGID BODY.PEEK[])" } else { "(UID FLAGS BODY.PEEK[])" };
        let answer =
            within("downloading messages", timeout::TRANSFER, commands::uid_fetch(session, &set, items)).await?;
        complete &= answer.complete(name, "messages");
        without_body.extend(&to_download);
        for fetch in &answer.fetches {
            // A server may mix in FETCH responses nobody asked for (Gmail
            // reports flag changes this way, without UID or body). They are
            // not downloads: pass over them. A message that really came
            // without its body stays missing and is asked for again on the
            // next sync.
            let (Some(uid), Some(raw)) = (fetch.uid, fetch.body()) else { continue };
            without_body.remove(&uid);
            let location = Location { mailbox, uid, flags: flags_of(fetch), modseq: fetch.modseq };
            // Only the file of a message fetched again is new: not the mail.
            let arrival = if again.contains(&uid) { Arrival::Existing } else { arrival };
            match blocking(|| core.store().fenced(&fence, || core.ingest_as(&location, raw, arrival))) {
                Ok(Fenced::Done(ingested)) => {
                    report.downloaded += 1;
                    stored_in_batch += 1;
                    report.new_messages += usize::from(ingested.is_new);
                    if let Some(gmail_id) = fetch.gmail_msg_id().copied() {
                        if mailbox_write(core, &fence, name, || core.store().set_gmail_id(ingested.doc_id, gmail_id))?
                            .is_none()
                        {
                            return Ok(Visit::Cut);
                        }
                    }
                }
                Ok(Fenced::Superseded(reason)) => return superseded(reason, name).map(|()| Visit::Cut),
                Err(rimu_core::CoreError::NotAMessage) => {
                    tracing::warn!(mailbox = name, uid, "skipping unparseable message");
                    report.unparseable += 1;
                }
                Err(
                    e @ (rimu_core::CoreError::Store(_)
                    | rimu_core::CoreError::Search(_)
                    | rimu_core::CoreError::NoSuchRole(_)
                    | rimu_core::CoreError::DifferentAccounts
                    | rimu_core::CoreError::NoRecipients
                    | rimu_core::CoreError::AlreadySending
                    | rimu_core::CoreError::NoUnsubscribe
                    | rimu_core::CoreError::NotInInbox
                    | rimu_core::CoreError::InviteNotAnswerable
                    | rimu_core::CoreError::SigningUnavailable(_)
                    | rimu_core::CoreError::SenderChanged
                    | rimu_core::CoreError::CannotEncrypt(_)
                    | rimu_core::CoreError::Folder(_)
                    | rimu_core::CoreError::Unsubscribe(_)),
                ) => return Err(e.into()),
            }
        }
        tracker.advance(name, stored_in_batch);
    }
    date_by_arrival(core, &fence, mailbox, name, session).await?;

    if !complete {
        // Mail the server did not hand over is asked for again next time.
        return Ok(Visit::Cut);
    }
    blocking(|| core.store().downloaded_again(mailbox, &again))?;
    let written = mailbox_write(core, &fence, name, || core.store().set_sync_cursor(mailbox, cursor))?;
    Ok(if written.is_some() && without_body.is_empty() { Visit::Searched } else { Visit::Cut })
}

/// Date the messages of a mailbox that have no usable date of their own by
/// the time the server received them.
///
/// Inputs: the core, the mailbox's fence, the mailbox and its name, and the
/// session with it open. Asks for nothing when every message has a date.
/// Returns an error on a lost connection, a time limit or a store failure;
/// a message the server gives no time for stays as it is.
async fn date_by_arrival<S: ImapStream>(
    core: &Core,
    fence: &PassFence,
    mailbox: MailboxId,
    name: &str,
    session: &mut Session<S>,
) -> Result<()> {
    let now = unix_now();
    let misdated = blocking(|| core.store().misdated_copies(mailbox, now))?;
    for uids in misdated.chunks(SIZE_CHUNK) {
        let set = uid_set(uids);
        let asking = commands::uid_fetch(session, &set, "(UID INTERNALDATE)");
        let answer = within("asking when messages arrived", timeout::COMMAND, asking).await?;
        // A refusal is logged; the next pass asks again.
        answer.complete(name, "arrival times");
        for fetch in &answer.fetches {
            let (Some(uid), Some(received)) = (fetch.uid, fetch.received) else { continue };
            if mailbox_write(core, fence, name, || core.store().date_by_arrival(mailbox, uid, received, now))?.is_none()
            {
                return Ok(());
            }
        }
    }
    Ok(())
}

/// Ask the server for the sizes of messages.
///
/// Inputs: the session and the UIDs. Returns the size in bytes of each UID
/// the server answered for; a missing entry is treated as small.
async fn message_sizes<S: ImapStream>(session: &mut Session<S>, uids: &[u32]) -> Result<HashMap<u32, u64>> {
    let mut sizes = HashMap::with_capacity(uids.len());
    for chunk in uids.chunks(SIZE_CHUNK) {
        let set = uid_set(chunk);
        let asking = commands::uid_fetch(session, &set, "(UID RFC822.SIZE)");
        // Sizes only shape the batches: a refusal leaves some unknown.
        for fetch in &within("reading message sizes", timeout::TRANSFER, asking).await?.fetches {
            if let (Some(uid), Some(size)) = (fetch.uid, fetch.size) {
                sizes.insert(uid, u64::from(size));
            }
        }
    }
    Ok(sizes)
}

/// Split UIDs into download batches, keeping their order.
///
/// Inputs: the UIDs in download order and their sizes. A batch ends at
/// [`FETCH_BATCH`] messages or once it holds [`FETCH_BATCH_BYTES`]; a single
/// message larger than that forms a batch alone. Returns the batches.
fn batches(uids: &[u32], sizes: &HashMap<u32, u64>) -> Vec<Vec<u32>> {
    let mut out: Vec<Vec<u32>> = Vec::new();
    let mut current: Vec<u32> = Vec::new();
    let mut bytes = 0u64;
    for uid in uids {
        let size = sizes.get(uid).copied().unwrap_or(0);
        if !current.is_empty() && (current.len() >= FETCH_BATCH || bytes + size > FETCH_BATCH_BYTES) {
            out.push(std::mem::take(&mut current));
            bytes = 0;
        }
        current.push(*uid);
        bytes += size;
    }
    if !current.is_empty() {
        out.push(current);
    }
    out
}

/// Whether the server is Gmail, which offers `X-GM-MSGID`.
///
/// Input: the session. Returns true when the `X-GM-EXT-1` capability is
/// advertised.
pub(crate) async fn is_gmail<S: ImapStream>(session: &mut Session<S>) -> Result<bool> {
    let capabilities = within("asking for capabilities", timeout::COMMAND, session.capabilities()).await?;
    Ok(capabilities.has_str("X-GM-EXT-1"))
}

/// Format UIDs as an IMAP sequence set.
///
/// Input: the UIDs. Returns them comma separated.
pub(crate) fn uid_set(uids: &[u32]) -> String {
    uids.iter().map(u32::to_string).collect::<Vec<_>>().join(",")
}

/// Whether a mailbox is certain to be unchanged since the last sync.
///
/// Inputs: the cursor saved by the last sync, the cursor the server reports
/// now, the server's message count and the number of copies stored locally.
/// Only servers that report HIGHESTMODSEQ (CONDSTORE) can prove this: the
/// value moves on every new message, flag change and expunge. Returns true
/// when the whole mailbox can be skipped.
fn is_unchanged(stored: &SyncCursor, server: &SyncCursor, server_count: u32, local_count: usize) -> bool {
    server.highestmodseq.is_some()
        && server.uidvalidity.is_some()
        && server.uidnext.is_some()
        && stored == server
        && server_count as usize == local_count
}

/// Convert the flags of a FETCH response to the store's bit set.
///
/// Input: the FETCH response. Returns the system flags Rimu tracks and the
/// forwarded keyword ([`is_forwarded_keyword`]); other keywords and
/// `\Recent` are ignored.
pub(crate) fn flags_of(fetch: &Fetched) -> Flags {
    let mut flags = Flags::default();
    for flag in fetch.flags() {
        flags = match flag {
            Flag::Seen => flags.with(Flags::SEEN),
            Flag::Answered => flags.with(Flags::ANSWERED),
            Flag::Flagged => flags.with(Flags::FLAGGED),
            Flag::Deleted => flags.with(Flags::DELETED),
            Flag::Draft => flags.with(Flags::DRAFT),
            Flag::Custom(keyword) if is_forwarded_keyword(keyword) => flags.with(Flags::FORWARDED),
            Flag::Recent | Flag::MayCreate | Flag::Custom(_) => flags,
        };
    }
    flags
}

/// The current time as Unix seconds.
///
/// Returns zero if the system clock is set before 1970.
pub(crate) fn unix_now() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
}

/// Run a blocking store or core call from async code.
///
/// Input: the closure to run. SQLite and file writes block, so the runtime is
/// told to move other tasks off this thread meanwhile. Returns the closure's
/// result. Requires the multi-thread Tokio runtime.
pub(crate) fn blocking<T>(f: impl FnOnce() -> T) -> T {
    tokio::task::block_in_place(f)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_mailbox_synced_to_the_end_before_brings_new_mail() {
        assert_eq!(arrival_for(None, false, Some(1)), Arrival::Existing, "first download");
        assert_eq!(arrival_for(Some(1), false, Some(1)), Arrival::Existing, "an interrupted one going on");
        assert_eq!(arrival_for(Some(1), true, Some(1)), Arrival::New);
        assert_eq!(arrival_for(Some(1), true, Some(2)), Arrival::Existing, "renumbered: downloaded again");
        assert_eq!(arrival_for(Some(1), true, None), Arrival::Existing);
        assert_eq!(arrival_for(None, false, None), Arrival::Existing);
    }

    #[test]
    fn copies_are_of_an_earlier_numbering_when_the_uidvalidity_differs_or_their_uids_are_not_given_out_yet() {
        assert!(!renumbered(Some(1), Some(120), Some(1), Some(121)));
        assert!(renumbered(Some(1), Some(120), Some(2), Some(500)), "another UIDVALIDITY");
        assert!(renumbered(Some(1), None, Some(2), None), "with or without copies");
        assert!(renumbered(Some(1), Some(5), None, Some(6)), "none reported");
        // Copies an earlier version stored without a UIDVALIDITY.
        assert!(!renumbered(None, Some(120), Some(2), Some(121)), "nothing against them: kept");
        assert!(renumbered(None, Some(120), Some(2), Some(61)), "a UID the server has not given out");
        assert!(renumbered(None, Some(120), Some(2), Some(120)));
        assert!(!renumbered(None, Some(120), Some(2), None), "no UIDNEXT to compare with");
        assert!(!renumbered(None, None, Some(2), Some(1)), "nothing stored");
    }

    /// A stored mailbox with the given id, name and role.
    fn stored(id: i64, name: &str, role: Option<MailboxRole>) -> Mailbox {
        Mailbox {
            id: MailboxId(id),
            account: AccountId(1),
            name: name.into(),
            role,
            uidvalidity: Some(1),
            uidnext: None,
            highestmodseq: None,
            delimiter: None,
        }
    }

    #[test]
    fn a_mailbox_missing_from_the_listing_is_gone_unless_it_holds_a_role_nobody_took_over() {
        let inbox = ("INBOX", Some(MailboxRole::Inbox));
        let known = [stored(1, "INBOX", Some(MailboxRole::Inbox)), stored(2, "Work", None), stored(3, "Kept", None)];
        assert_eq!(gone_from_listing(&known, &[inbox, ("Kept", None)]), [MailboxId(2)]);
        assert!(gone_from_listing(&known, &[("Kept", None)]).is_empty(), "no Inbox: not the whole account");
        assert!(gone_from_listing(&known, &[]).is_empty());
        assert!(gone_from_listing(&known[..1], &[("Inbox", Some(MailboxRole::Inbox))]).is_empty(), "never the Inbox");

        for role in MailboxRole::ALL {
            let known = [stored(1, "INBOX", Some(MailboxRole::Inbox)), stored(2, "Old name", Some(role))];
            let missing = gone_from_listing(&known, &[inbox]);
            let replaced = gone_from_listing(&known, &[inbox, ("New name", Some(role))]);
            match role {
                MailboxRole::Inbox => {
                    assert!(missing.is_empty() && replaced.is_empty(), "{role:?}");
                }
                MailboxRole::Sent
                | MailboxRole::Drafts
                | MailboxRole::Trash
                | MailboxRole::Junk
                | MailboxRole::Archive
                | MailboxRole::All => {
                    assert!(missing.is_empty(), "{role:?} with nothing in its place is kept");
                    assert_eq!(replaced, [MailboxId(2)], "{role:?} taken over by another mailbox");
                }
            }
        }
    }

    #[test]
    fn batches_are_capped_by_count_and_by_bytes() {
        let uids: Vec<u32> = (1..=120).rev().collect();
        let small = HashMap::new();
        let by_count = batches(&uids, &small);
        assert_eq!(by_count.iter().map(Vec::len).collect::<Vec<_>>(), vec![50, 50, 20]);
        assert_eq!(by_count[0][0], 120, "order is kept");

        let mb = 1024 * 1024;
        let sizes: HashMap<u32, u64> =
            [(5, 10 * mb), (4, 10 * mb), (3, 40 * mb), (2, mb), (1, mb)].into_iter().collect();
        let by_bytes = batches(&[5, 4, 3, 2, 1], &sizes);
        assert_eq!(by_bytes, vec![vec![5], vec![4], vec![3], vec![2, 1]], "a huge message travels alone");
        assert!(batches(&[], &small).is_empty());
    }
}
