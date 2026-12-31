//! What a recovery does with things of an account that nobody can name.
//!
//! When the row of an account cannot be read, or has no usable address, a
//! backup says which one it was (`recovery_parts.rs`). An account that is newer than the
//! backup is in none. What the user wrote in it stays all the same, as when an
//! account is removed: a draft without an account, and a message that surely
//! was not sent as the draft it was made from. Nothing of it goes out before the user
//! chose a sender. The rest makes no sense without the account and is only
//! counted.
//!
//! The same goes for rows that could be read and do not say which account they
//! are of, or name one that is not there although every account could be read.

use std::collections::BTreeSet;

use rimu_model::DocId;

use super::data::{AccountData, LocalData, OutboxData, OutboxFileData};
use super::error::BackupError;
use super::omissions::{LostFile, LostFiles};
use super::recovery_outbox;
use super::restore::message_file;
use super::snapshot::NOBODY;
use super::summary::Counts;
use super::validate;
use crate::blobs::BlobStore;
use crate::db::Store;
use crate::outbox::{OutboxItem, OutboxState, RemovedOutgoing, MAY_HAVE_BEEN_DELIVERED};
use crate::outgoing_encryption::OutgoingEncryption;
use crate::types::AccountId;
use crate::{AttachedFile, DraftContent, DraftId, OutboxId};

/// Turns an unsent message into the draft it was made from. Returns `None`
/// when the server may have it or it cannot be read.
pub type UnsentAsDraft<'a> = &'a mut dyn FnMut(&RemovedOutgoing) -> Option<DraftContent>;

/// What was read of accounts that nobody can name, their drafts aside, and the
/// messages of others that have no usable sender or recipient.
#[derive(Debug, Default)]
pub(super) struct Unplaced {
    /// The messages in the outbox, each with the id its account had.
    pub outbox: Vec<(AccountId, OutboxData)>,
    /// How much there is of what cannot be put back.
    pub counts: Counts,
}

impl Unplaced {
    /// The hashes (hex) of the files that the drafts made of the messages need:
    /// the raw messages and the originals of pictures they have smaller.
    pub fn file_hashes(&self) -> impl Iterator<Item = &str> {
        self.outbox.iter().flat_map(|(_, message)| {
            let attached = message.files.iter().filter_map(|file| file.file.as_deref());
            std::iter::once(message.file.as_str()).chain(attached)
        })
    }
}

/// Add the accounts that nobody can name to the salvaged data, without an
/// address, so that their drafts are known where those of a backup are settled.
///
/// Inputs: the salvaged data, which has every account that can be named; what
/// was read of those whose own row could not be; and the data of the backup,
/// which fills in what it has of the rows that do not say whose they are.
/// [`take`] takes them out.
pub(super) fn add(salvaged: &mut LocalData, unread: Vec<AccountData>, backup: Option<&LocalData>) {
    let known: BTreeSet<i64> = salvaged.accounts.iter().map(|known| known.id).collect();
    for mut account in unread.into_iter().filter(|one| !known.contains(&one.id)) {
        if account.id == NOBODY {
            let others = || backup.into_iter().flat_map(|backup| &backup.accounts);
            account.rules.retain(|rule| {
                let is_it = |old: &super::data::RuleData| !rule.key.is_empty() && old.key == rule.key;
                !others().flat_map(|other| &other.rules).any(is_it)
            });
            account
                .aliases
                .retain(|alias| !others().flat_map(|other| &other.aliases).any(|old| old.email == alias.email));
            account.invite_answers.retain(|answer| {
                let event = (&answer.uid, &answer.recurrence_id);
                !others().flat_map(|other| &other.invite_answers).any(|old| (&old.uid, &old.recurrence_id) == event)
            });
        }
        salvaged.accounts.push(account);
    }
}

/// Take the accounts out of the data that cannot be put back, as nothing says
/// what their address is, and the messages of the others that cannot be sent.
///
/// Inputs: the data, before it is put back: that would drop them
/// (`validate.rs`); and the ids of the accounts among them that may never have
/// been, which count only if something of them is lost. The drafts of such
/// accounts stay in the data, without an account. Returns the rest.
pub(super) fn take(data: &mut LocalData, doubtful: &BTreeSet<i64>) -> Unplaced {
    let accounts = std::mem::take(&mut data.accounts);
    let (named, unnamed): (Vec<_>, Vec<_>) = accounts.into_iter().partition(validate::has_usable_address);
    data.accounts = named;
    let mut unplaced = Unplaced::default();
    for account in &mut data.accounts {
        let messages = std::mem::take(&mut account.outbox);
        let (good, others): (Vec<_>, Vec<_>) = messages.into_iter().partition(validate::can_be_sent);
        account.outbox = good;
        unplaced.outbox.extend(others.into_iter().map(|message| (AccountId(account.id), message)));
    }
    for account in unnamed {
        let counts = &mut unplaced.counts;
        let lost = account.aliases.len() + account.rules.len() + account.snoozes.len() + account.invite_answers.len();
        let is_one = !doubtful.contains(&account.id) || lost > 0;
        counts.accounts += usize::from(account.id != NOBODY && is_one);
        counts.signatures += usize::from(!account.signature.trim().is_empty());
        counts.aliases += account.aliases.len();
        counts.rules += account.rules.len();
        counts.snoozes += account.snoozes.len();
        counts.invite_answers += account.invite_answers.len();
        data.leave_drafts(account.drafts);
        unplaced.outbox.extend(account.outbox.into_iter().map(|message| (AccountId(account.id), message)));
    }
    unplaced
}

/// Keep these unsent messages as drafts without an account.
///
/// Inputs: the new store, the message files, what [`take`] returned and what
/// makes a draft of a message. One the server accepted is left out. Returns
/// how many are kept, and what is lost: the others, and the originals that a draft
/// has only as they were to be sent.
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
            let draft = store.keep_left_draft(None, &content, None::<DocId>, message.queued_at)?;
            kept += 1;
            let has = |name: &str| message_file(name).is_some_and(|hash| messages.get(&hash).is_ok());
            let is_lost = |file: &&OutboxFileData| match &file.file {
                Some(name) => !recovery_outbox::is_usable(file) || !has(name),
                None => false,
            };
            message.files.iter().filter(is_lost).for_each(|file| lost.add(lost_original(Some(draft), file)));
        } else {
            let (queued_at, file) = (message.queued_at, message.file.clone());
            lost.add(LostFile::OutgoingMessage { account: *account, queued_at, file });
        }
    }
    Ok((kept, lost))
}

/// The loss of a file of an unsent message as it was attached.
///
/// Inputs: the draft the message became, `None` when nobody can tell which, and
/// the file.
pub(super) fn lost_original(draft: Option<DraftId>, file: &OutboxFileData) -> LostFile {
    LostFile::DraftAttachment { draft, filename: file.filename.clone(), file: file.file.clone().unwrap_or_default() }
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
        encrypt: message.encrypt.as_ref().map(|way| OutgoingEncryption::parse(way).unwrap_or(OutgoingEncryption::Pgp)),
    };
    let files = message.files.iter().filter_map(attached).collect();
    RemovedOutgoing { item, raw: read(&message.file), footer: message.footer.clone(), files }
}
