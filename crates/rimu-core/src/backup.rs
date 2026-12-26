//! Backup and recovery of the data that exists only on this Mac.
//!
//! The store does the work (`backup` in `rimu-store`); this module knows the
//! data directory and what must be cleaned or parsed with more than the
//! store has: quoted HTML of drafts and OpenPGP keys of an imported file.

use std::path::Path;

use rimu_store::{
    automatic_backups, AutomaticBackup, Backup, BackupError, BackupFile, BackupSummary, LocalData, Origin,
    RecoveryPlaces, RecoveryReport, RestoreReport, StoreError,
};

use crate::actions::unix_now;
use crate::quoted::clean_quoted;
use crate::removed_account::unsent_of_unknown_account;
use crate::signed_mail::SenderKeyImport;
use crate::{Core, INDEX_DIR, STORE_DIR, VECTORS_DIR};

/// Directory of the automatic backups inside the data directory.
pub(crate) const BACKUPS_DIR: &str = "backups";
/// Directory that gets the files of a damaged database.
const DAMAGED_DIR: &str = "damaged";

/// What importing a file did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ImportReport {
    /// When the file was made, Unix seconds.
    pub created_at: i64,
    /// What was added and what was there already.
    pub restored: RestoreReport,
}

/// Replace the damaged database of a data directory.
///
/// Input: the data directory, which no [`Core`] and no other process has
/// open. The damaged files are moved to `damaged/<time>`; what exists only
/// on this Mac is read from them, or from the newest good backup where they
/// cannot be read. What was written in an account that neither names is kept as
/// drafts without an account. Search index and vectors are built again. An interrupted
/// recovery goes on where it stopped. Returns what was done;
/// [`BackupError::NotDamaged`] when nothing is wrong; or the error that
/// stopped it, after which nothing is lost and it can be called again.
pub fn recover(dir: &Path) -> Result<RecoveryReport, BackupError> {
    let index = dir.join(INDEX_DIR);
    if rimu_search::index_in_use(&index) {
        return Err(StoreError::in_use("the data directory is open in another process").into());
    }
    let places = RecoveryPlaces {
        store: dir.join(STORE_DIR),
        backups: dir.join(BACKUPS_DIR),
        damaged: dir.join(DAMAGED_DIR),
        derived: vec![index, dir.join(VECTORS_DIR)],
    };
    rimu_store::recover_keeping_unsent(&places, unix_now(), &mut unsent_of_unknown_account)
}

impl Core {
    /// Make an automatic backup when a day has passed since the last and
    /// something changed, and forget what an earlier recovery left waiting
    /// for too long.
    ///
    /// Input: the data directory the core was opened with. Cheap when
    /// nothing is due; meant to be called every hour. Returns what was done.
    pub fn back_up_if_due(&self, dir: &Path) -> Result<AutomaticBackup, BackupError> {
        let now = unix_now();
        self.store().drop_stale_waiting_snoozes(now)?;
        self.store().drop_stale_kept_files(now)?;
        self.store().back_up_if_due(&dir.join(BACKUPS_DIR), now)
    }

    /// The automatic backups of a data directory, newest first.
    pub fn automatic_backups(dir: &Path) -> Vec<BackupFile> {
        automatic_backups(&dir.join(BACKUPS_DIR))
    }

    /// Write what exists only on this Mac to a file.
    ///
    /// Input: the path the user chose; a file of that name is replaced.
    /// Returns what the file holds.
    pub fn export_backup(&self, path: &Path) -> Result<BackupSummary, BackupError> {
        self.store().export_backup(path, unix_now())
    }

    /// Add what a file holds and the store does not.
    ///
    /// Inputs: the file and the data directory the core was opened with,
    /// where a backup of the present state is made first, so that an import
    /// can be looked back from. What the store has is never changed or
    /// replaced; importing a file twice adds nothing the second time.
    /// Accounts are added without servers and are listed in the report to be
    /// signed in to. Messages of an outbox are held. Returns what was done,
    /// or an error with nothing added.
    pub fn import_backup(&self, path: &Path, dir: &Path) -> Result<ImportReport, BackupError> {
        let mut backup = Backup::read(path)?;
        let now = unix_now();
        if let Err(error) = self.store().back_up_now(&dir.join(BACKUPS_DIR), now) {
            tracing::warn!(%error, "no backup was made before an import");
        }
        self.clean_drafts(backup.data_mut());
        let mut restored = self.store().restore_backup(&backup, Origin::ChosenFile, now)?;
        self.add_keys(backup.data(), &mut restored);
        if restored.added.settings > 0 {
            // The choice is held in memory as well. Everything is stored by
            // now; at worst it takes effect at the next start.
            let applied = crate::encrypted_mail::stored_search_setting(self.store())
                .and_then(|on| self.set_search_encrypted_mail(on));
            if let Err(error) = applied {
                tracing::warn!(%error, "an imported setting is used from the next start on");
            }
        }
        Ok(ImportReport { created_at: backup.created_at(), restored })
    }

    /// Clean the quoted HTML of a file's drafts, which would be sent as it is.
    fn clean_drafts(&self, data: &mut LocalData) {
        let (trackers, _) = self.tracker_lists().current();
        for draft in data.all_drafts_mut() {
            draft.quoted_html = draft.quoted_html.take().map(|html| clean_quoted(&html, &trackers));
        }
    }

    /// Add the OpenPGP keys of a file as if the user added each by hand.
    ///
    /// Inputs: the file's data and the report to count them in. A key that
    /// is none, or names none of its addresses, is counted as unusable; why
    /// one could not be stored is logged.
    fn add_keys(&self, data: &LocalData, report: &mut RestoreReport) {
        for key in &data.pgp_keys {
            let Some(bytes) = key.key_bytes() else {
                report.unusable += 1;
                continue;
            };
            let (mut added, mut known) = (false, false);
            for email in &key.emails {
                let is_there = self.store().has_pgp_key_for(&key.fingerprint, email).unwrap_or(false);
                match self.add_sender_key(&bytes, email) {
                    Ok(SenderKeyImport::Added) if is_there => known = true,
                    Ok(SenderKeyImport::Added) => added = true,
                    Ok(SenderKeyImport::NotAKey | SenderKeyImport::OtherAddress) => {}
                    Err(error) => tracing::warn!(%error, "a key of a backup could not be added"),
                }
            }
            match (added, known) {
                (true, _) => report.added.pgp_keys += 1,
                (false, true) => report.already_there.pgp_keys += 1,
                (false, false) => report.unusable += 1,
            }
        }
    }
}

#[cfg(test)]
mod tests;
