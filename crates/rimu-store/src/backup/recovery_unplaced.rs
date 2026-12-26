//! What a recovery does with things of an account that nobody can name.
//!
//! When the row of an account cannot be read, a backup says which one it was
//! (`recovery_parts::name_unread_accounts`). An account that is newer than the
//! backup is in none. What the user wrote in it stays all the same, as when an
//! account is removed: a draft without an account, and a message that surely
//! was not sent as the draft it was made from. Nothing of it goes out before the user
//! chose a sender. The rest makes no sense without the account and is only
//! counted.

use rimu_model::DocId;

use super::data::{AccountData, DraftData, LocalData, OutboxData, OutboxFileData};
use super::error::BackupError;
use super::omissions::{LostFile, LostFiles};
use super::restore::message_file;
use super::summary::Counts;
use crate::blobs::BlobStore;
use crate::db::Store;
use crate::outbox::{OutboxItem, OutboxState, RemovedOutgoing, MAY_HAVE_BEEN_DELIVERED};
use crate::types::AccountId;
use crate::{AttachedFile, DraftContent, OutboxId};

/// Turns an unsent message into the draft it was made from. Returns `None`
/// when the server may have it or it cannot be read.
pub type UnsentAsDraft<'a> = &'a mut dyn FnMut(&RemovedOutgoing) -> Option<DraftContent>;

/// What was read of accounts that nobody can name, their drafts aside.
#[derive(Debug, Default)]
pub(super) struct Unplaced {
    /// Their messages in the outbox, each with the id the account had.
    outbox: Vec<(AccountId, OutboxData)>,
    /// How much there is of what cannot be put back.
    pub counts: Counts,
}

/// Add the accounts that nobody can name to the salvaged data, without an
/// address, so that their drafts are known where those of a backup are settled.
///
/// Inputs: the salvaged data, which has every account that can be named, and
/// what was read of those whose own row could not be. [`take`] takes them out.
pub(super) fn add(salvaged: &mut LocalData, unread: &[AccountData]) {
    let unnamed = unread.iter().filter(|one| !salvaged.accounts.iter().any(|known| known.id == one.id));
    let unnamed: Vec<AccountData> = unnamed.cloned().collect();
    salvaged.accounts.extend(unnamed);
}

/// Take the accounts without an address out of the salvaged data.
///
/// Input: the data. Their drafts stay in it, without an account: what belongs
/// to a copy on a server is left out. Returns the rest.
pub(super) fn take(salvaged: &mut LocalData) -> Unplaced {
    let (named, unnamed) = std::mem::take(&mut salvaged.accounts).into_iter().partition(|one| !one.email.is_empty());
    salvaged.accounts = named;
    let unnamed: Vec<AccountData> = unnamed;
    let mut unplaced = Unplaced::default();
    for account in unnamed {
        let counts = &mut unplaced.counts;
        counts.accounts += 1;
        counts.aliases += account.aliases.len();
        counts.rules += account.rules.len();
        counts.snoozes += account.snoozes.len();
        counts.invite_answers += account.invite_answers.len();
        let drafts = account.drafts.into_iter();
        salvaged.left_drafts.extend(drafts.map(|draft| DraftData {
            message_id: None,
            from: None,
            copies: Vec::new(),
            ..draft
        }));
        unplaced.outbox.extend(account.outbox.into_iter().map(|message| (AccountId(account.id), message)));
    }
    unplaced
}

/// Keep the unsent messages of these accounts as drafts without an account.
///
/// Inputs: the new store, the message files, what [`take`] returned and what
/// makes a draft of a message. One the server accepted is left out. Returns
/// how many are kept, and the others as lost.
pub(super) fn keep_unsent(
    store: &Store,
    messages: &BlobStore,
    unplaced: &Unplaced,
    as_draft: UnsentAsDraft<'_>,
) -> Result<(usize, LostFiles), BackupError> {
    let (mut kept, mut lost) = (0, LostFiles::default());
    for (account, message) in &unplaced.outbox {
        let removed = removed_message(messages, *account, message);
        let is_sent = match removed.item.state {
            OutboxState::Sent => true,
            OutboxState::Queued | OutboxState::Sending | OutboxState::Failed => false,
        };
        if is_sent {
            continue;
        }
        if let Some(content) = as_draft(&removed) {
            store.keep_left_draft(None, &content, None::<DocId>, message.queued_at)?;
            kept += 1;
        } else {
            let (queued_at, file) = (message.queued_at, message.file.clone());
            lost.add(LostFile::OutgoingMessage { account: *account, queued_at, file });
        }
    }
    Ok((kept, lost))
}

/// A message with its bytes, as when its account is removed.
///
/// Inputs: the message files, the id the account had and the message. A state
/// this version does not know leaves it in doubt.
fn removed_message(messages: &BlobStore, account: AccountId, message: &OutboxData) -> RemovedOutgoing {
    let read = |name: &str| message_file(name).and_then(|hash| messages.get(&hash).ok());
    let is_said = message.last_error.as_ref().is_some_and(|error| error.starts_with(MAY_HAVE_BEEN_DELIVERED));
    let state = OutboxState::parse(&message.state).ok();
    let attached = |file: &OutboxFileData| {
        // One that cannot be read is in the message as it was sent, smaller.
        let data = match &file.file {
            Some(name) => Some(read(name)?),
            None => None,
        };
        Some(AttachedFile {
            inline_cid: file.inline_cid.clone(),
            place: usize::try_from(file.place).unwrap_or(usize::MAX),
            filename: file.filename.clone(),
            mime: file.mime.clone(),
            reduce_file_size: file.reduce_file_size,
            data,
        })
    };
    let item = OutboxItem {
        id: OutboxId(0),
        account,
        mail_from: message.mail_from.clone(),
        rcpt_to: message.rcpt_to.clone(),
        subject: message.subject.clone(),
        in_doubt: message.in_doubt || is_said || state.is_none(),
        state: state.unwrap_or(OutboxState::Failed),
        attempts: u32::try_from(message.attempts).unwrap_or(0),
        last_error: message.last_error.clone(),
        queued_at: message.queued_at,
        not_before: 0,
        last_attempt: None,
        preview: message.preview.clone(),
        scheduled: false,
        thread_anchor: message.thread_anchor.clone(),
        marks: None,
        handed_over: false,
    };
    let files = message.files.iter().filter_map(attached).collect();
    RemovedOutgoing { item, raw: read(&message.file), footer: message.footer.clone(), files }
}
