//! One full sync pass of an account over IMAP.
//!
//! This is the baseline algorithm that works on every server: compare UID
//! lists, download what is missing newest-first, drop what is gone and
//! refresh flags. CONDSTORE / QRESYNC shortcuts build on top of it later.

use std::collections::{HashMap, HashSet};

use async_imap::imap_proto::{MailboxDatum, MailboxListData, Response, Status};
use async_imap::types::{Fetch, Flag};
use async_imap::Session;
use futures_util::TryStreamExt;
use rimu_core::{Core, RulesReport};
use rimu_store::{AccountId, Arrival, Flags, Location, Mailbox, MailboxId, MailboxRole, SyncCursor};

use crate::actions::flush_actions;
use crate::connect::ImapStream;
use crate::drafts::sync_drafts_to;
use crate::error::{Result, SyncError};
use crate::roles::{archive_by_name, classify, Listing};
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
    /// Draft versions uploaded to the Drafts mailbox.
    pub drafts_uploaded: usize,
    /// Sent or discarded drafts removed from the Drafts mailbox.
    pub drafts_removed: usize,
    /// Copies recorded without downloading, because the server proved they
    /// are a message already stored (Gmail labels).
    pub linked: usize,
    /// Mailboxes deleted from the store because the server no longer lists
    /// them (deleted or renamed elsewhere; see [`gone_from_listing`]).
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
/// through the account's rules (see [`sync_mailbox`]) and what they queued
/// is sent before the other mailboxes are looked at. Messages that lost their last copy are deleted at the end
/// of the pass, which lets a move between mailboxes keep the stored message.
/// Returns a report of what changed.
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
/// while the pass is still running.
pub async fn sync_account_with<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    on_progress: &(dyn Fn(&SyncProgress) + Send + Sync),
) -> Result<SyncReport> {
    let mut report = SyncReport::default();
    // Local changes go up first, so the download below sees their result.
    let flushed = flush_actions(core, account, session, unix_now()).await?;
    report.actions_applied = flushed.applied;
    report.actions_rejected = flushed.rejected;
    // Read before LIST is sent: a folder the app creates meanwhile (its row
    // appears once the server took the CREATE) may be missing from the
    // answer, and only mailboxes known here can be retired below.
    let known = blocking(|| core.store().mailboxes(account))?;
    let names = within("listing mailboxes", timeout::COMMAND, list_mailboxes(session)).await?;
    // Record every mailbox before touching any, so a first sync already
    // knows where Sent is.
    let mut listed: Vec<(&str, Option<MailboxRole>)> = names
        .iter()
        .filter(|(_, listing)| listing.selectable)
        .map(|(name, listing)| (name.as_str(), listing.role))
        .collect();
    // A server that marks no archive (some iCloud accounts) still gets one
    // when it has a folder called Archive or Archives.
    if let Some(found) = archive_by_name(&listed) {
        listed[found].1 = Some(MailboxRole::Archive);
    }
    // Mailboxes deleted or renamed elsewhere go now, before any mailbox is
    // synced, so this pass's rules already see their folder gone and the
    // purge at the end takes the messages that were only there.
    let gone = gone_from_listing(&known, &listed);
    let retired = blocking(|| core.store().retire_mailboxes(&gone))?;
    for id in &retired {
        let name = known.iter().find(|m| m.id == *id).map_or("", |m| m.name.as_str());
        tracing::info!(mailbox = name, "mailbox no longer on the server, removed");
    }
    report.mailboxes_retired = retired.len();
    // Sent mail is filed where the server says Sent is now: a stored Sent it
    // replaced may still be here, kept for a copy waiting on it.
    let listed_sent = listed.iter().find(|(_, role)| *role == Some(MailboxRole::Sent)).map(|(name, _)| *name);
    let listed_drafts = listed.iter().find(|(_, role)| *role == Some(MailboxRole::Drafts)).map(|(name, _)| *name);
    let mut selectable = Vec::new();
    for (name, role) in listed {
        let mailbox = blocking(|| core.store().upsert_mailbox(account, name, role))?;
        selectable.push((sync_rank(role), mailbox, name));
    }
    selectable.sort_by_key(|(rank, mailbox, _)| (*rank, mailbox.0));
    report.sent_copies = file_sent_mail(core, account, session, listed_sent).await?;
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
        let status = within("counting messages", timeout::COMMAND, session.status(name, "(MESSAGES)")).await?;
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
    for (_, mailbox, name) in selectable {
        let started = std::time::Instant::now();
        let ran_before = report.rules.applied();
        sync_mailbox(core, mailbox, name, gmail, session, &mut report, &mut tracker).await?;
        if role_of(mailbox) == Some(MailboxRole::Inbox) {
            blocking(|| core.store().settle_fresh_arrivals(account, stored_before))?;
            if report.rules.applied() > ran_before {
                // What the rules queued goes up now, so the server (and the
                // other mailboxes of this pass) see the labels and moves.
                let flushed = flush_actions(core, account, session, unix_now()).await?;
                report.actions_applied += flushed.applied;
                report.actions_rejected += flushed.rejected;
            }
        }
        tracker.advance(name, 0);
        tracing::debug!(mailbox = name, elapsed = ?started.elapsed(), "mailbox synced");
        report.mailboxes += 1;
    }
    report.deleted_messages = blocking(|| core.purge_deleted(account))?.len();
    Ok(report)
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
async fn list_mailboxes<S: ImapStream>(session: &mut Session<S>) -> Result<Vec<(String, Listing)>> {
    let tag = session.run_command("LIST \"\" \"*\"").await?;
    let mut names = Vec::new();
    loop {
        let Some(response) = session.read_response().await? else {
            return Err(async_imap::error::Error::ConnectionLost.into());
        };
        match response.parsed() {
            Response::MailboxData(MailboxDatum::List(MailboxListData { name_attributes, name, .. })) => {
                names.push((name.to_string(), classify(name, name_attributes)));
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

/// Upload sent messages that still need a copy in the Sent mailbox.
///
/// Inputs: the core, the account, the session and the name of the mailbox
/// this pass's LIST gave the Sent role, if any. That one is the target; a
/// stored Sent mailbox only when the listing has none (one hidden from
/// IMAP), never a stored one the server replaced, which stays in the store
/// while its placeholder of sent mail waits for this copy. Servers such as
/// Gmail file sent mail themselves and never have entries here. Without any
/// Sent mailbox the entries are dropped, since the message itself has been
/// delivered. An APPEND the server refuses (`NO`, `BAD`) leaves the entry
/// waiting for the next pass and does not stop this one. Returns the number
/// of copies uploaded.
async fn file_sent_mail<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    listed_sent: Option<&str>,
) -> Result<usize> {
    let waiting = blocking(|| core.store().outgoing_awaiting_copy(account))?;
    if waiting.is_empty() {
        return Ok(0);
    }
    let sent: Option<String> = match listed_sent {
        Some(name) => Some(name.to_string()),
        None => blocking(|| core.store().mailboxes(account))?
            .into_iter()
            .find(|m| m.role == Some(MailboxRole::Sent))
            .map(|m| m.name),
    };
    let mut copied = 0;
    for item in waiting {
        if let Some(sent) = &sent {
            let raw = blocking(|| core.store().outgoing_raw(item.id))?;
            let appended =
                within("copying a sent message", timeout::TRANSFER, session.append(sent, Some("(\\Seen)"), None, &raw))
                    .await;
            match appended {
                Ok(()) => copied += 1,
                Err(SyncError::Imap(async_imap::error::Error::No(reason) | async_imap::error::Error::Bad(reason))) => {
                    tracing::warn!(outbox = item.id.0, mailbox = sent, reason, "the server refused the sent copy");
                    continue;
                }
                Err(e) => return Err(e),
            }
        } else {
            tracing::warn!(outbox = item.id.0, "no Sent mailbox; the sent message is not kept on the server");
        }
        blocking(|| core.store().finish_outgoing(item.id))?;
    }
    Ok(copied)
}

/// Sync one mailbox: download new copies, drop vanished ones, refresh flags;
/// for the Inbox, then run the account's rules on its new mail.
///
/// Inputs: the core, the mailbox's store id and server name, whether the
/// server is Gmail (see [`is_gmail`]), the session, the report to add to and
/// the progress tracker. The rules step ([`Core::run_pending_rules`]) runs
/// after every sync of the Inbox, also one that found nothing, so mail left
/// waiting by a crash is picked up. Returns an error on any server or store
/// failure; work done before the failure is kept.
pub(crate) async fn sync_mailbox<S: ImapStream>(
    core: &Core,
    mailbox: MailboxId,
    name: &str,
    gmail: bool,
    session: &mut Session<S>,
    report: &mut SyncReport,
    tracker: &mut Tracker<'_>,
) -> Result<()> {
    let stored = blocking(|| core.store().mailbox(mailbox))?;
    download_mailbox(core, &stored, name, gmail, session, report, tracker).await?;
    if stored.role == Some(MailboxRole::Inbox) {
        report.rules.absorb(blocking(|| core.run_pending_rules(stored.account))?);
    }
    Ok(())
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
/// download that did not finish. Their numbering is unknown, and they are
/// taken as renumbered only when one has a UID the server has not given out
/// yet (at or above its UIDNEXT); otherwise they are kept as this numbering's,
/// as the earlier version did. Returns true when the copies must go.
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

/// The download half of [`sync_mailbox`].
///
/// Inputs: as [`sync_mailbox`], with the mailbox's stored row in place of
/// its id. Copies found by a later sync of a mailbox are stored as new mail
/// ([`arrival_for`]), which is what marks Inbox mail for the rules. The
/// server's UIDVALIDITY is stored before any copy is (see
/// [`rimu_store::Store::begin_mailbox_generation`]), so a download that is
/// interrupted leaves its copies with the numbering they belong to, and the
/// next one drops them if the server has renumbered the mailbox since
/// ([`renumbered`]). The cursor is written last, once the connection proved
/// to be still there: async-imap ends a FETCH answer early, as if complete,
/// when the connection closes. Returns an error on any server or store failure.
async fn download_mailbox<S: ImapStream>(
    core: &Core,
    stored: &Mailbox,
    name: &str,
    gmail: bool,
    session: &mut Session<S>,
    report: &mut SyncReport,
    tracker: &mut Tracker<'_>,
) -> Result<()> {
    let mailbox = stored.id;
    let status = within("opening a mailbox", timeout::COMMAND, session.examine(name)).await?;
    if status.uid_validity.is_none() {
        // Every server gives it; a connection that closed during EXAMINE
        // reads as an empty answer, which must not pass for an empty mailbox.
        return Err(SyncError::Protocol(format!("no UIDVALIDITY for the mailbox {name}")));
    }
    let arrival = arrival_for(stored.uidvalidity, stored.download_finished(), status.uid_validity);
    let mut local: HashMap<u32, Flags> = blocking(|| core.store().mailbox_copies(mailbox))?.into_iter().collect();
    let reset = renumbered(stored.uidvalidity, local.keys().max().copied(), status.uid_validity, status.uid_next);
    if reset {
        // The server renumbered the mailbox: every stored UID is meaningless.
        tracing::info!(mailbox = name, "UIDVALIDITY changed, resyncing mailbox");
        blocking(|| core.store().reset_mailbox(mailbox))?;
        local.clear();
    }
    let none_stored = stored.uidvalidity.is_none() || reset;
    if let Some(uidvalidity) = status.uid_validity.filter(|_| none_stored) {
        // Before any copy of this numbering is stored. Copies already here
        // passed `renumbered`: they are taken as this numbering's.
        blocking(|| core.store().begin_mailbox_generation(mailbox, uidvalidity, true))?;
    }

    // Copies with a queued action keep their local state until it is sent.
    let pending = blocking(|| core.store().pending_uids(mailbox))?;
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
    let account = stored.account;
    let sizes = message_sizes(session, &missing).await?;
    for batch in batches(&missing, &sizes) {
        let batch = batch.as_slice();
        // On Gmail the same message sits in several label folders. Ask for
        // Gmail's id first and only download what is not stored yet.
        let mut stored_in_batch = 0usize;
        let mut to_download: Vec<u32> = batch.to_vec();
        if gmail {
            let set = uid_set(batch);
            let probing =
                async { session.uid_fetch(&set, "(UID FLAGS X-GM-MSGID)").await?.try_collect::<Vec<Fetch>>().await };
            for fetch in &within("checking Gmail ids", timeout::TRANSFER, probing).await? {
                let (Some(uid), Some(gmail_id)) = (fetch.uid, fetch.gmail_msg_id().copied()) else { continue };
                if let Some(doc_id) = blocking(|| core.store().find_by_gmail_id(account, gmail_id))? {
                    let location = Location { mailbox, uid, flags: flags_of(fetch), modseq: fetch.modseq };
                    blocking(|| core.store().link_copy_as(&location, doc_id, arrival))?;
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
        let set = uid_set(&to_download);
        let items = if gmail { "(UID FLAGS X-GM-MSGID BODY.PEEK[])" } else { "(UID FLAGS BODY.PEEK[])" };
        let fetching = async { session.uid_fetch(&set, items).await?.try_collect::<Vec<Fetch>>().await };
        let fetches = within("downloading messages", timeout::TRANSFER, fetching).await?;
        for fetch in &fetches {
            // A server may mix in FETCH responses nobody asked for (Gmail
            // reports flag changes this way, without UID or body). They are
            // not downloads: pass over them. A message that really came
            // without its body stays missing and is asked for again on the
            // next sync.
            let (Some(uid), Some(raw)) = (fetch.uid, fetch.body()) else { continue };
            let location = Location { mailbox, uid, flags: flags_of(fetch), modseq: fetch.modseq };
            match blocking(|| core.ingest_as(&location, raw, arrival)) {
                Ok(ingested) => {
                    report.downloaded += 1;
                    stored_in_batch += 1;
                    report.new_messages += usize::from(ingested.is_new);
                    if let Some(gmail_id) = fetch.gmail_msg_id().copied() {
                        blocking(|| core.store().set_gmail_id(ingested.doc_id, gmail_id))?;
                    }
                }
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
                    | rimu_core::CoreError::AlreadySending),
                ) => return Err(e.into()),
            }
        }
        tracker.advance(name, stored_in_batch);
    }

    // A FETCH cut off by a closed connection looked complete above; only a
    // connection still there shows that every answer was whole.
    within("checking the connection", timeout::COMMAND, session.run_command_and_check_ok("NOOP")).await?;
    blocking(|| core.store().set_sync_cursor(mailbox, cursor))?;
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
        let asking = async { session.uid_fetch(&set, "(UID RFC822.SIZE)").await?.try_collect::<Vec<Fetch>>().await };
        for fetch in &within("reading message sizes", timeout::TRANSFER, asking).await? {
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
fn uid_set(uids: &[u32]) -> String {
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
/// Input: the FETCH response. Returns the system flags Rimu tracks; keywords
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
