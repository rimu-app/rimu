//! Backups Rimu makes by itself, and the one the user exports.
//!
//! Automatic backups are files in one private directory (`<data>/backups`),
//! named after the time they were made, UTC. One is made when a day has
//! passed since the last and something in it changed, and one before the
//! database is migrated to a new schema. The seven newest daily ones and the
//! two newest from before an update stay.
//!
//! Making one reads a few small tables over a read-only connection, so it
//! holds up no write, and the raw files of drafts, templates and the outbox.

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use rusqlite::Connection;

use super::error::BackupError;
use super::format::{self, Backup, Header};
use super::omissions::OmittedFile;
use super::snapshot::Snapshot;
use super::summary::BackupSummary;
use crate::blobs::BlobStore;
use crate::db::Store;
use crate::error::StoreError;
use crate::private_file::write_private;

/// The extension of a backup file.
pub const BACKUP_EXTENSION: &str = "rimubackup";
/// How far apart automatic backups are, in seconds. A little under a day, so
/// that an app opened every morning makes one every morning.
const INTERVAL: i64 = 20 * 60 * 60;
/// How many daily backups are kept.
const KEEP_DAILY: usize = 7;
/// How many backups from before an update are kept.
const KEEP_BEFORE_UPDATE: usize = 2;
/// The start of an automatic backup's name.
const NAME_START: &str = "rimu-";
/// What the name of a backup from before an update ends with.
const BEFORE_UPDATE: &str = "-before-update";

/// Why an automatic backup is made.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum BackupKind {
    /// The daily one.
    Daily,
    /// The one before the database is migrated.
    BeforeUpdate,
}

impl BackupKind {
    /// Every kind, for iteration.
    pub const ALL: [BackupKind; 2] = [BackupKind::Daily, BackupKind::BeforeUpdate];

    /// How many backups of the kind are kept.
    fn keep(self) -> usize {
        match self {
            BackupKind::Daily => KEEP_DAILY,
            BackupKind::BeforeUpdate => KEEP_BEFORE_UPDATE,
        }
    }

    /// What the name of a backup of the kind ends with, before the extension.
    fn name_end(self) -> &'static str {
        match self {
            BackupKind::Daily => "",
            BackupKind::BeforeUpdate => BEFORE_UPDATE,
        }
    }
}

/// What [`Store::back_up_if_due`] did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AutomaticBackup {
    /// A new backup was written there.
    Written(PathBuf),
    /// The last one is less than a day old.
    NotDue,
    /// Nothing changed since the last one.
    Unchanged,
    /// There is nothing to back up yet.
    Nothing,
}

/// An automatic backup on disk.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BackupFile {
    /// Where it is.
    pub path: PathBuf,
    /// When it was made, Unix seconds.
    pub created_at: i64,
    /// Why it was made.
    pub kind: BackupKind,
}

/// A directory of a store's files that a backup reads from.
#[derive(Clone, Copy)]
pub(super) struct Files<'a> {
    /// The raw message files.
    pub messages: &'a BlobStore,
    /// The directory of template files.
    pub templates: &'a Path,
}

/// The automatic backups in a directory, newest first.
///
/// Input: the directory. Files with other names are passed over. Returns
/// none when the directory does not exist or cannot be read; the content of
/// the files is not looked at.
pub fn automatic_backups(dir: &Path) -> Vec<BackupFile> {
    let Ok(entries) = std::fs::read_dir(dir) else { return Vec::new() };
    let mut found: Vec<BackupFile> = entries
        .flatten()
        .filter_map(|entry| {
            let path = entry.path();
            let (created_at, kind) = parse_name(path.file_name()?.to_str()?)?;
            Some(BackupFile { path, created_at, kind })
        })
        .collect();
    found.sort_by(|a, b| b.created_at.cmp(&a.created_at).then_with(|| b.path.cmp(&a.path)));
    found
}

/// The name of an automatic backup. Inputs: the time, Unix seconds, and why
/// it is made.
fn name(created_at: i64, kind: BackupKind) -> String {
    format!("{NAME_START}{}{}.{BACKUP_EXTENSION}", timestamp(created_at), kind.name_end())
}

/// Read the name of an automatic backup.
///
/// Returns when and why it was made, or `None` for any other name.
fn parse_name(name: &str) -> Option<(i64, BackupKind)> {
    let rest = name.strip_prefix(NAME_START)?.strip_suffix(BACKUP_EXTENSION)?.strip_suffix('.')?;
    let (stamp, kind) = match rest.strip_suffix(BEFORE_UPDATE) {
        Some(stamp) => (stamp, BackupKind::BeforeUpdate),
        None => (rest, BackupKind::Daily),
    };
    Some((parse_timestamp(stamp)?, kind))
}

/// A time as `YYYYMMDD-HHMMSS`, UTC. Input: Unix seconds.
pub(super) fn timestamp(unix: i64) -> String {
    let (days, seconds) = (unix.div_euclid(86_400), unix.rem_euclid(86_400));
    // Howard Hinnant's civil_from_days.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let day_of_era = z.rem_euclid(146_097);
    let year_of_era = (day_of_era - day_of_era / 1_460 + day_of_era / 36_524 - day_of_era / 146_096) / 365;
    let day_of_year = day_of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let shifted = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * shifted + 2) / 5 + 1;
    let month = if shifted < 10 { shifted + 3 } else { shifted - 9 };
    let year = year_of_era + era * 400 + i64::from(month <= 2);
    let (hour, minute, second) = (seconds / 3_600, seconds / 60 % 60, seconds % 60);
    format!("{year:04}{month:02}{day:02}-{hour:02}{minute:02}{second:02}")
}

/// Read [`timestamp`] back. Returns Unix seconds, or `None` for other text.
fn parse_timestamp(text: &str) -> Option<i64> {
    let digits = |range: std::ops::Range<usize>| -> Option<i64> {
        let part = text.get(range)?;
        part.bytes().all(|b| b.is_ascii_digit()).then(|| part.parse().ok())?
    };
    if text.len() != 15 || text.as_bytes()[8] != b'-' {
        return None;
    }
    let (year, month, day) = (digits(0..4)?, digits(4..6)?, digits(6..8)?);
    // Howard Hinnant's days_from_civil.
    let shifted = if month <= 2 { year - 1 } else { year };
    let era = shifted.div_euclid(400);
    let year_of_era = shifted.rem_euclid(400);
    let day_of_year = (153 * (if month > 2 { month - 3 } else { month + 9 }) + 2) / 5 + day - 1;
    let days = era * 146_097 + year_of_era * 365 + year_of_era / 4 - year_of_era / 100 + day_of_year - 719_468;
    Some(days * 86_400 + digits(9..11)? * 3_600 + digits(11..13)? * 60 + digits(13..15)?)
}

/// Write a snapshot to a file and read it back.
///
/// Inputs: the snapshot, its data as JSON, where its files are, the path,
/// the database's schema version and the current time, Unix seconds. The
/// file takes its name only once all of it was read again and found good.
/// Returns the backup and the files that are not in it, by name.
pub(super) fn write_snapshot(
    snapshot: &Snapshot,
    data: &[u8],
    files: Files<'_>,
    path: &Path,
    schema_version: u32,
    now: i64,
) -> Result<(Backup, Vec<OmittedFile>), BackupError> {
    if data.len() as u64 > format::MAX_DATA {
        return Err(BackupError::TooLarge);
    }
    let header = Header {
        created_at: now,
        app_version: env!("CARGO_PKG_VERSION").to_string(),
        schema_version,
        ids: snapshot.ids,
        ..Header::default()
    };
    let hashes: Vec<String> = snapshot.data.file_hashes().into_iter().map(String::from).collect();
    let read = |hash: &str| snapshot.file(hash, files.messages, files.templates);
    let mut left_out = HashMap::new();
    write_private(
        path,
        |out| {
            left_out = format::write(out, &header, data, &hashes, &read)?;
            Ok(())
        },
        |written| Backup::read(written).map(|_| ()),
        |e| BackupError::io(path, e),
    )?;
    Ok((Backup::read(path)?, OmittedFile::named(&snapshot.data, &left_out)))
}

/// The text part of a backup.
pub(super) fn to_json(snapshot: &Snapshot) -> Result<Vec<u8>, BackupError> {
    serde_json::to_vec(&snapshot.data).map_err(|e| BackupError::Damaged(e.to_string()))
}

/// Read the local-only data of a database in use, all of it or nothing.
///
/// Inputs: the connection and the directory of template files. Returns the
/// snapshot, or [`StoreError::Damaged`] naming the tables that could not be
/// read: a backup with holes would push a whole one out.
fn whole_snapshot(conn: &Connection, templates: &Path) -> Result<Snapshot, StoreError> {
    let tx = conn.unchecked_transaction()?;
    let mut snapshot = Snapshot::read(&tx, templates);
    drop(tx);
    if snapshot.incomplete.is_empty() {
        snapshot.data.forget_file_lists();
        return Ok(snapshot);
    }
    let tables: Vec<&str> = snapshot.incomplete.into_iter().collect();
    Err(StoreError::Damaged(format!("could not read {}", tables.join(", "))))
}

/// Add a backup to the automatic ones, unless the newest holds the same.
///
/// Inputs: a connection to the database, its files, the directory of the
/// backups (made when missing), why it is made and the current time, Unix
/// seconds. Older backups past the number kept are deleted, only after the
/// new one was written and read back. Returns what was done.
pub(crate) fn back_up(
    conn: &Connection,
    files: (&BlobStore, &Path),
    dir: &Path,
    kind: BackupKind,
    now: i64,
) -> Result<AutomaticBackup, BackupError> {
    let files = Files { messages: files.0, templates: files.1 };
    let snapshot = whole_snapshot(conn, files.templates)?;
    if snapshot.data.is_empty() {
        return Ok(AutomaticBackup::Nothing);
    }
    let data = to_json(&snapshot)?;
    let newest = automatic_backups(dir).into_iter().next().and_then(|newest| format::data_hash(&newest.path));
    if newest.as_deref() == Some(blake3::hash(&data).to_hex().as_str()) {
        return Ok(AutomaticBackup::Unchanged);
    }
    crate::private_dir::create_private_dir(dir)?;
    let mut created_at = now;
    let mut path = dir.join(name(created_at, kind));
    while path.exists() {
        created_at += 1;
        path = dir.join(name(created_at, kind));
    }
    let (backup, _) = write_snapshot(&snapshot, &data, files, &path, crate::schema::version_of(conn)?, now)?;
    if backup.missing_files() > 0 {
        tracing::warn!(omitted = ?backup.omitted, "files are missing from an automatic backup");
    }
    remove_old(dir, kind);
    Ok(AutomaticBackup::Written(path))
}

/// Delete the backups of a kind past the number kept, oldest first. One
/// that cannot be deleted is logged and stays.
fn remove_old(dir: &Path, kind: BackupKind) {
    for old in automatic_backups(dir).iter().filter(|backup| backup.kind == kind).skip(kind.keep()) {
        if let Err(error) = std::fs::remove_file(&old.path) {
            tracing::warn!(%error, "could not delete an old backup");
        }
    }
}

impl Store {
    /// Make an automatic backup if it is time for one.
    ///
    /// Inputs: the directory of the backups and the current time, Unix
    /// seconds. Meant to be called now and then (every hour); it looks at
    /// the newest backup's name first and reads the database only when a day
    /// has passed. A newest backup from the future (the clock was wrong)
    /// counts as old. Returns what was done, or an error with the older
    /// backups untouched.
    pub fn back_up_if_due(&self, dir: &Path, now: i64) -> Result<AutomaticBackup, BackupError> {
        let newest = automatic_backups(dir).into_iter().next();
        if newest.is_some_and(|newest| (0..INTERVAL).contains(&(now - newest.created_at))) {
            return Ok(AutomaticBackup::NotDue);
        }
        self.back_up_now(dir, now)
    }

    /// Make an automatic backup whatever the age of the last, such as before
    /// an import.
    ///
    /// Inputs and return value: as [`Store::back_up_if_due`].
    pub fn back_up_now(&self, dir: &Path, now: i64) -> Result<AutomaticBackup, BackupError> {
        self.with_reader(|conn| back_up(conn, (&self.blobs, &self.template_files), dir, BackupKind::Daily, now))
    }

    /// Write a backup to a file the user chose.
    ///
    /// Inputs: the path (a file of that name is replaced) and the current
    /// time, Unix seconds. Only the user can read the file on this Mac.
    /// Returns what it holds, with the names of the files that had to be left
    /// out, which the file itself does not list as such; or
    /// [`BackupError::NothingToBackUp`].
    pub fn export_backup(&self, path: &Path, now: i64) -> Result<BackupSummary, BackupError> {
        self.with_reader(|conn| {
            let snapshot = whole_snapshot(conn, &self.template_files)?;
            if snapshot.data.is_empty() {
                return Err(BackupError::NothingToBackUp);
            }
            let files = Files { messages: &self.blobs, templates: &self.template_files };
            let version = crate::schema::version_of(conn)?;
            let (backup, omitted_files) = write_snapshot(&snapshot, &to_json(&snapshot)?, files, path, version, now)?;
            Ok(BackupSummary { omitted_files, ..backup.summary()? })
        })
    }

    /// [`Store::read`] for a closure that fails with a [`BackupError`].
    fn with_reader<T>(&self, f: impl FnOnce(&Connection) -> Result<T, BackupError>) -> Result<T, BackupError> {
        let result = self.read(|conn| Ok(f(conn)))?;
        if let Err(BackupError::Store(error)) = &result {
            self.note_damage(error);
        }
        result
    }
}

#[cfg(test)]
#[path = "automatic_tests.rs"]
mod store_tests;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_carry_the_time_and_the_reason() {
        for (unix, stamp) in [
            (0, "19700101-000000"),
            (951_782_399, "20000228-235959"),
            (951_782_400, "20000229-000000"),
            (1_798_101_885, "20261224-084445"),
        ] {
            assert_eq!(timestamp(unix), stamp);
            for kind in BackupKind::ALL {
                assert_eq!(parse_name(&name(unix, kind)), Some((unix, kind)));
            }
        }
        for other in [
            "rimu-.rimubackup",
            "rimu-20261224-0844.rimubackup",
            "mine.rimubackup",
            "rimu-20261224-084445",
            "rimu-2026é224-08444.rimubackup",
        ] {
            assert_eq!(parse_name(other), None, "{other}");
        }
    }
}
