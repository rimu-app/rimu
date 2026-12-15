//! Mirroring local drafts into the server's Drafts mailbox.

use async_imap::Session;
use rimu_core::Core;
use rimu_store::{AccountId, MailboxRole};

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

/// Upload changed drafts and remove sent or discarded ones.
///
/// Inputs: the core, the account and the session. Each changed draft is
/// appended to the Drafts mailbox as a `\Draft` message under its stable
/// Message-ID, and older versions with the same Message-ID are deleted, so
/// other mail clients see one current copy. A draft that moved to another
/// account since it was listed is skipped, and one saved again during its
/// upload stays marked for the next sync. Drafts that were sent or
/// discarded here are deleted there. The Drafts mailbox is the one the
/// server's folder list (`LIST`, read here) gives that role; without one
/// nothing happens and the drafts stay local. Returns the counts, or an
/// error when the list cannot be read or as [`sync_drafts_to`].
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
/// the other drafts are still tried. Returns the counts, or an error on a
/// lost connection, a time limit or a store failure.
pub(crate) async fn sync_drafts_to<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    listed_drafts: Option<&str>,
) -> Result<DraftsReport> {
    let mut report = DraftsReport::default();
    let uploads = blocking(|| core.store().drafts_to_upload(account))?;
    let tombstones = blocking(|| core.store().draft_tombstones(account))?;
    if uploads.is_empty() && tombstones.is_empty() {
        return Ok(report);
    }
    let Some(name) = listed_drafts else {
        tracing::info!("the server lists no Drafts mailbox; drafts stay local");
        return Ok(report);
    };
    let can_expunge_by_uid =
        within("asking for capabilities", timeout::COMMAND, session.capabilities()).await?.has_str("UIDPLUS");
    let selected = within("opening the Drafts mailbox", timeout::COMMAND, session.select(name)).await;
    if let Err(reason) = refusal(selected)? {
        tracing::warn!(mailbox = name, reason, "the server refused to open the Drafts mailbox; drafts wait");
        return Ok(report);
    }

    for upload in uploads {
        // Loaded for this account only: a draft moved to another account (or
        // deleted) since the listing is not uploaded here.
        let Some((raw, revision)) = blocking(|| core.saved_draft_message(upload.id, account, &upload.message_id))?
        else {
            continue;
        };
        let uploading = async {
            within("uploading a draft", timeout::TRANSFER, commands::append(session, name, "(\\Draft \\Seen)", &raw))
                .await?;
            // Keep the newest copy (highest UID); delete earlier versions.
            remove_copies(session, &upload.message_id, true, can_expunge_by_uid).await
        };
        if let Err(reason) = refusal(uploading.await)? {
            // Marked for upload still: the next pass appends it again and
            // removes every older copy, this one's included.
            tracing::warn!(draft = upload.id.0, reason, "the server refused a draft upload; it waits");
            continue;
        }
        blocking(|| core.store().mark_draft_uploaded(upload.id, revision))?;
        report.uploaded += 1;
    }
    report.removed = remove_tombstoned(core, account, session, name, tombstones, can_expunge_by_uid).await?;
    Ok(report)
}

/// Remove the server copies of drafts that were sent or discarded here,
/// without uploading anything: the part of [`sync_drafts`] a delivery pass
/// runs, so a sent draft leaves the server when its message goes and not at
/// the next sync round.
///
/// Inputs: the core, the account and the session. With no tombstone the
/// server is not asked anything. The Drafts mailbox is the one the server's
/// folder list gives that role now; without one, and on every refusal, the
/// tombstones wait for the next pass as in [`sync_drafts_to`]. Returns how
/// many drafts were removed, or an error on a lost connection, a time limit
/// or a store failure.
pub(crate) async fn remove_deleted_drafts<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
) -> Result<usize> {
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
    let can_expunge_by_uid =
        within("asking for capabilities", timeout::COMMAND, session.capabilities()).await?.has_str("UIDPLUS");
    let selected = within("opening the Drafts mailbox", timeout::COMMAND, session.select(name)).await;
    if let Err(reason) = refusal(selected)? {
        tracing::warn!(mailbox = name, reason, "the server refused to open the Drafts mailbox; drafts wait");
        return Ok(0);
    }
    remove_tombstoned(core, account, session, name, tombstones, can_expunge_by_uid).await
}

/// Delete the copies of sent or discarded drafts from the selected Drafts
/// mailbox, and forget them here.
///
/// Inputs: the core, the account, the session, the name of the selected
/// Drafts mailbox, the Message-IDs to remove and whether the server can
/// expunge by UID. Once the server answered a draft's search and deletion
/// with OK, the copies stored here from that mailbox are forgotten when the
/// server really expunged them (so the draft is gone here without waiting
/// for that mailbox to be synced) and its tombstone is cleared. A refusal is
/// logged and leaves the tombstone for the next pass. Returns how many
/// drafts had a copy on the server, or an error on a lost connection, a
/// time limit or a store failure.
async fn remove_tombstoned<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
    name: &str,
    tombstones: Vec<String>,
    can_expunge_by_uid: bool,
) -> Result<usize> {
    let mut drafts = 0;
    for message_id in tombstones {
        match refusal(remove_copies(session, &message_id, false, can_expunge_by_uid).await)? {
            Ok(removed) => {
                if can_expunge_by_uid {
                    blocking(|| core.store().forget_draft_copies(account, name, &message_id))?;
                }
                blocking(|| core.store().clear_draft_tombstone(account, &message_id))?;
                drafts += usize::from(removed > 0);
            }
            Err(reason) => tracing::warn!(reason, "the server refused to remove a draft; it is tried again later"),
        }
    }
    Ok(drafts)
}

/// Delete the copies of a draft from the selected Drafts mailbox.
///
/// Inputs: the session, the draft's Message-ID without angle brackets,
/// whether to keep the newest copy (highest UID, the one just uploaded) and
/// whether the server can expunge by UID. Returns how many copies were
/// deleted, only once the search and the deletion were answered with OK; a
/// refusal is `Error::No` or `Bad`.
async fn remove_copies<S: ImapStream>(
    session: &mut Session<S>,
    message_id: &str,
    keep_newest: bool,
    can_expunge_by_uid: bool,
) -> Result<usize> {
    let mut copies = find_copies(session, message_id).await?;
    copies.sort_unstable();
    if keep_newest {
        copies.pop();
    }
    delete(session, &copies, can_expunge_by_uid).await?;
    Ok(copies.len())
}

/// UIDs of the messages with a given Message-ID in the selected mailbox.
///
/// Inputs: the session and the Message-ID without angle brackets. Returns
/// the UIDs in no particular order, only once the server answered the
/// search with OK (none found is then really none).
async fn find_copies<S: ImapStream>(session: &mut Session<S>, message_id: &str) -> Result<Vec<u32>> {
    // Draft ids are generated here from hex and a domain, but quote defensively.
    let quoted = message_id.replace(['\\', '"'], "");
    let query = format!("HEADER Message-ID \"<{quoted}>\"");
    let found = within("looking for draft copies", timeout::COMMAND, commands::uid_search(session, &query)).await?;
    Ok(found.into_iter().collect())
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
    let set = uids.iter().map(u32::to_string).collect::<Vec<_>>().join(",");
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
