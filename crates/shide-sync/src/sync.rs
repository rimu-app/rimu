//! One full sync pass of an account over IMAP.
//!
//! This is the baseline algorithm that works on every server: compare UID
//! lists, download what is missing newest-first, drop what is gone and
//! refresh flags. CONDSTORE / QRESYNC shortcuts build on top of it later.

use std::collections::{HashMap, HashSet};

use async_imap::types::{Fetch, Flag};
use async_imap::Session;
use futures_util::TryStreamExt;
use shide_core::Core;
use shide_store::{AccountId, Flags, Location, MailboxId, MailboxRole, SyncCursor};

use crate::actions::flush_actions;
use crate::connect::ImapStream;
use crate::error::{Result, SyncError};
use crate::roles::classify;
use crate::timeout::{self, within};

/// Messages downloaded per FETCH command.
const FETCH_BATCH: usize = 50;

/// What one sync pass did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct SyncReport {
    /// Mailboxes visited.
    pub mailboxes: usize,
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
    /// Queued user actions the server refused (rolled back locally).
    pub actions_rejected: usize,
    /// Sent messages copied into the Sent mailbox.
    pub sent_copies: usize,
}

/// Sync every mailbox of an account once.
///
/// Inputs: the core to write into, the account the session belongs to and an
/// authenticated session. Queued user actions that are due are sent first;
/// the download itself opens mailboxes read-only. Messages that lost their last copy are deleted at the end
/// of the pass, which lets a move between mailboxes keep the stored message.
/// Returns a report of what changed.
pub async fn sync_account<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
) -> Result<SyncReport> {
    let mut report = SyncReport::default();
    // Local changes go up first, so the download below sees their result.
    let flushed = flush_actions(core, account, session, unix_now()).await?;
    report.actions_applied = flushed.applied;
    report.actions_rejected = flushed.rejected;
    let listing = async { session.list(Some(""), Some("*")).await?.try_collect::<Vec<_>>().await };
    let names = within("listing mailboxes", timeout::COMMAND, listing).await?;
    // Record every mailbox before touching any, so a first sync already
    // knows where Sent is.
    let mut selectable = Vec::new();
    for name in &names {
        let listing = classify(name.name(), name.attributes());
        if listing.selectable {
            let mailbox = blocking(|| core.store().upsert_mailbox(account, name.name(), listing.role))?;
            selectable.push((mailbox, name.name()));
        }
    }
    report.sent_copies = file_sent_mail(core, account, session).await?;
    for (mailbox, name) in selectable {
        let started = std::time::Instant::now();
        sync_mailbox(core, mailbox, name, session, &mut report).await?;
        tracing::debug!(mailbox = name, elapsed = ?started.elapsed(), "mailbox synced");
        report.mailboxes += 1;
    }
    report.deleted_messages = blocking(|| core.purge_deleted())?.len();
    Ok(report)
}

/// Upload sent messages that still need a copy in the Sent mailbox.
///
/// Inputs: the core, the account and the session. Servers such as Gmail file
/// sent mail themselves and never have entries here. Without a Sent mailbox
/// the entries are dropped, since the message itself has been delivered.
/// Returns the number of copies uploaded.
async fn file_sent_mail<S: ImapStream>(core: &Core, account: AccountId, session: &mut Session<S>) -> Result<usize> {
    let waiting = blocking(|| core.store().outgoing_awaiting_copy(account))?;
    if waiting.is_empty() {
        return Ok(0);
    }
    let sent = blocking(|| core.store().mailboxes(account))?.into_iter().find(|m| m.role == Some(MailboxRole::Sent));
    let mut copied = 0;
    for item in waiting {
        if let Some(sent) = &sent {
            let raw = blocking(|| core.store().outgoing_raw(item.id))?;
            within(
                "copying a sent message",
                timeout::TRANSFER,
                session.append(&sent.name, Some("(\\Seen)"), None, &raw),
            )
            .await?;
            copied += 1;
        } else {
            tracing::warn!(outbox = item.id.0, "no Sent mailbox; the sent message is not kept on the server");
        }
        blocking(|| core.store().finish_outgoing(item.id))?;
    }
    Ok(copied)
}

/// Sync one mailbox: download new copies, drop vanished ones, refresh flags.
///
/// Inputs: the core, the mailbox's store id and server name, the session and
/// the report to add to. Returns an error on any server or store failure;
/// work done before the failure is kept.
pub(crate) async fn sync_mailbox<S: ImapStream>(
    core: &Core,
    mailbox: MailboxId,
    name: &str,
    session: &mut Session<S>,
    report: &mut SyncReport,
) -> Result<()> {
    let status = within("opening a mailbox", timeout::COMMAND, session.examine(name)).await?;
    let stored = blocking(|| core.store().mailbox(mailbox))?;
    if stored.uidvalidity.is_some() && stored.uidvalidity != status.uid_validity {
        // The server renumbered the mailbox: every stored UID is meaningless.
        tracing::info!(mailbox = name, "UIDVALIDITY changed, resyncing mailbox");
        blocking(|| core.store().reset_mailbox(mailbox))?;
    }

    // Copies with a queued action keep their local state until it is sent.
    let pending = blocking(|| core.store().pending_uids(mailbox))?;
    let local: HashMap<u32, Flags> = blocking(|| core.store().mailbox_copies(mailbox))?.into_iter().collect();
    let cursor =
        SyncCursor { uidvalidity: status.uid_validity, uidnext: status.uid_next, highestmodseq: status.highest_modseq };
    let stored_cursor =
        SyncCursor { uidvalidity: stored.uidvalidity, uidnext: stored.uidnext, highestmodseq: stored.highestmodseq };
    if pending.is_empty() && is_unchanged(&stored_cursor, &cursor, status.exists, local.len()) {
        return Ok(());
    }
    let server: HashSet<u32> = if status.exists == 0 {
        HashSet::new()
    } else {
        within("listing message ids", timeout::TRANSFER, session.uid_search("ALL")).await?
    };

    for uid in local.keys().filter(|uid| !server.contains(uid) && !pending.contains(uid)) {
        blocking(|| core.store().remove_copy(mailbox, *uid))?;
        report.removed_copies += 1;
    }

    let known: Vec<u32> = local.keys().copied().filter(|uid| server.contains(uid)).collect();
    if !known.is_empty() {
        let fetching = async { session.uid_fetch("1:*", "(UID FLAGS)").await?.try_collect::<Vec<Fetch>>().await };
        let fetches = within("fetching flags", timeout::TRANSFER, fetching).await?;
        for fetch in &fetches {
            let Some(uid) = fetch.uid else { continue };
            let flags = flags_of(fetch);
            if !pending.contains(&uid) && local.get(&uid).is_some_and(|old| *old != flags) {
                blocking(|| core.store().set_flags(mailbox, uid, flags, fetch.modseq))?;
                report.flag_changes += 1;
            }
        }
    }

    let mut missing: Vec<u32> =
        server.iter().copied().filter(|uid| !local.contains_key(uid) && !pending.contains(uid)).collect();
    missing.sort_unstable_by(|a, b| b.cmp(a));
    for batch in missing.chunks(FETCH_BATCH) {
        let set = batch.iter().map(u32::to_string).collect::<Vec<_>>().join(",");
        let fetching =
            async { session.uid_fetch(&set, "(UID FLAGS BODY.PEEK[])").await?.try_collect::<Vec<Fetch>>().await };
        let fetches = within("downloading messages", timeout::TRANSFER, fetching).await?;
        for fetch in &fetches {
            let (Some(uid), Some(raw)) = (fetch.uid, fetch.body()) else {
                return Err(SyncError::Protocol(format!("FETCH response without UID or body in {name}")));
            };
            let location = Location { mailbox, uid, flags: flags_of(fetch), modseq: fetch.modseq };
            match blocking(|| core.ingest(&location, raw)) {
                Ok(ingested) => {
                    report.downloaded += 1;
                    report.new_messages += usize::from(ingested.is_new);
                }
                Err(shide_core::CoreError::NotAMessage) => {
                    tracing::warn!(mailbox = name, uid, "skipping unparseable message");
                    report.unparseable += 1;
                }
                Err(
                    e @ (shide_core::CoreError::Store(_)
                    | shide_core::CoreError::Search(_)
                    | shide_core::CoreError::NoSuchRole(_)
                    | shide_core::CoreError::NoRecipients),
                ) => return Err(e.into()),
            }
        }
    }

    blocking(|| core.store().set_sync_cursor(mailbox, cursor))?;
    Ok(())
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
/// Input: the FETCH response. Returns the system flags Shide tracks; keywords
/// and `\Recent` are ignored.
fn flags_of(fetch: &Fetch) -> Flags {
    let mut flags = Flags::default();
    for flag in fetch.flags() {
        flags = match flag {
            Flag::Seen => flags.with(Flags::SEEN),
            Flag::Answered => flags.with(Flags::ANSWERED),
            Flag::Flagged => flags.with(Flags::FLAGGED),
            Flag::Deleted => flags.with(Flags::DELETED),
            Flag::Draft => flags.with(Flags::DRAFT),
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
fn blocking<T>(f: impl FnOnce() -> T) -> T {
    tokio::task::block_in_place(f)
}
