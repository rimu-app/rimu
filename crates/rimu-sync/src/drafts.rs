//! Mirroring local drafts into the server's Drafts mailbox.

use async_imap::Session;
use futures_util::TryStreamExt;
use rimu_core::Core;
use rimu_store::{AccountId, MailboxRole};

use crate::connect::ImapStream;
use crate::error::Result;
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
/// discarded here are deleted there. Without a Drafts mailbox nothing
/// happens and the drafts stay local. Returns the counts.
pub async fn sync_drafts<S: ImapStream>(
    core: &Core,
    account: AccountId,
    session: &mut Session<S>,
) -> Result<DraftsReport> {
    sync_drafts_to(core, account, session, None).await
}

/// [`sync_drafts`] with the Drafts mailbox the server lists now.
///
/// Inputs: the core, the account, the session and the name the current
/// folder list gives the Drafts role, if the caller has one. That mailbox
/// is used when it is stored; a stored Drafts mailbox the server replaced
/// (kept for work still queued on it) is used only when the list names
/// none. Returns the counts.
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
    let stored: Vec<_> = blocking(|| core.store().mailboxes(account))?
        .into_iter()
        .filter(|m| m.role == Some(MailboxRole::Drafts))
        .collect();
    let listed = stored.iter().position(|m| Some(m.name.as_str()) == listed_drafts);
    let drafts_box = stored.into_iter().nth(listed.unwrap_or(0));
    let Some(drafts_box) = drafts_box else {
        tracing::info!("no Drafts mailbox on the server; drafts stay local");
        return Ok(report);
    };
    let name = drafts_box.name.as_str();
    let can_expunge_by_uid =
        within("asking for capabilities", timeout::COMMAND, session.capabilities()).await?.has_str("UIDPLUS");
    within("opening the Drafts mailbox", timeout::COMMAND, session.select(name)).await?;

    for upload in uploads {
        // Loaded for this account only: a draft moved to another account (or
        // deleted) since the listing is not uploaded here.
        let Some((raw, revision)) = blocking(|| core.saved_draft_message(upload.id, account, &upload.message_id))?
        else {
            continue;
        };
        within("uploading a draft", timeout::TRANSFER, session.append(name, Some("(\\Draft \\Seen)"), None, &raw))
            .await?;
        // Keep the newest copy (highest UID); delete earlier versions.
        let mut copies = find_copies(session, &upload.message_id).await?;
        copies.sort_unstable();
        copies.pop();
        delete(session, &copies, can_expunge_by_uid).await?;
        blocking(|| core.store().mark_draft_uploaded(upload.id, revision))?;
        report.uploaded += 1;
    }
    for message_id in tombstones {
        let copies = find_copies(session, &message_id).await?;
        delete(session, &copies, can_expunge_by_uid).await?;
        blocking(|| core.store().clear_draft_tombstone(account, &message_id))?;
        report.removed += usize::from(!copies.is_empty());
    }
    Ok(report)
}

/// UIDs of the messages with a given Message-ID in the selected mailbox.
///
/// Inputs: the session and the Message-ID without angle brackets. Returns
/// the UIDs in no particular order.
async fn find_copies<S: ImapStream>(session: &mut Session<S>, message_id: &str) -> Result<Vec<u32>> {
    // Draft ids are generated here from hex and a domain, but quote defensively.
    let quoted = message_id.replace(['\\', '"'], "");
    let query = format!("HEADER Message-ID \"<{quoted}>\"");
    let found = within("looking for draft copies", timeout::COMMAND, session.uid_search(&query)).await?;
    Ok(found.into_iter().collect())
}

/// Delete messages in the selected mailbox.
///
/// Inputs: the session, the UIDs and whether the server can expunge by UID.
/// Without UIDPLUS the messages are only marked `\Deleted`, because a plain
/// EXPUNGE would also remove other messages someone marked for deletion.
async fn delete<S: ImapStream>(session: &mut Session<S>, uids: &[u32], can_expunge_by_uid: bool) -> Result<()> {
    if uids.is_empty() {
        return Ok(());
    }
    let set = uids.iter().map(u32::to_string).collect::<Vec<_>>().join(",");
    let marking = async { session.uid_store(&set, "+FLAGS.SILENT (\\Deleted)").await?.try_collect::<Vec<_>>().await };
    within("deleting old draft copies", timeout::COMMAND, marking).await?;
    if can_expunge_by_uid {
        let expunging = async { session.uid_expunge(&set).await?.try_collect::<Vec<_>>().await };
        within("expunging old draft copies", timeout::COMMAND, expunging).await?;
    }
    Ok(())
}

/// Run a blocking store or core call from async code (see `sync::blocking`).
fn blocking<T>(f: impl FnOnce() -> T) -> T {
    tokio::task::block_in_place(f)
}
