//! Mirroring local drafts into the server's Drafts mailbox, and noticing
//! what other mail clients do to them there.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{AccountId, ContentHash, CopyPlace, DraftCopy, DraftUpload, MailboxId, MailboxRole};

use crate::commands::{self, refusal};
use crate::connect::ImapStream;
use crate::error::Result;
use crate::sync::list_mailboxes;
use crate::timeout::{self, within};

/// What one pass over the drafts did.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct DraftsReport {
    /// Draft versions uploaded.
    pub uploaded: usize,
    /// Sent or discarded drafts removed from the server.
    pub removed: usize,
}

/// One lock per account for changing its server drafts, so a sync round and
/// a delivery pass that overlap never work from the same list of what is to
/// be done: the second would not find what the first removed, and could take
/// another client's version for it.
fn drafts_lock(account: AccountId) -> Arc<tokio::sync::Mutex<()>> {
    static LOCKS: OnceLock<Mutex<HashMap<i64, Arc<tokio::sync::Mutex<()>>>>> = OnceLock::new();
    let mut locks = LOCKS.get_or_init(Default::default).lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    locks.entry(account.0).or_default().clone()
}

/// Upload changed drafts and remove sent or discarded ones.
///
/// Inputs: the core, the account and the session. Each changed draft is
/// appended to the Drafts mailbox as a `\Draft` message under its stable
/// Message-ID, and its older copies are deleted, so
/// other mail clients see one current copy. A version another client wrote
/// meanwhile is kept beside it (see `upload_draft`). A draft that moved to another
/// account since it was listed is skipped, and one saved again during its
/// upload stays marked for the next sync. Drafts that were sent or
/// discarded here are deleted there. The Drafts mailbox is the one the
/// server's folder list (`LIST`, read here) gives that role; without one
/// nothing happens and the drafts stay local. Returns the counts, or an
/// error when the list cannot be read or as `sync_drafts_to`.
pub async fn sync_drafts<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
) -> Result<DraftsReport> {
    let names = within("listing mailboxes", timeout::COMMAND, list_mailboxes(session)).await?;
    let listed = names
        .iter()
        .find(|(_, listing)| listing.selectable && listing.role == Some(MailboxRole::Drafts))
        .map(|(name, _)| name.as_str());
    sync_drafts_to(core, account, session, listed).await
}

/// [`sync_drafts`] with the Drafts mailbox the server lists now.
///
/// Inputs: the core, the account, the session and the name the current
/// folder list gives the Drafts role, if any. Only
/// that one is used: a stored Drafts mailbox the list does not name was
/// replaced, deleted or hidden on the server, so without a listed one the
/// drafts and tombstones wait for a later pass. Every refusal by the server
/// (SELECT, APPEND before or after the message went, the search for older
/// copies, marking and expunging them) is logged and leaves the work for the
/// next pass: the draft stays marked for upload, the tombstone stays, and
/// the other drafts are still tried. What is to be done is read once the
/// account's drafts lock is held. Returns the counts, or an error on a
/// lost connection, a time limit or a store failure.
pub(crate) async fn sync_drafts_to<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    listed_drafts: Option<&str>,
) -> Result<DraftsReport> {
    let mut report = DraftsReport::default();
    let lock = drafts_lock(account);
    let _changing = lock.lock().await;
    let uploads = blocking(|| core.store().drafts_to_upload(account))?;
    let tombstones = blocking(|| core.store().draft_tombstones(account))?;
    if uploads.is_empty() && tombstones.is_empty() {
        return Ok(report);
    }
    let Some(name) = listed_drafts else {
        tracing::info!("the server lists no Drafts mailbox; drafts stay local");
        return Ok(report);
    };
    let Some(drafts) = open_drafts(core, account, session, name).await? else {
        return Ok(report);
    };
    for upload in uploads {
        match refusal(upload_draft(core, account, session, &drafts, &upload).await)? {
            Ok(uploaded) => report.uploaded += usize::from(uploaded),
            // Marked for upload still: the next pass appends it again and
            // removes every older copy of it, this one's included.
            Err(reason) => tracing::warn!(draft = upload.id.0, reason, "the server refused a draft upload; it waits"),
        }
    }
    report.removed = remove_tombstoned(core, account, session, &drafts, tombstones).await?;
    Ok(report)
}

/// The Drafts mailbox, selected for changes.
struct OpenDrafts<'a> {
    /// Its name as the server lists it.
    name: &'a str,
    /// Its stored row, if there is one yet.
    mailbox: Option<MailboxId>,
    /// The UIDVALIDITY the server gave it.
    uidvalidity: Option<u32>,
    /// Whether the server can expunge by UID (UIDPLUS).
    can_expunge_by_uid: bool,
}

impl OpenDrafts<'_> {
    /// The place of a message in this mailbox.
    ///
    /// Input: its UID. Returns the place, or `None` when the mailbox is not
    /// stored or has no UIDVALIDITY.
    fn place(&self, uid: u32) -> Option<CopyPlace> {
        Some(CopyPlace { mailbox: self.mailbox?, uidvalidity: self.uidvalidity?, uid })
    }
}

/// Select the Drafts mailbox for changes.
///
/// Inputs: the core, the account, the session and the mailbox's name as the
/// server lists it now. Returns it, or `None` after a refusal, which is
/// logged.
async fn open_drafts<'a, S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    name: &'a str,
) -> Result<Option<OpenDrafts<'a>>> {
    let can_expunge_by_uid =
        within("asking for capabilities", timeout::COMMAND, session.capabilities()).await?.has_str("UIDPLUS");
    let selected = within("opening the Drafts mailbox", timeout::COMMAND, session.select(name)).await;
    match refusal(selected)? {
        Ok(status) => {
            let stored = blocking(|| core.store().mailboxes(account))?;
            let mailbox = stored.into_iter().find(|mailbox| mailbox.name == name).map(|mailbox| mailbox.id);
            Ok(Some(OpenDrafts { name, mailbox, uidvalidity: status.uid_validity, can_expunge_by_uid }))
        }
        Err(reason) => {
            tracing::warn!(mailbox = name, reason, "the server refused to open the Drafts mailbox; drafts wait");
            Ok(None)
        }
    }
}

/// Upload the saved version of a draft in place of its older copies.
///
/// Inputs: the core, the account, the session, the selected Drafts mailbox
/// and the draft. When the server has a version the draft was not based on,
/// or another client sent the draft, both are kept: the draft gets a
/// `Message-ID` of its own first. Only the draft's own older copies are
/// deleted. Returns whether it was uploaded: false when it was moved to
/// another account or deleted since the listing. A refusal is `Error::No`
/// or `Bad`.
async fn upload_draft<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    drafts: &OpenDrafts<'_>,
    upload: &DraftUpload,
) -> Result<bool> {
    let store = core.store();
    let mut message_id = upload.message_id.clone();
    let copies = blocking(|| store.draft_copies(account, &message_id))?;
    let before = find_versions(session, drafts, &message_id, &copies).await?;
    if !before.foreign.is_empty() || blocking(|| store.draft_was_sent(account, &message_id))? {
        tracing::info!(draft = upload.id.0, "another client changed or sent this draft too; both are kept");
        match blocking(|| store.separate_draft(upload.id, account, &message_id))? {
            Some(own) => message_id = own,
            None => return Ok(false),
        }
    }
    // Loaded for this account only: a draft moved to another account (or
    // deleted) since the listing is not uploaded here.
    let Some((raw, revision)) = blocking(|| core.saved_draft_message(upload.id, account, &message_id))? else {
        return Ok(false);
    };
    let hash = ContentHash::of(&raw);
    let Some(copy) = blocking(|| store.add_draft_copy(upload.id, account, &message_id, hash))? else {
        return Ok(false);
    };
    let appended = commands::append(session, "uploading a draft", drafts.name, "(\\Draft \\Seen)", &raw).await?;
    let uid = match appended {
        Some(at) if Some(at.uidvalidity) == drafts.uidvalidity => Some(at.uid),
        Some(_) | None => {
            // Without UIDPLUS it is the one that was not there before.
            let mut new = search_message_id(session, &message_id).await?;
            new.retain(|uid| !before.own.contains(uid) && !before.foreign.contains(uid));
            if new.len() == 1 {
                new.into_iter().next()
            } else {
                None
            }
        }
    };
    if let Some(place) = uid.and_then(|uid| drafts.place(uid)) {
        blocking(|| store.place_draft_copy(copy, place))?;
    }
    delete(session, &before.own, drafts.can_expunge_by_uid).await?;
    if let Some(mailbox) = drafts.mailbox {
        blocking(|| store.draft_copies_deleted(mailbox, &before.own, false))?;
    }
    blocking(|| store.mark_draft_uploaded(upload.id, revision))?;
    Ok(true)
}

/// Remove the server copies of drafts that were sent or discarded here,
/// without uploading anything: the part of [`sync_drafts`] a delivery pass
/// runs, so a sent draft leaves the server when its message goes and not at
/// the next sync round.
///
/// Inputs: the core, the account and the session. With no tombstone the
/// server is not asked anything. The Drafts mailbox is the one the server's
/// folder list gives that role now; without one, and on every refusal, the
/// tombstones wait for the next pass as in [`sync_drafts_to`], under the same
/// lock. Returns how many drafts were removed, or an error on a lost
/// connection, a time limit or a store failure.
pub(crate) async fn remove_deleted_drafts<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
) -> Result<usize> {
    let lock = drafts_lock(account);
    let _changing = lock.lock().await;
    let tombstones = blocking(|| core.store().draft_tombstones(account))?;
    if tombstones.is_empty() {
        return Ok(0);
    }
    let names = within("listing mailboxes", timeout::COMMAND, list_mailboxes(session)).await?;
    let Some((name, _)) =
        names.iter().find(|(_, listing)| listing.selectable && listing.role == Some(MailboxRole::Drafts))
    else {
        return Ok(0);
    };
    match open_drafts(core, account, session, name).await? {
        Some(drafts) => remove_tombstoned(core, account, session, &drafts, tombstones).await,
        None => Ok(0),
    }
}

/// Delete the copies of sent or discarded drafts from the selected Drafts
/// mailbox, and forget them here.
///
/// Inputs: the core, the account, the session, the selected Drafts mailbox
/// and the Message-IDs to remove. Only the drafts' own copies go; a version
/// another client wrote stays. For a draft from before the store kept its
/// copies, everything with its Message-ID goes
/// ([`DraftRemoval::every_version_is_own`]). What is known of a draft is read
/// right before the server is asked and again before anything is deleted:
/// when another process removed the draft meanwhile, or learned more about its
/// copies, it is left alone in this pass. Once the server answered a
/// draft's search and deletion with OK, the copies stored here from that
/// mailbox are forgotten when the server really expunged them (so the draft
/// is gone here without waiting for that mailbox to be synced) and its
/// tombstone is cleared. A refusal is logged and leaves the tombstone for
/// the next pass. Returns how many drafts had a copy on the server, or an
/// error on a lost connection, a time limit or a store failure.
async fn remove_tombstoned<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    drafts: &OpenDrafts<'_>,
    tombstones: Vec<String>,
) -> Result<usize> {
    let mut removed = 0;
    for message_id in tombstones {
        let pending = || blocking(|| core.store().pending_draft_removal(account, &message_id));
        let Some(removal) = pending()? else { continue };
        let removing = async {
            let versions = find_versions(session, drafts, &message_id, &removal.copies).await?;
            let mut copies = versions.own;
            if removal.every_version_is_own {
                copies.extend(versions.foreign);
            }
            if pending()?.as_ref() != Some(&removal) {
                return Ok(None);
            }
            delete(session, &copies, drafts.can_expunge_by_uid).await?;
            Ok(Some(copies))
        };
        match refusal(removing.await)? {
            Ok(None) => tracing::info!("a draft's removal changed under another pass; leaving it to that one"),
            Ok(Some(copies)) => {
                if let Some(mailbox) = drafts.mailbox {
                    blocking(|| core.store().draft_copies_deleted(mailbox, &copies, drafts.can_expunge_by_uid))?;
                }
                blocking(|| core.store().clear_draft_tombstone(account, &message_id))?;
                removed += usize::from(!copies.is_empty());
            }
            Err(reason) => tracing::warn!(reason, "the server refused to remove a draft; it is tried again later"),
        }
    }
    Ok(removed)
}

/// The versions of a draft in the selected Drafts mailbox, by UID.
struct Versions {
    /// Those uploaded from here, and the one the draft was opened from.
    own: Vec<u32>,
    /// The others: those another client wrote, and every one when no copy
    /// of the draft is known.
    foreign: Vec<u32>,
}

/// Find the versions of a draft in the selected Drafts mailbox.
///
/// Inputs: the session, the mailbox, the draft's Message-ID without angle
/// brackets and the draft's known copies. A copy at a place the store does not
/// know (the answer to its upload never arrived, or the mailbox was
/// renumbered) is downloaded and compared with the versions known. Returns
/// the versions, only once the server answered every search with OK; those
/// marked `\Deleted` are left out unless the store knows their place.
async fn find_versions<S: ImapStream>(
    session: &mut Session<S>,
    drafts: &OpenDrafts<'_>,
    message_id: &str,
    copies: &[DraftCopy],
) -> Result<Versions> {
    let placed: Vec<u32> = copies
        .iter()
        .filter_map(|copy| copy.place.filter(|at| drafts.place(at.uid) == Some(*at)))
        .map(|at| at.uid)
        .collect();
    let mut own: Vec<u32> =
        if placed.is_empty() { Vec::new() } else { search(session, &format!("UID {}", uid_set(&placed))).await? };
    let mut foreign = Vec::new();
    for uid in search_message_id(session, message_id).await? {
        if own.contains(&uid) {
            continue;
        }
        if !copies.is_empty() && is_one_of(session, uid, copies).await? {
            own.push(uid);
        } else {
            foreign.push(uid);
        }
    }
    own.sort_unstable();
    Ok(Versions { own, foreign })
}

/// Whether a message in the selected mailbox is one of a draft's copies.
///
/// Inputs: the session, the message's UID and the copies. Downloads the
/// message to compare it. Returns false also when the server does not give
/// it.
async fn is_one_of<S: ImapStream>(session: &mut Session<S>, uid: u32, copies: &[DraftCopy]) -> Result<bool> {
    let set = uid.to_string();
    let fetching = commands::uid_fetch(session, &set, "(UID BODY.PEEK[])");
    let answer = within("comparing draft copies", timeout::TRANSFER, fetching).await?;
    let found = answer.fetches.iter().find(|fetched| fetched.uid == Some(uid)).and_then(|fetched| fetched.body());
    Ok(found.is_some_and(|raw| copies.iter().any(|copy| copy.content_hash == ContentHash::of(raw))))
}

/// UIDs of the messages with a given Message-ID in the selected mailbox that
/// are not marked `\Deleted`.
///
/// Inputs: the session and the Message-ID without angle brackets. An
/// earlier version may have uploaded a synthetic one with another first word,
/// so that is searched for by the rest as well. Returns as [`search`].
async fn search_message_id<S: ImapStream>(session: &mut Session<S>, message_id: &str) -> Result<Vec<u32>> {
    // Draft ids are generated here from hex and a domain, but quote defensively.
    let quoted = message_id.replace(['\\', '"', '\r', '\n'], "");
    let mut uids = search(session, &format!("UNDELETED HEADER Message-ID \"<{quoted}>\"")).await?;
    if let Some(tail) = rimu_model::synthetic_id_tail(&quoted) {
        uids.extend(search(session, &format!("UNDELETED HEADER Message-ID \"{tail}>\"")).await?);
        uids.sort_unstable();
        uids.dedup();
    }
    Ok(uids)
}

/// Search the selected Drafts mailbox.
///
/// Inputs: the session and the search criteria. Returns the UIDs in
/// ascending order, only once the server answered the search with OK (none
/// found is then really none).
async fn search<S: ImapStream>(session: &mut Session<S>, criteria: &str) -> Result<Vec<u32>> {
    let found = within("looking for draft copies", timeout::COMMAND, commands::uid_search(session, criteria)).await?;
    let mut uids: Vec<u32> = found.into_iter().collect();
    uids.sort_unstable();
    Ok(uids)
}

/// Write UIDs as an IMAP set.
///
/// Input: the UIDs, at least one. Returns them separated by commas.
fn uid_set(uids: &[u32]) -> String {
    uids.iter().map(u32::to_string).collect::<Vec<_>>().join(",")
}

/// Bring the local drafts in line with what other clients did to them, after
/// the Drafts mailbox was synced.
///
/// Inputs: the core, the account, the session, the stored Drafts mailbox and
/// its name. See [`rimu_store::Store::settle_drafts`] for what becomes of a
/// draft that was changed or sent elsewhere. One whose copy is missing here
/// is dropped only when the server says that the copy is not there either:
/// its download may have failed. Drafts with changes that were not uploaded
/// are never touched. A refusal is logged and leaves the drafts as they are.
/// Returns how many drafts were dropped or separated from another client's
/// version, or an error on a lost connection, a time limit or a store
/// failure.
pub(crate) async fn settle_drafts<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    mailbox: MailboxId,
    name: &str,
) -> Result<usize> {
    let store = core.store();
    let mut changed = blocking(|| core.recognise_draft_copies(account, mailbox))?;
    let settled = blocking(|| store.settle_drafts(account, mailbox))?;
    changed += settled.changed;
    if settled.missing.is_empty() {
        return Ok(changed);
    }
    let asking = async {
        let status = within("opening the Drafts mailbox", timeout::COMMAND, session.examine(name)).await?;
        let uids: Vec<u32> = settled.missing.iter().map(|(_, uid)| *uid).collect();
        let present = search(session, &format!("UNDELETED UID {}", uid_set(&uids))).await?;
        Ok((status.uid_validity, present))
    };
    let (uidvalidity, present) = match refusal(asking.await)? {
        Ok(answer) => answer,
        Err(reason) => {
            tracing::warn!(mailbox = name, reason, "the server refused to say which drafts it has");
            return Ok(changed);
        }
    };
    let stored = blocking(|| store.mailbox(mailbox))?.uidvalidity;
    if uidvalidity.is_none() || uidvalidity != stored {
        // Renumbered since it was synced: the UIDs mean nothing now.
        return Ok(changed);
    }
    for (draft, uid) in &settled.missing {
        if !present.contains(uid) {
            changed += usize::from(blocking(|| store.drop_unchanged_draft(draft))?);
        }
    }
    Ok(changed)
}

/// Delete messages in the selected mailbox.
///
/// Inputs: the session, the UIDs and whether the server can expunge by UID.
/// Without UIDPLUS the messages are only marked `\Deleted`, because a plain
/// EXPUNGE would also remove other messages someone marked for deletion.
/// Returns once each command was answered with OK; a refusal is `Error::No`
/// or `Bad` (async-imap's `uid_store` and `uid_expunge` would not say).
async fn delete<S: ImapStream>(session: &mut Session<S>, uids: &[u32], can_expunge_by_uid: bool) -> Result<()> {
    if uids.is_empty() {
        return Ok(());
    }
    let set = uid_set(uids);
    let marking = session.run_command_and_check_ok(format!("UID STORE {set} +FLAGS.SILENT (\\Deleted)"));
    within("deleting old draft copies", timeout::COMMAND, marking).await?;
    if can_expunge_by_uid {
        let expunging = session.run_command_and_check_ok(format!("UID EXPUNGE {set}"));
        within("expunging old draft copies", timeout::COMMAND, expunging).await?;
    }
    Ok(())
}

/// Run a blocking store or core call from async code (see `sync::blocking`).
fn blocking<T>(f: impl FnOnce() -> T) -> T {
    tokio::task::block_in_place(f)
}
