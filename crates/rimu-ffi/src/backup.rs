//! Backup, import and recovery across the bridge.
//!
//! What exists only on this Mac (accounts, rules, templates, drafts and so
//! on; see "Backup and recovery" in `docs/architecture.md`) is backed up by
//! a background thread. The app can export it to a file, look into a file
//! before importing it, and replace a damaged database.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Weak};
use std::time::Duration;

use rimu_core::{AutomaticBackup, BackupError, Core, CoreError, StoreProblem};

use crate::{ImapSecurity, Rimu};

/// The wait after the start before the first look, so that opening the app
/// and its first sync go first.
const FIRST_LOOK: Duration = Duration::from_secs(120);
/// The wait between two looks whether a backup is due.
const LOOK_EVERY: Duration = Duration::from_secs(60 * 60);

/// Why the core cannot be opened, by what can be done about it.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum OpenError {
    /// The database is damaged, or its recovery was interrupted:
    /// [`recover_data_directory`] helps.
    #[error("{message}")]
    Damaged {
        /// Human-readable detail.
        message: String,
    },
    /// A newer version of Rimu wrote the database: update Rimu.
    #[error("{message}")]
    NewerVersion {
        /// Human-readable detail.
        message: String,
    },
    /// Rimu may not read or write its data directory.
    #[error("{message}")]
    NoPermission {
        /// Human-readable detail.
        message: String,
    },
    /// The disk is full: free some space.
    #[error("{message}")]
    DiskFull {
        /// Human-readable detail.
        message: String,
    },
    /// Another process has the data directory open: quit it.
    #[error("{message}")]
    InUse {
        /// Human-readable detail.
        message: String,
    },
    /// Anything else.
    #[error("{message}")]
    Other {
        /// Human-readable detail.
        message: String,
    },
}

impl From<CoreError> for OpenError {
    /// Sort an error of opening the core.
    fn from(error: CoreError) -> Self {
        let message = error.to_string();
        match error.problem() {
            Some(StoreProblem::Damaged) => OpenError::Damaged { message },
            Some(StoreProblem::NewerVersion) => OpenError::NewerVersion { message },
            Some(StoreProblem::NoPermission) => OpenError::NoPermission { message },
            Some(StoreProblem::DiskFull) => OpenError::DiskFull { message },
            Some(StoreProblem::InUse) => OpenError::InUse { message },
            None => OpenError::Other { message },
        }
    }
}

/// Why a backup, an import or a recovery did not happen. Nothing was changed
/// or lost, and it can be tried again.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum BackupFailure {
    /// The file is no backup of Rimu.
    #[error("{message}")]
    NotABackup {
        /// Human-readable detail.
        message: String,
    },
    /// A newer version of Rimu made the backup.
    #[error("{message}")]
    BackupTooNew {
        /// Human-readable detail.
        message: String,
    },
    /// The backup is cut short or changed.
    #[error("{message}")]
    BackupDamaged {
        /// Human-readable detail.
        message: String,
    },
    /// The backup is larger than Rimu reads or writes.
    #[error("{message}")]
    TooLarge {
        /// Human-readable detail.
        message: String,
    },
    /// There is no account and nothing else to back up.
    #[error("{message}")]
    NothingToBackUp {
        /// Human-readable detail.
        message: String,
    },
    /// The database was to be recovered, but it is in order: open it again.
    #[error("{message}")]
    NotDamaged {
        /// Human-readable detail.
        message: String,
    },
    /// The database is damaged, so it cannot be backed up or imported into.
    #[error("{message}")]
    DatabaseDamaged {
        /// Human-readable detail.
        message: String,
    },
    /// A newer version of Rimu wrote the database.
    #[error("{message}")]
    NewerVersion {
        /// Human-readable detail.
        message: String,
    },
    /// Rimu may not read or write a file or folder.
    #[error("{message}")]
    NoPermission {
        /// Human-readable detail.
        message: String,
    },
    /// The disk is full.
    #[error("{message}")]
    DiskFull {
        /// Human-readable detail.
        message: String,
    },
    /// The data directory is open, here or in another process.
    #[error("{message}")]
    InUse {
        /// Human-readable detail.
        message: String,
    },
    /// Anything else.
    #[error("{message}")]
    Storage {
        /// Human-readable detail.
        message: String,
    },
}

impl From<BackupError> for BackupFailure {
    /// Carry a backup error across the bridge.
    fn from(error: BackupError) -> Self {
        let message = error.to_string();
        match error {
            BackupError::NotABackup => BackupFailure::NotABackup { message },
            BackupError::TooNew { .. } => BackupFailure::BackupTooNew { message },
            BackupError::Damaged(_) => BackupFailure::BackupDamaged { message },
            BackupError::TooLarge => BackupFailure::TooLarge { message },
            BackupError::NothingToBackUp => BackupFailure::NothingToBackUp { message },
            BackupError::NotDamaged => BackupFailure::NotDamaged { message },
            BackupError::Store(error) => match error.problem() {
                Some(StoreProblem::Damaged) => BackupFailure::DatabaseDamaged { message },
                Some(StoreProblem::NewerVersion) => BackupFailure::NewerVersion { message },
                Some(StoreProblem::NoPermission) => BackupFailure::NoPermission { message },
                Some(StoreProblem::DiskFull) => BackupFailure::DiskFull { message },
                Some(StoreProblem::InUse) => BackupFailure::InUse { message },
                None => BackupFailure::Storage { message },
            },
        }
    }
}

/// How many of each thing.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, uniffi::Record)]
pub struct BackupCounts {
    /// Accounts.
    pub accounts: u32,
    /// Accounts with a signature.
    pub signatures: u32,
    /// Sender addresses besides the accounts' own.
    pub aliases: u32,
    /// Mail rules.
    pub rules: u32,
    /// Templates.
    pub templates: u32,
    /// Snoozed conversations.
    pub snoozes: u32,
    /// Saved searches.
    pub saved_searches: u32,
    /// Blocked senders.
    pub blocked_senders: u32,
    /// Senders whose remote content always loads.
    pub trusted_senders: u32,
    /// Senders the user unsubscribed from.
    pub unsubscribe_requests: u32,
    /// Answers to invitations.
    pub invite_answers: u32,
    /// Drafts.
    pub drafts: u32,
    /// Messages in the outbox; after an import or a recovery they are held
    /// there and not sent.
    pub outbox: u32,
    /// OpenPGP public keys the user added.
    pub pgp_keys: u32,
    /// Settings kept in the database.
    pub settings: u32,
}

impl From<rimu_core::Counts> for BackupCounts {
    /// Carry the numbers across the bridge.
    fn from(counts: rimu_core::Counts) -> Self {
        BackupCounts {
            accounts: counts.accounts as u32,
            signatures: counts.signatures as u32,
            aliases: counts.aliases as u32,
            rules: counts.rules as u32,
            templates: counts.templates as u32,
            snoozes: counts.snoozes as u32,
            saved_searches: counts.saved_searches as u32,
            blocked_senders: counts.blocked_senders as u32,
            trusted_senders: counts.trusted_senders as u32,
            unsubscribe_requests: counts.unsubscribe_requests as u32,
            invite_answers: counts.invite_answers as u32,
            drafts: counts.drafts as u32,
            outbox: counts.outbox as u32,
            pgp_keys: counts.pgp_keys as u32,
            settings: counts.settings as u32,
        }
    }
}

/// How many files of drafts, templates and the outbox were left out of a
/// backup, by reason. All zero in a file of a version that did not note the
/// reasons, although files may be missing from it.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, uniffi::Record)]
pub struct BackupOmissions {
    /// Larger than one file in a backup may be (100 MiB).
    #[uniffi(default = 0)]
    pub too_large: u32,
    /// Did not fit in what the files may have together (1 GiB).
    #[uniffi(default = 0)]
    pub over_total: u32,
    /// More files than a backup may have (10,000).
    #[uniffi(default = 0)]
    pub over_count: u32,
    /// Gone from the Mac, or not readable, when the backup was made.
    #[uniffi(default = 0)]
    pub unreadable: u32,
}

impl From<rimu_core::OmittedFiles> for BackupOmissions {
    /// Carry the numbers across the bridge.
    fn from(omitted: rimu_core::OmittedFiles) -> Self {
        BackupOmissions {
            too_large: omitted.too_large,
            over_total: omitted.over_total,
            over_count: omitted.over_count,
            unreadable: omitted.unreadable,
        }
    }
}

/// Why a file was left out of a backup.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum OmissionReason {
    /// Larger than one file in a backup may be (100 MiB).
    TooLarge,
    /// Did not fit in what the files may have together (1 GiB).
    OverTotal,
    /// More files than a backup may have (10,000).
    OverCount,
    /// Gone from the Mac, or not readable, when the backup was made.
    Unreadable,
}

impl From<rimu_core::OmissionReason> for OmissionReason {
    /// Carry a reason across the bridge.
    fn from(reason: rimu_core::OmissionReason) -> Self {
        match reason {
            rimu_core::OmissionReason::TooLarge => OmissionReason::TooLarge,
            rimu_core::OmissionReason::OverTotal => OmissionReason::OverTotal,
            rimu_core::OmissionReason::OverCount => OmissionReason::OverCount,
            rimu_core::OmissionReason::Unreadable => OmissionReason::Unreadable,
        }
    }
}

/// A file left out of the backup just made.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct OmittedFile {
    /// The filename of a draft's or template's file; the subject of an
    /// unsent message, empty when it has none.
    pub name: String,
    /// Why it was left out.
    pub reason: OmissionReason,
    /// What it belongs to: the name of a template, or the subject of a
    /// draft, which may be empty. Empty for an unsent message.
    #[uniffi(default = "")]
    pub owner: String,
}

impl From<rimu_core::OmittedFile> for OmittedFile {
    /// Carry a file's name, reason and owner across the bridge.
    fn from(file: rimu_core::OmittedFile) -> Self {
        OmittedFile { name: file.name, reason: file.reason.into(), owner: file.owner }
    }
}

/// How many things are lost, or not whole, because their file is not there.
/// All zero says that nothing is.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, uniffi::Record)]
pub struct BackupLosses {
    /// Files of drafts; the drafts are there without them.
    #[uniffi(default = 0)]
    pub draft_attachments: u32,
    /// Unsent messages of the outbox, gone altogether.
    #[uniffi(default = 0)]
    pub outgoing_messages: u32,
    /// Files of templates; the templates are there without them.
    #[uniffi(default = 0)]
    pub template_files: u32,
}

impl From<rimu_core::LostParts> for BackupLosses {
    /// Carry the numbers across the bridge.
    fn from(lost: rimu_core::LostParts) -> Self {
        BackupLosses {
            draft_attachments: lost.draft_attachments as u32,
            outgoing_messages: lost.outgoing_messages as u32,
            template_files: lost.template_files as u32,
        }
    }
}

/// What a backup file holds.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BackupContents {
    /// When it was made, Unix seconds.
    pub created_at: i64,
    /// The version of Rimu that made it. From the file: show it as text.
    pub app_version: String,
    /// The addresses of its accounts.
    pub accounts: Vec<String>,
    /// How many of each thing it holds.
    pub counts: BackupCounts,
    /// The size of the files of drafts, templates and the outbox in it.
    pub file_bytes: u64,
    /// How many of those files were too large or missing when it was made.
    pub missing_files: u32,
    /// Why they are not in it.
    #[uniffi(default)]
    pub omitted: BackupOmissions,
    /// Which files they are, each for every draft and template that has it
    /// (so there may be more than `missing_files`): only from [`Rimu::export_backup`],
    /// for the backup it just made. [`backup_summary`] gives none, since the
    /// file does not say.
    #[uniffi(default = [])]
    pub omitted_files: Vec<OmittedFile>,
    /// What putting it back leaves out for want of them. The counts above
    /// include these drafts, messages and templates.
    #[uniffi(default)]
    pub without: BackupLosses,
}

impl From<rimu_core::BackupSummary> for BackupContents {
    /// Carry a summary across the bridge.
    fn from(summary: rimu_core::BackupSummary) -> Self {
        BackupContents {
            created_at: summary.created_at,
            app_version: summary.app_version,
            accounts: summary.accounts,
            counts: summary.counts.into(),
            file_bytes: summary.file_bytes,
            missing_files: summary.missing_files as u32,
            omitted: summary.omitted.into(),
            omitted_files: summary.omitted_files.into_iter().map(OmittedFile::from).collect(),
            without: summary.without.into(),
        }
    }
}

/// An account an import added. It has no servers: the user confirms or
/// corrects them while signing in (`add_account` with the same address).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AccountToSignIn {
    /// Its id.
    pub account_id: i64,
    /// Its address.
    pub email: String,
    /// The IMAP server the file names; empty for none. A file can name any
    /// server: show it before a password goes there.
    pub imap_host: String,
    /// Its port; 0 for none.
    pub imap_port: u16,
    /// How the file says the connection to it is encrypted.
    pub imap_security: ImapSecurity,
    /// The SMTP server the file names, likewise.
    pub smtp_host: String,
    /// Its port; 0 for none.
    pub smtp_port: u16,
}

impl From<rimu_core::AccountToSignIn> for AccountToSignIn {
    /// Carry an added account across the bridge.
    fn from(account: rimu_core::AccountToSignIn) -> Self {
        let (imap_host, imap_port) = account.imap.unwrap_or_default();
        let (smtp_host, smtp_port) = account.smtp.unwrap_or_default();
        AccountToSignIn {
            account_id: account.id.0,
            email: account.email,
            imap_host,
            imap_port,
            imap_security: account.imap_security.into(),
            smtp_host,
            smtp_port,
        }
    }
}

/// What an import did.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ImportResult {
    /// When the file was made, Unix seconds.
    pub created_at: i64,
    /// What was added.
    pub added: BackupCounts,
    /// What was there already and left alone.
    pub already_there: BackupCounts,
    /// Entries of the file that cannot be used.
    pub unusable: u32,
    /// Files of drafts, templates and the outbox that are not in the backup.
    pub missing_files: u32,
    /// Rules added switched off, as the account has another of that name.
    pub rules_switched_off: u32,
    /// Rules added without their folder; they do not run until one is chosen.
    pub rules_without_folder: u32,
    /// Snoozed conversations that wait for their mail to be downloaded.
    pub snoozes_waiting: u32,
    /// The accounts to sign in to.
    pub accounts_to_sign_in: Vec<AccountToSignIn>,
    /// What was not added, or added without a file, for want of the files
    /// that are missing.
    #[uniffi(default)]
    pub lost: BackupLosses,
    /// Why files were left out of the backup when it was made.
    #[uniffi(default)]
    pub omitted: BackupOmissions,
}

impl From<rimu_core::ImportReport> for ImportResult {
    /// Carry a report across the bridge.
    fn from(report: rimu_core::ImportReport) -> Self {
        let restored = report.restored;
        let lost = rimu_core::LostParts::of(&restored.lost);
        ImportResult {
            created_at: report.created_at,
            added: restored.added.into(),
            already_there: restored.already_there.into(),
            unusable: restored.unusable as u32,
            missing_files: restored.missing_files as u32,
            rules_switched_off: restored.rules_switched_off as u32,
            rules_without_folder: restored.rules_without_folder as u32,
            snoozes_waiting: restored.snoozes_waiting as u32,
            accounts_to_sign_in: restored.accounts_to_sign_in.into_iter().map(Into::into).collect(),
            lost: lost.into(),
            omitted: restored.omitted.into(),
        }
    }
}

/// Accounts of which nobody can tell any more which they were, and what is not
/// put back for that. All zero says that there are none.
///
/// Their drafts are there without an account, and so are their unsent messages,
/// as drafts, where that is possible; the others are in
/// [`RecoveryResult::lost`].
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, uniffi::Record)]
pub struct UnknownAccounts {
    /// The accounts.
    #[uniffi(default = 0)]
    pub accounts: u32,
    /// Their signatures.
    #[uniffi(default = 0)]
    pub signatures: u32,
    /// Their sender addresses besides their own.
    #[uniffi(default = 0)]
    pub aliases: u32,
    /// Their mail rules.
    #[uniffi(default = 0)]
    pub rules: u32,
    /// Their snoozed conversations.
    #[uniffi(default = 0)]
    pub snoozes: u32,
    /// The answers to invitations given in them.
    #[uniffi(default = 0)]
    pub invite_answers: u32,
}

impl From<rimu_core::Counts> for UnknownAccounts {
    /// Carry the numbers across the bridge.
    ///
    /// Input: the counts of a recovery's `without_account`. What an account is
    /// not needed for is in its other numbers, which are left out.
    fn from(counts: rimu_core::Counts) -> Self {
        UnknownAccounts {
            accounts: counts.accounts as u32,
            signatures: counts.signatures as u32,
            aliases: counts.aliases as u32,
            rules: counts.rules as u32,
            snoozes: counts.snoozes as u32,
            invite_answers: counts.invite_answers as u32,
        }
    }
}

/// What a recovery did.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct RecoveryResult {
    /// What was put back from the damaged database.
    pub salvaged: BackupCounts,
    /// Whether everything that exists only on this Mac could be read there.
    pub salvaged_all: bool,
    /// What an automatic backup filled in; `None` when none was needed or
    /// there is no good one.
    pub from_backup: Option<BackupCounts>,
    /// When that backup was made, Unix seconds.
    pub backup_created_at: Option<i64>,
    /// The folder with the damaged files.
    pub damaged_files: String,
    /// How many messages on this Mac need not be downloaded again.
    pub kept_messages: u32,
    /// What was not put back, or put back without a file, because the file
    /// is neither on this Mac nor in any automatic backup.
    #[uniffi(default)]
    pub lost: BackupLosses,
    /// What belonged to accounts that nobody can name, which no file is
    /// missing for: it has to be set up again.
    #[uniffi(default)]
    pub without_account: UnknownAccounts,
}

impl From<rimu_core::RecoveryReport> for RecoveryResult {
    /// Carry a report across the bridge.
    fn from(report: rimu_core::RecoveryReport) -> Self {
        RecoveryResult {
            salvaged: report.salvaged.added.into(),
            salvaged_all: report.salvaged_all,
            from_backup: report.from_backup.map(|restored| restored.added.into()),
            backup_created_at: report.backup_created_at,
            damaged_files: report.damaged_files.to_string_lossy().into_owned(),
            kept_messages: report.kept_files as u32,
            lost: rimu_core::LostParts::of(&report.lost).into(),
            without_account: report.without_account.into(),
        }
    }
}

/// A backup Rimu made by itself.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct AutomaticBackupInfo {
    /// Its path.
    pub path: String,
    /// When it was made, Unix seconds.
    pub created_at: i64,
    /// Whether it was made before an update of the database, not by the day.
    pub before_update: bool,
}

/// Replace the damaged database of a data directory.
///
/// Input: the directory [`Rimu::open_checked`] called damaged. Call it off
/// the main thread, with no [`Rimu`] of that directory left, and open the
/// directory afterwards. It takes seconds to minutes on a large mailbox.
/// What exists only on this Mac is put back from the damaged database or the
/// newest good backup, the damaged files are moved to a folder of their own,
/// and mail is downloaded again, except what is still on this Mac. Outbox
/// messages are held, not sent.
/// Stopped halfway, it goes on when called again; until then the directory
/// stays [`OpenError::Damaged`]. Returns what was done, or why not.
#[uniffi::export]
pub fn recover_data_directory(data_dir: String) -> Result<RecoveryResult, BackupFailure> {
    Ok(rimu_core::recover(Path::new(&data_dir))?.into())
}

/// Look into a backup file without putting anything anywhere.
///
/// Input: the file's path. The whole file is read and checked. Returns what
/// it holds, or why it cannot be used.
#[uniffi::export]
pub fn backup_summary(path: String) -> Result<BackupContents, BackupFailure> {
    Ok(rimu_core::backup_summary(Path::new(&path))?.into())
}

/// The automatic backups of a data directory, newest first.
///
/// Input: the directory; it need not be open. Returns none when there are
/// none.
#[uniffi::export]
pub fn automatic_backups(data_dir: String) -> Vec<AutomaticBackupInfo> {
    let info = |backup: rimu_core::BackupFile| AutomaticBackupInfo {
        path: backup.path.to_string_lossy().into_owned(),
        created_at: backup.created_at,
        before_update: match backup.kind {
            rimu_core::BackupKind::BeforeUpdate => true,
            rimu_core::BackupKind::Daily => false,
        },
    };
    Core::automatic_backups(Path::new(&data_dir)).into_iter().map(info).collect()
}

#[uniffi::export]
impl Rimu {
    /// Write what exists only on this Mac to a file the user chose.
    ///
    /// Input: the path; a file of that name is replaced. The file has no
    /// password, token or private key in it, but drafts and signatures as
    /// plain text. Returns what it holds and which files were left out, or
    /// why it was not written.
    pub fn export_backup(&self, path: String) -> Result<BackupContents, BackupFailure> {
        Ok(self.core.export_backup(Path::new(&path))?.into())
    }

    /// Add what a backup file holds and this Mac does not.
    ///
    /// Input: the path. Nothing that is here is changed or replaced, and an
    /// automatic backup is made first. Returns what was done, or why nothing
    /// was.
    pub fn import_backup(&self, path: String) -> Result<ImportResult, BackupFailure> {
        let report = self.core.import_backup(Path::new(&path), &self.data_dir)?;
        // Sender addresses may have come with it.
        crate::address_counts::count_in_background(Arc::clone(&self.core));
        Ok(report.into())
    }

    /// Whether the database turned out to be damaged since it was opened.
    ///
    /// Once true it stays so. The next [`Rimu::open_checked`] checks the
    /// whole database and returns [`OpenError::Damaged`] if that finds it.
    pub fn database_damaged(&self) -> bool {
        self.core.store().damage_seen()
    }
}

/// Make the automatic backups on a background thread.
///
/// Inputs: the core and its data directory. The thread looks every hour
/// whether one is due and ends once the core is closed; it does not keep the
/// core open.
pub(crate) fn back_up_in_background(core: &Arc<Core>, dir: PathBuf) {
    let core = Arc::downgrade(core);
    let spawned = std::thread::Builder::new().name("rimu-backup".to_string()).spawn(move || {
        std::thread::sleep(FIRST_LOOK);
        while back_up(&core, &dir) {
            std::thread::sleep(LOOK_EVERY);
        }
    });
    if let Err(error) = spawned {
        tracing::warn!("could not start automatic backups: {error}");
    }
}

/// Make an automatic backup if one is due.
///
/// Inputs: the core and its data directory. A failure is logged and tried
/// again at the next look. Returns false once the core is closed.
fn back_up(core: &Weak<Core>, dir: &Path) -> bool {
    let Some(core) = core.upgrade() else { return false };
    match core.back_up_if_due(dir) {
        Ok(AutomaticBackup::Written(_)) => tracing::info!("local data backed up"),
        Ok(AutomaticBackup::NotDue | AutomaticBackup::Unchanged | AutomaticBackup::Nothing) => {}
        Err(error) => tracing::warn!(%error, "no automatic backup was made"),
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A data directory with an account and a template, closed again.
    fn directory() -> (tempfile::TempDir, String) {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("data").to_string_lossy().into_owned();
        let core = Core::open(Path::new(&path)).unwrap();
        core.store().add_account("me@example.com", "Me").unwrap();
        core.store().save_template(None, "Thanks", "", "Many thanks", &[]).unwrap();
        (dir, path)
    }

    /// The database file of a data directory.
    fn database(dir: &str) -> PathBuf {
        Path::new(dir).join("store").join("rimu.db")
    }

    #[test]
    fn a_damaged_database_is_told_and_recovered() {
        let (_dir, path) = directory();
        let core = Arc::new(Core::open(Path::new(&path)).unwrap());
        let weak = Arc::downgrade(&core);
        assert!(back_up(&weak, Path::new(&path)));
        drop(core);
        assert!(!back_up(&weak, Path::new(&path)), "the thread ends with the core");
        assert_eq!(automatic_backups(path.clone()).len(), 1);
        assert!(matches!(recover_data_directory(path.clone()), Err(BackupFailure::NotDamaged { .. })));
        std::fs::write(database(&path), vec![1u8; 20_000]).unwrap();
        // The log would put pages right again.
        std::fs::write(database(&path).with_extension("db-wal"), [1u8; 4096]).unwrap();
        assert!(matches!(Rimu::open_checked(path.clone(), false), Err(OpenError::Damaged { .. })));
        assert!(matches!(Rimu::open(path.clone(), false), Err(crate::RimuError::Storage { .. })));
        let result = recover_data_directory(path.clone()).unwrap();
        let counts = BackupCounts { accounts: 1, templates: 1, ..BackupCounts::default() };
        assert_eq!((result.salvaged_all, result.from_backup), (false, Some(counts)));
        assert!(Path::new(&result.damaged_files).join("rimu.db").exists());
        let rimu = Rimu::open_checked(path, false).unwrap();
        assert_eq!(rimu.templates().unwrap()[0].name, "Thanks");
        assert!(!rimu.database_damaged());
    }

    /// What a backup lacks and an import and a recovery lose crosses with
    /// its reasons; a whole one says nothing is missing.
    #[test]
    fn missing_files_and_what_is_lost_with_them_cross_the_bridge() {
        use rimu_store::{ContentHash, NewOutgoing, OutgoingSigning};
        let (dir, path) = directory();
        let file = |name: &str| dir.path().join(name).to_string_lossy().into_owned();
        let core = Core::open(Path::new(&path)).unwrap();
        let account = core.store().accounts().unwrap()[0].id;
        let raw = b"Message-ID: <out@x>\r\nSubject: Out\r\n\r\nText\r\n";
        let message = NewOutgoing {
            account,
            raw,
            mail_from: "me@example.com",
            rcpt_to: &["you@example.com".to_string()],
            subject: "Out",
            thread_anchor: None,
            preview: "Text",
            encrypt: None,
            sign: None::<OutgoingSigning>,
            footer: None,
            marks: None,
            files: &[],
        };
        core.store().enqueue_outgoing(&message, 1, 0).unwrap();
        drop(core);
        let export = |name: &str| {
            let rimu = Rimu::open_checked(path.clone(), false).unwrap();
            rimu.export_backup(file(name)).unwrap()
        };
        let whole = export("whole.rimubackup");
        assert_eq!((whole.counts.outbox, whole.missing_files), (1, 0));
        assert_eq!((whole.omitted, whole.without), (BackupOmissions::default(), BackupLosses::default()));

        let hash = ContentHash::of(raw).to_hex();
        let folder = Path::new(&path).join("store").join("messages").join(&hash[..2]).join(&hash[2..4]);
        std::fs::remove_dir_all(folder).unwrap();
        let partial = export("partial.rimubackup");
        let omitted = BackupOmissions { unreadable: 1, ..BackupOmissions::default() };
        let lost = BackupLosses { outgoing_messages: 1, ..BackupLosses::default() };
        assert_eq!((partial.missing_files, partial.omitted, partial.without), (1, omitted, lost));
        let message = OmittedFile { name: "Out".into(), reason: OmissionReason::Unreadable, owner: String::new() };
        assert_eq!((&whole.omitted_files, &partial.omitted_files), (&vec![], &vec![message]));
        let read = backup_summary(file("partial.rimubackup")).unwrap();
        assert_eq!(read, BackupContents { omitted_files: Vec::new(), ..partial }, "the file does not list names");

        for (name, omitted, lost) in
            [("partial", omitted, lost), ("whole", BackupOmissions::default(), BackupLosses::default())]
        {
            let rimu = Rimu::open_checked(file(&format!("into-{name}")), false).unwrap();
            let result = rimu.import_backup(file(&format!("{name}.rimubackup"))).unwrap();
            assert_eq!((result.omitted, result.lost), (omitted, lost), "{name}");
            assert_eq!(result.added.outbox, 1 - lost.outgoing_messages, "{name}");
        }

        // The same bytes, queued in two accounts, are two messages.
        let message = |account| rimu_core::LostFile::OutgoingMessage {
            account: rimu_store::AccountId(account),
            queued_at: 1,
            file: hash.clone(),
        };
        let lost = BackupLosses { outgoing_messages: 2, ..lost };
        let report = rimu_core::RecoveryReport {
            salvaged: Default::default(),
            salvaged_all: true,
            from_backup: None,
            backup_created_at: None,
            lost: [message(1), message(2)].into_iter().collect(),
            without_account: Default::default(),
            damaged_files: PathBuf::new(),
            kept_files: 0,
        };
        let result = RecoveryResult::from(report);
        assert_eq!((result.lost, result.without_account), (lost, UnknownAccounts::default()));
    }

    /// The app hears what is gone with accounts that nobody can name, also when
    /// no file is lost.
    #[test]
    fn what_is_gone_with_an_unknown_account_crosses_the_bridge() {
        let without_account = rimu_core::Counts {
            accounts: 1,
            signatures: 2,
            aliases: 3,
            rules: 4,
            snoozes: 5,
            invite_answers: 6,
            ..Default::default()
        };
        let report = rimu_core::RecoveryReport {
            salvaged: Default::default(),
            salvaged_all: false,
            from_backup: None,
            backup_created_at: None,
            lost: Default::default(),
            without_account,
            damaged_files: PathBuf::new(),
            kept_files: 0,
        };
        let result = RecoveryResult::from(report);
        let expected =
            UnknownAccounts { accounts: 1, signatures: 2, aliases: 3, rules: 4, snoozes: 5, invite_answers: 6 };
        assert_eq!((result.without_account, result.lost), (expected, BackupLosses::default()));
    }

    #[test]
    fn other_trouble_is_not_called_damage() {
        let (_dir, path) = directory();
        let open = Rimu::open_checked(path.clone(), false).unwrap();
        assert!(matches!(Rimu::open_checked(path.clone(), false), Err(OpenError::InUse { .. })));
        assert!(matches!(recover_data_directory(path), Err(BackupFailure::InUse { .. })));
        drop(open);
    }

    /// Every kind of trouble has its own case on both errors.
    #[test]
    fn every_problem_crosses_the_bridge() {
        use rimu_store::StoreError;
        let io = |number| StoreError::Io { path: "x".into(), source: std::io::Error::from_raw_os_error(number) };
        for problem in StoreProblem::ALL {
            let error = || match problem {
                StoreProblem::Damaged => StoreError::Damaged("x".into()),
                StoreProblem::NewerVersion => StoreError::SchemaTooNew { found: 2, supported: 1 },
                StoreProblem::NoPermission => io(13),
                StoreProblem::DiskFull => io(28),
                StoreProblem::InUse => StoreError::in_use("x"),
            };
            let open = OpenError::from(CoreError::from(error()));
            let backup = BackupFailure::from(BackupError::from(error()));
            let fits = match problem {
                StoreProblem::Damaged => {
                    matches!((open, backup), (OpenError::Damaged { .. }, BackupFailure::DatabaseDamaged { .. }))
                }
                StoreProblem::NewerVersion => {
                    matches!((open, backup), (OpenError::NewerVersion { .. }, BackupFailure::NewerVersion { .. }))
                }
                StoreProblem::NoPermission => {
                    matches!((open, backup), (OpenError::NoPermission { .. }, BackupFailure::NoPermission { .. }))
                }
                StoreProblem::DiskFull => {
                    matches!((open, backup), (OpenError::DiskFull { .. }, BackupFailure::DiskFull { .. }))
                }
                StoreProblem::InUse => matches!((open, backup), (OpenError::InUse { .. }, BackupFailure::InUse { .. })),
            };
            assert!(fits, "{problem:?}");
        }
    }

    #[test]
    fn a_file_is_exported_looked_into_and_imported() {
        let (dir, path) = directory();
        let (_other_dir, other) = directory();
        let file = dir.path().join("mine.rimubackup").to_string_lossy().into_owned();
        let rimu = Rimu::open_checked(path, false).unwrap();
        let exported = rimu.export_backup(file.clone()).unwrap();
        assert_eq!(backup_summary(file.clone()).unwrap(), exported);
        assert_eq!(exported.accounts, ["me@example.com"]);
        let other = Rimu::open_checked(other, false).unwrap();
        other.core.store().block_sender("x@example.net", 1).unwrap();
        let result = other.import_backup(file.clone()).unwrap();
        assert_eq!((result.added, result.already_there.templates), (BackupCounts::default(), 1));
        std::fs::write(&file, b"something else").unwrap();
        assert!(matches!(backup_summary(file.clone()), Err(BackupFailure::NotABackup { .. })));
        assert!(matches!(other.import_backup(file), Err(BackupFailure::NotABackup { .. })));
    }

    /// Mail from a sender address that came with a backup is counted as sent.
    #[test]
    fn mail_is_counted_again_for_imported_sender_addresses() {
        let (dir, path) = directory();
        let (_other_dir, other) = directory();
        let file = dir.path().join("mine.rimubackup").to_string_lossy().into_owned();
        let rimu = Rimu::open_checked(path, false).unwrap();
        let account = rimu.core.store().accounts().unwrap()[0].id;
        rimu.core.store().add_sender_address(account, "sales@example.com", "Sales").unwrap();
        rimu.export_backup(file.clone()).unwrap();

        let other = Rimu::open_checked(other, false).unwrap();
        let account = other.core.store().accounts().unwrap()[0].id;
        let inbox = other.core.store().upsert_mailbox(account, "INBOX", Some(rimu_store::MailboxRole::Inbox)).unwrap();
        let location = rimu_store::Location { mailbox: inbox, uid: 1, flags: rimu_store::Flags::SEEN, modseq: None };
        let raw = b"Message-ID: <1@x>\r\nFrom: sales@example.com\r\nTo: anna@example.com\r\n\r\nHello\r\n";
        other.core.ingest(&location, raw).unwrap();
        assert_eq!(other.contact_details("anna@example.com".into()).unwrap(), None);

        assert_eq!(other.import_backup(file).unwrap().added.aliases, 1);
        let deadline = std::time::Instant::now() + Duration::from_secs(20);
        while other.contact_details("anna@example.com".into()).unwrap().is_none() {
            assert!(std::time::Instant::now() < deadline, "counted in the background");
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}
