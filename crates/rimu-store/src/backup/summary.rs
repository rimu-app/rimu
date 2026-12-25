//! What a backup holds, in numbers, for the screen that offers it.

use std::path::Path;

use super::data::LocalData;
use super::error::BackupError;
use super::format::Backup;
use super::omissions::{LostParts, OmittedFile, OmittedFiles};
use super::validate;

/// How many of each thing: what a backup holds, or what an import added.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Counts {
    /// Accounts.
    pub accounts: usize,
    /// Accounts with a signature.
    pub signatures: usize,
    /// Sender addresses besides the accounts' own.
    pub aliases: usize,
    /// Mail rules.
    pub rules: usize,
    /// Templates.
    pub templates: usize,
    /// Snoozed conversations.
    pub snoozes: usize,
    /// Saved searches.
    pub saved_searches: usize,
    /// Blocked senders.
    pub blocked_senders: usize,
    /// Senders whose remote content always loads.
    pub trusted_senders: usize,
    /// Senders the user unsubscribed from.
    pub unsubscribe_requests: usize,
    /// Answers to invitations.
    pub invite_answers: usize,
    /// Drafts, also those without an account.
    pub drafts: usize,
    /// Messages in the outbox.
    pub outbox: usize,
    /// OpenPGP public keys the user added.
    pub pgp_keys: usize,
    /// Settings kept in the database.
    pub settings: usize,
}

/// What a backup file holds.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BackupSummary {
    /// When it was made, Unix seconds.
    pub created_at: i64,
    /// The version of Rimu that made it.
    pub app_version: String,
    /// The addresses of its accounts.
    pub accounts: Vec<String>,
    /// How many of each thing it holds.
    pub counts: Counts,
    /// How many files of drafts, templates and the outbox it holds, and
    /// their size in bytes.
    pub files: usize,
    /// See [`BackupSummary::files`].
    pub file_bytes: u64,
    /// How many files are named in it but not in it: they were missing or
    /// too large when it was made.
    pub missing_files: usize,
    /// Why they are not in it. Fewer than `missing_files` in a backup of a
    /// version that did not note the reasons.
    pub omitted: OmittedFiles,
    /// Which files they are, only from the export that made the backup
    /// ([`crate::Store::export_backup`]). Empty for a backup read from a file.
    /// Not for a log: these are the user's own names.
    pub omitted_files: Vec<OmittedFile>,
    /// What putting it back would leave out for want of those files.
    pub without: LostParts,
}

impl Counts {
    /// Count what the data holds.
    pub(super) fn of(data: &LocalData) -> Self {
        let over = |count: fn(&super::data::AccountData) -> usize| data.accounts.iter().map(count).sum::<usize>();
        Self {
            accounts: data.accounts.len(),
            signatures: over(|account| usize::from(!account.signature.trim().is_empty())),
            aliases: over(|account| account.aliases.len()),
            rules: over(|account| account.rules.len()),
            templates: data.templates.len(),
            snoozes: over(|account| account.snoozes.len()),
            saved_searches: data.saved_searches.len(),
            blocked_senders: data.blocked_senders.len(),
            trusted_senders: data.trusted_senders.len(),
            unsubscribe_requests: data.unsubscribe_requests.len(),
            invite_answers: over(|account| account.invite_answers.len()),
            drafts: data.all_drafts().count(),
            outbox: over(|account| account.outbox.len()),
            pgp_keys: data.pgp_keys.len(),
            settings: data.settings.len(),
        }
    }
}

impl Backup {
    /// What the backup holds.
    ///
    /// Returns the numbers, without the items an import would drop, or
    /// [`BackupError::TooLarge`] for lists no real backup has.
    pub fn summary(&self) -> Result<BackupSummary, BackupError> {
        let mut data = self.data.clone();
        validate::clean(&mut data)?;
        Ok(BackupSummary {
            created_at: self.header.created_at,
            app_version: self.header.app_version.chars().filter(|c| !c.is_control()).take(40).collect(),
            accounts: data.accounts.iter().map(|account| account.email.clone()).collect(),
            counts: Counts::of(&data),
            files: self.files.len(),
            file_bytes: self.files.values().sum(),
            missing_files: self.missing_files(),
            omitted: self.omitted,
            omitted_files: Vec::new(),
            without: LostParts::missing_from(&data, |hash| self.files.contains_key(hash)),
        })
    }
}

/// Read a backup file and say what it holds.
///
/// Input: its path. The whole file is checked; nothing is put anywhere.
/// Returns the summary, or why the file cannot be used.
pub fn backup_summary(path: &Path) -> Result<BackupSummary, BackupError> {
    Backup::read(path)?.summary()
}
