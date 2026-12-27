//! Backup and recovery of the data that exists only on this Mac.
//!
//! Mail is on the server and in the raw message files. Rules, templates,
//! snoozes, drafts and the like are only in the database: this module writes
//! them to a small file ([`automatic`], [`format`]), puts such a file into a
//! store ([`restore`]) and replaces a damaged database ([`recovery`]). See
//! "Backup and recovery" in `docs/architecture.md`.

mod automatic;
mod data;
mod error;
#[cfg(test)]
mod fixture;
mod format;
mod hex;
mod omissions;
mod raw_table;
mod recovery;
mod recovery_drafts;
#[cfg(test)]
mod recovery_original_tests;
mod recovery_outbox;
#[cfg(test)]
mod recovery_part_tests;
mod recovery_parts;
#[cfg(test)]
mod recovery_row_tests;
#[cfg(test)]
mod recovery_rule_tests;
mod recovery_rules;
mod recovery_templates;
mod recovery_unplaced;
#[cfg(test)]
mod recovery_unplaced_tests;
#[cfg(test)]
mod recovery_value_tests;
mod restore;
mod snapshot;
mod summary;
mod validate;

pub use automatic::{automatic_backups, AutomaticBackup, BackupFile, BackupKind, BACKUP_EXTENSION};
pub use data::{DraftData, LocalData, OutboxData, PgpKeyData};
pub use error::BackupError;
pub use format::Backup;
pub use omissions::{LostFile, LostFiles, LostParts, OmissionReason, OmittedFile, OmittedFiles};
pub use recovery::{recover, recover_keeping_unsent, RecoveryPlaces, RecoveryReport};
pub use recovery_unplaced::UnsentAsDraft;
pub use restore::{AccountToSignIn, Origin, RestoreReport};
pub use summary::{backup_summary, BackupSummary, Counts};

pub(crate) use automatic::back_up;
pub(crate) use recovery::unfinished;

/// The tables a backup is read from: small ones, whatever the mailbox size.
///
/// Returns their names.
pub(crate) fn local_tables() -> impl Iterator<Item = &'static str> {
    snapshot::LOCAL_TABLES.iter().map(|table| table.name)
}
