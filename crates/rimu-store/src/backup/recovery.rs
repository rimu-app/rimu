//! Replacing a damaged database by a new one, with the data that exists only
//! on this Mac put back.
//!
//! Everything happens in the working directory `recovery` inside the store
//! directory until the new database is finished:
//!
//! 1. The damaged files are copied (`copy.db`); SQLite only ever opens the
//!    copy. Without damage in it, recovery stops here.
//! 2. What can be read from the copy is written as a backup file
//!    (`salvaged`), and then `plan` is, which says what was missing from it
//!    and which automatic backup fills that. From here a recovery that was
//!    interrupted goes on with step 3. When an earlier version wrote the
//!    plan, that may say less of the templates, so the copy is asked for the
//!    rest. What was salvaged is not read anew while it can be opened.
//! 3. A new database is made beside the old one (`new.db`), and both are put
//!    into it, the salvaged data first: it is newer. A file either names
//!    that is not on this Mac is taken from the newest automatic backup that
//!    has it.
//! 4. The damaged files are moved into a dated directory, `moved` is
//!    written, and the new database takes their place.
//!
//! The damaged files are moved, never changed or deleted, and automatic
//! backups are only read. As long as the working directory is there and the
//! new database is not in place, the store does not open
//! ([`unfinished`]), so no empty database takes the place of the old one.
//! Mail is downloaded again; the message files on disk are listed in the new
//! database so that sync takes them from there (`kept_files.rs`).

use std::collections::{BTreeSet, HashMap};
use std::fs::File;
use std::path::{Path, PathBuf};

use rusqlite::{Connection, OpenFlags};
use serde::{Deserialize, Serialize};

use super::automatic::{self, automatic_backups, timestamp, Files};
use super::data::{AccountData, LocalData, TemplateData, TemplateFileData};
use super::error::BackupError;
use super::format::Backup;
use super::omissions::LostFiles;
use super::{recovery_drafts, recovery_outbox, recovery_parts, recovery_rules, recovery_templates, recovery_unplaced};
use super::{recovery_unplaced::UnsentAsDraft, validate};
use super::restore::{message_file, Origin, RestoreReport};
use super::snapshot::{tables, Snapshot, UnreadRows};
use super::summary::Counts;
use crate::blobs::{BlobStore, ContentHash};
use crate::db::{Store, BLOBS_DIR, DB_NAME, TEMPLATE_FILES_DIR};
use crate::error::StoreError;
use crate::kept_files::{header_message_id, list_kept_files, KeptFile};
use crate::private_file::{sync_dir, write_private};
use crate::types::AccountId;

/// The working directory inside the store directory.
const WORK_DIR: &str = "recovery";
/// In it: the copy of the damaged database.
const COPY: &str = "copy.db";
/// In it: the data read from the copy, as a backup file.
const SALVAGED: &str = "salvaged";
/// In it: the [`Plan`]; its presence says that `salvaged` is finished.
const PLAN: &str = "plan";
/// In it: the new database.
const NEW: &str = "new.db";
/// In it: a file that says the damaged files were moved away.
const MOVED: &str = "moved";
/// In it: the file whose lock says a recovery is running.
const LOCK: &str = "lock";

/// Where a recovery reads from and writes to.
#[derive(Debug, Clone)]
pub struct RecoveryPlaces {
    /// The store directory.
    pub store: PathBuf,
    /// The directory of automatic backups.
    pub backups: PathBuf,
    /// The directory that gets a dated directory with the damaged files.
    pub damaged: PathBuf,
    /// Directories made from the old database (search index, vectors); they
    /// name messages by id and are deleted, to be built again.
    pub derived: Vec<PathBuf>,
}

/// What a recovery did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecoveryReport {
    /// What was read from the damaged database and put back.
    pub salvaged: RestoreReport,
    /// Whether all of the local-only data could be read from it.
    pub salvaged_all: bool,
    /// What was put back from an automatic backup, if one was needed and
    /// there was a good one. Files taken from backups for what was read from
    /// the damaged database are not in it.
    pub from_backup: Option<RestoreReport>,
    /// When that backup was made, Unix seconds.
    pub backup_created_at: Option<i64>,
    /// Drafts' files, messages of the outbox and templates' files that were
    /// named there and are neither on this Mac nor in any automatic backup.
    /// Also the unsent messages of the accounts in `without_account` that did
    /// not become a draft.
    pub lost: LostFiles,
    /// The accounts of which nobody can tell which they were, for neither the
    /// damaged database nor a backup says it, with what is not put back for
    /// that: signatures, sender addresses, rules, snoozes and answers to invitations.
    /// Their drafts are there without an account. Also such things of which the
    /// account, or of a snooze the conversation or the time, is all that could
    /// not be read: then there may be no account among the counts.
    pub without_account: Counts,
    /// Where the damaged files are now.
    pub damaged_files: PathBuf,
    /// How many message files on disk need not be downloaded again.
    pub kept_files: usize,
}

/// What steps 1 and 2 found out, kept for a recovery that is interrupted. One
/// without all of these fields is an [`EarlierPlan`].
#[derive(Debug, Clone, Serialize, Deserialize)]
struct Plan {
    /// The name of the directory the damaged files go to.
    folder: String,
    /// The tables that could not be read whole.
    incomplete: BTreeSet<String>,
    /// The templates whose own row could not be read, each with its key and
    /// the files listed for it.
    unread_templates: Vec<TemplateData>,
    /// The keys of the templates the user removed.
    removed_templates: BTreeSet<String>,
    /// What was read of things whose own row could not be. `None` if an
    /// earlier version did the reading, which did not note it.
    #[serde(default)]
    unread: Option<UnreadRows>,
}

/// What the plan of an earlier version says.
#[derive(Debug, Clone, Default, Deserialize)]
struct EarlierPlan {
    /// As in [`Plan`].
    folder: String,
    /// As in [`Plan`].
    incomplete: BTreeSet<String>,
    /// The files listed for each template that could not be read. Not every
    /// version wrote them.
    #[serde(default)]
    stray_template_files: Vec<Vec<TemplateFileData>>,
}

impl EarlierPlan {
    /// The templates it lists files of, as [`Plan::unread_templates`]. It does
    /// not know their keys.
    fn unread_templates(&self) -> Vec<TemplateData> {
        let lists = self.stray_template_files.iter();
        lists.map(|files| TemplateData { files: files.clone(), ..TemplateData::default() }).collect()
    }
}

/// Whether a recovery was started and has not put its new database in place.
///
/// Input: the store directory. One that only had to clean up after itself is
/// finished here. Returns true when the store must not be opened.
pub(crate) fn unfinished(store: &Path) -> bool {
    let work = store.join(WORK_DIR);
    if !work.is_dir() {
        return false;
    }
    if work.join(MOVED).exists() && store.join(DB_NAME).exists() {
        remove_dir(&work);
        return false;
    }
    true
}

/// Replace a damaged database.
///
/// Inputs: the places and the current time, Unix seconds. The store must not
/// be open. An interrupted recovery is taken up where it stopped. Returns
/// what was done; or [`BackupError::NotDamaged`], having changed nothing,
/// when the full check finds no damage; [`StoreError::SchemaTooNew`] for a
/// database of a newer Rimu; or the error that stopped it, after which the
/// damaged files are where they were or in the dated directory, and calling
/// this again goes on. An unsent message of an account that nobody can name is
/// lost; [`recover_keeping_unsent`] keeps it.
pub fn recover(places: &RecoveryPlaces, now: i64) -> Result<RecoveryReport, BackupError> {
    recover_keeping_unsent(places, now, &mut |_| None)
}

/// [`recover`], with the unsent messages of accounts that nobody can name kept
/// as drafts without an account.
///
/// Inputs: the places, the current time, Unix seconds, and what makes a draft of
/// a message. Returns what [`recover`] does.
pub fn recover_keeping_unsent(
    places: &RecoveryPlaces,
    now: i64,
    as_draft: UnsentAsDraft<'_>,
) -> Result<RecoveryReport, BackupError> {
    let work = places.store.join(WORK_DIR);
    crate::private_dir::create_private_dir(&work)?;
    let _lock = lock(&work)?;
    let messages = BlobStore::open(&places.store.join(BLOBS_DIR))?;
    let plan = match (read_plan(&work), read_earlier_plan(&work)) {
        (Some(plan), _) => plan,
        (None, Some(earlier)) if Backup::read(&work.join(SALVAGED)).is_ok() => complete_plan(places, &work, earlier)?,
        // The damaged files may have been moved, but their copy is here.
        (None, Some(earlier)) if open_copy(&work).is_some() || !places.store.join(DB_NAME).exists() => {
            read_damaged(places, &work, &messages, earlier, now)?
        }
        (None, Some(_) | None) => match salvage(places, &work, &messages, now) {
            Ok(plan) => plan,
            Err(error) => {
                // Nothing was moved yet: the next try starts afresh, and a
                // database that is in order opens again.
                remove_dir(&work);
                return Err(error);
            }
        },
    };
    let report = rebuild(places, &work, &messages, &plan, (now, as_draft))?;
    switch(places, &work, &plan)?;
    Ok(report)
}

/// Take the lock of the working directory.
///
/// Returns the file that holds it, or a busy error when another recovery
/// runs.
fn lock(work: &Path) -> Result<File, BackupError> {
    let path = work.join(LOCK);
    let file = File::create(&path).map_err(|e| BackupError::io(&path, e))?;
    match file.try_lock() {
        Ok(()) => Ok(file),
        Err(std::fs::TryLockError::WouldBlock) => {
            Err(StoreError::in_use("another recovery is running").into())
        }
        Err(std::fs::TryLockError::Error(e)) => Err(BackupError::io(&path, e)),
    }
}

/// The plan of an interrupted recovery whose salvaged data is whole. Input:
/// the working directory. Returns `None` also for one that says less.
fn read_plan(work: &Path) -> Option<Plan> {
    let plan: Plan = serde_json::from_slice(&std::fs::read(work.join(PLAN)).ok()?).ok()?;
    Backup::read(&work.join(SALVAGED)).ok()?;
    Some(plan)
}

/// What a plan that [`read_plan`] cannot use says all the same. Input: the
/// working directory.
fn read_earlier_plan(work: &Path) -> Option<EarlierPlan> {
    serde_json::from_slice(&std::fs::read(work.join(PLAN)).ok()?).ok()
}

/// Add to the plan of an earlier version what it does not say.
///
/// Inputs: the places, the working directory with data that was salvaged and
/// can be read, and the plan. The copy of the database tells the rest, unless
/// it can be read less well by now than it was then: the files the plan lists
/// are used in that case. Nothing is written.
fn complete_plan(places: &RecoveryPlaces, work: &Path, earlier: EarlierPlan) -> Result<Plan, BackupError> {
    let salvaged = Backup::read(&work.join(SALVAGED))?.data;
    let templates = places.store.join(TEMPLATE_FILES_DIR);
    let copy = open_copy(work).map(|(conn, version)| read_copy(&conn, &templates, version));
    let listed = earlier.unread_templates();
    let copy = copy.filter(|copy| copy.has_templates_of(&salvaged, &listed));
    let (unread_templates, removed_templates) =
        copy.map_or((listed, BTreeSet::new()), |copy| (copy.unread_templates, copy.removed_templates));
    let EarlierPlan { folder, incomplete, stray_template_files: _ } = earlier;
    Ok(Plan { folder, incomplete, unread_templates, removed_templates, unread: None })
}

/// Steps 1 and 2: read what can be read from a copy of the damaged files.
///
/// Inputs: the places, the working directory, the message files and the
/// time. Returns the plan, which is on disk by then.
fn salvage(places: &RecoveryPlaces, work: &Path, messages: &BlobStore, now: i64) -> Result<Plan, BackupError> {
    let original = places.store.join(DB_NAME);
    for suffix in ["", "-wal"] {
        let from = with_suffix(&original, suffix);
        let to = with_suffix(&work.join(COPY), suffix);
        let _ = std::fs::remove_file(&to);
        match std::fs::copy(&from, &to) {
            Ok(_) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(BackupError::io(&from, e)),
        }
    }
    let _ = std::fs::remove_file(with_suffix(&work.join(COPY), "-shm"));
    check_damaged(&original, &work.join(COPY), &places.store.join(BLOBS_DIR))?;
    let start = EarlierPlan { folder: free_folder(&places.damaged, now), ..EarlierPlan::default() };
    read_damaged(places, work, messages, start, now)
}

/// Step 2: read what can be read from the copy.
///
/// Inputs: the places, the working directory, the message files, the directory
/// for the damaged files with the tables that are known to be damaged, and the
/// time. Returns the plan, which is on disk by then.
fn read_damaged(
    places: &RecoveryPlaces,
    work: &Path,
    messages: &BlobStore,
    earlier: EarlierPlan,
    now: i64,
) -> Result<Plan, BackupError> {
    let templates = places.store.join(TEMPLATE_FILES_DIR);
    let (snapshot, version) = match open_copy(work) {
        Some((conn, version)) => (read_copy(&conn, &templates, version), version),
        None => (Snapshot::unreadable(earlier.unread_templates()), 0),
    };
    let files = Files { messages, templates: &templates };
    let data = automatic::to_json(&snapshot)?;
    automatic::write_snapshot(&snapshot, &data, files, &work.join(SALVAGED), version, now)?;
    let incomplete = snapshot.incomplete.iter().chain(&snapshot.senseless).map(|table| table.to_string());
    let plan = Plan {
        folder: earlier.folder,
        incomplete: incomplete.chain(earlier.incomplete).collect(),
        unread_templates: snapshot.unread_templates,
        removed_templates: snapshot.removed_templates,
        unread: Some(snapshot.unread),
    };
    let path = work.join(PLAN);
    let json = serde_json::to_vec(&plan).map_err(|e| BackupError::Damaged(e.to_string()))?;
    write_private(&path, |out| out.write_all(&json), |_| Ok(()), |e| BackupError::io(&path, e))?;
    Ok(plan)
}

/// Read the local-only data of the copy.
///
/// Inputs: the copy, the directory of template files and the copy's schema
/// version. A table that is gone from a schema of this version counts as
/// not read; in an older schema it may not have been there yet.
fn read_copy(conn: &Connection, templates: &Path, version: u32) -> Snapshot {
    let mut snapshot = Snapshot::read(conn, templates);
    if version == crate::schema::supported_version() {
        let is_gone = |table: &&'static str| {
            let sql = "SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1)";
            !conn.query_row(sql, [table], |row| row.get::<_, bool>(0)).unwrap_or(false)
        };
        snapshot.incomplete.extend(super::local_tables().filter(is_gone));
    }
    snapshot
}

/// Make sure the database is damaged and was written by a version this one
/// knows.
///
/// Inputs: the original file (looked at from outside only), its copy and the
/// directory of message files. Returns [`BackupError::NotDamaged`] or
/// [`StoreError::SchemaTooNew`] when it is no case for recovery, and any
/// error of the check that does not mean damage.
fn check_damaged(original: &Path, copy: &Path, messages: &Path) -> Result<(), BackupError> {
    let checked = crate::damage::check_file(original, messages).and_then(|()| {
        if !copy.exists() {
            // No database and no mail: a store that was never used.
            return Ok(());
        }
        let conn = Connection::open(copy)?;
        let (found, supported) = (crate::schema::version_of(&conn)?, crate::schema::supported_version());
        if found > supported {
            return Err(StoreError::SchemaTooNew { found, supported });
        }
        crate::damage::check(&conn, true)
    });
    match checked {
        Ok(()) => Err(BackupError::NotDamaged),
        Err(error) if error.problem() == Some(crate::damage::StoreProblem::Damaged) => Ok(()),
        Err(error) => Err(error.into()),
    }
}

/// Open the copy for reading.
///
/// Input: the working directory. Returns it with its schema version, or `None`
/// when it is no database at all, is missing, or is empty: an empty file is a
/// database without a schema.
fn open_copy(work: &Path) -> Option<(Connection, u32)> {
    let conn = Connection::open_with_flags(
        work.join(COPY),
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .ok()?;
    // Reads past a schema entry that makes no sense.
    let _ = conn.pragma_update(None, "writable_schema", true);
    let version = crate::schema::version_of(&conn).ok().filter(|version| *version > 0)?;
    Some((conn, version))
}

/// Step 3: make the new database and put everything into it.
///
/// Inputs: the places, the working directory, the message files, the plan, and
/// the time with what makes a draft of an unsent message. A half-made one from before is thrown away. Returns the
/// report; the database is closed and whole in one file.
fn rebuild(
    places: &RecoveryPlaces,
    work: &Path,
    messages: &BlobStore,
    plan: &Plan,
    (now, as_draft): (i64, UnsentAsDraft<'_>),
) -> Result<RecoveryReport, BackupError> {
    let new = work.join(NEW);
    for suffix in ["-wal", "-shm", ""] {
        let path = with_suffix(&new, suffix);
        match std::fs::remove_file(&path) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(BackupError::io(&path, e)),
        }
    }
    let store = Store::open_files(&new, &places.store)?;
    let mut salvaged = Backup::read(&work.join(SALVAGED))?;
    let mut unread = plan.unread.clone().unwrap_or_default();
    let read = |file: automatic::BackupFile| Backup::read(&file.path).ok();
    // Where everything was read, a backup has nothing to give but for the rows
    // that make no sense.
    let mut backup = None;
    if !plan.incomplete.is_empty() {
        backup = automatic_backups(&places.backups).into_iter().find_map(read);
    }
    // One made after the damage has these rows as they are now.
    let mut older = Vec::new();
    let outbox = [&tables::OUTBOX, &tables::OUTBOX_FILE];
    let lacks_originals = outbox.iter().any(|table| plan.incomplete.contains(table.name));
    let is_unclear = lacks_originals || !unread.snoozes.is_empty() || unread.accounts.iter().any(lacks_file);
    if is_unclear || has_gaps(&salvaged.data) || backup.as_ref().is_some_and(|backup| has_gaps(&backup.data)) {
        older = automatic_backups(&places.backups).into_iter().filter_map(read).collect();
    }
    for older in &older {
        // Before anything is settled: accounts are found by their addresses.
        for data in [Some(&mut salvaged), backup.as_mut()].into_iter().flatten().map(Backup::data_mut) {
            recovery_parts::mend_addresses(data, &older.data);
            recovery_outbox::mend_files(&mut data.accounts, &older.data);
        }
        recovery_outbox::mend_files(&mut unread.accounts, &older.data);
    }
    let ids = backup.as_ref().map_or(salvaged.header.ids, |backup| salvaged.header.ids.max(backup.header.ids));
    store.raise_mail_ids(ids)?;
    let directory = places.store.join(TEMPLATE_FILES_DIR);
    let mut lost_files = recovery_templates::settle(
        &salvaged.data,
        backup.as_mut().map(Backup::data_mut),
        (&plan.unread_templates, &plan.removed_templates),
        &plan.incomplete,
    );
    unread.disputed_attachments.iter().for_each(|file| lost_files.add(recovery_drafts::nobodys(file)));
    for template in &unread.disputed_templates {
        let files = template.files.iter();
        files.for_each(|file| lost_files.add(recovery_templates::lost(&template.name, file)));
    }
    // What goes in with the salvaged data and is from the backup.
    let mut taken = Counts::default();
    // Where every account was read, one that is not there was removed, or a row
    // names the wrong one.
    let has_all_accounts = !plan.incomplete.contains(tables::ACCOUNT.name);
    if let (Some(backup), false, true) = (&backup, has_all_accounts, plan.unread.is_some()) {
        taken = recovery_parts::name_unread_accounts(salvaged.data_mut(), &backup.data, &unread.accounts);
    }
    let doubtful: BTreeSet<i64> = unread.accounts.iter().filter(|_| has_all_accounts).map(|one| one.id).collect();
    recovery_unplaced::add(salvaged.data_mut(), unread.accounts, backup.as_ref().map(|backup| &backup.data));
    for older in &older {
        recovery_parts::mend_snoozes(salvaged.data_mut(), &older.data, &mut unread.snoozes);
    }
    // Unlike a backup file, the plan has the ids as they were read.
    salvaged.data_mut().keep_message_ids();
    if let Some(backup) = &mut backup {
        let mut incomplete = plan.incomplete.clone();
        match &plan.unread {
            Some(unread) => {
                recovery_parts::settle_pgp_keys(&salvaged.data, backup.data_mut(), &unread.pgp_keys, &plan.incomplete);
                recovery_parts::settle_snoozes(salvaged.data_mut(), backup.data_mut(), &plan.incomplete);
            }
            None => recovery_rules::doubt_all(salvaged.data_mut(), backup.data_mut(), &mut incomplete),
        }
        let made_at = backup.header.created_at;
        let unclear =
            recovery_drafts::settle(salvaged.data_mut(), (backup.data_mut(), made_at), &plan.incomplete, messages);
        lost_files.join(&unclear);
        recovery_outbox::settle(salvaged.data_mut(), backup.data_mut(), &plan.incomplete);
        taken.rules = recovery_rules::settle(salvaged.data_mut(), backup.data_mut(), &incomplete);
        recovery_parts::keep_default_senders(&salvaged.data, backup.data_mut());
    }
    for file in &unread.stray_attachments {
        let drafts = salvaged.data.all_drafts().chain(backup.iter().flat_map(|backup| backup.data.all_drafts()));
        if !drafts.flat_map(|draft| &draft.attachments).any(|one| one.is_same_file(file)) {
            lost_files.add(recovery_drafts::nobodys(file));
        }
    }
    unread.stray_originals.retain(|file| {
        let accounts = salvaged.data.accounts.iter().chain(backup.iter().flat_map(|backup| &backup.data.accounts));
        let mut originals = accounts.flat_map(|account| &account.outbox).flat_map(|message| &message.files);
        !originals.any(|one| (&one.file, &one.filename) == (&file.file, &file.filename))
    });
    let mut unplaced = recovery_unplaced::take(salvaged.data_mut(), &doubtful);
    unplaced.counts.snoozes += unread.snoozes.len();
    if let Some(backup) = &mut backup {
        // Only what is to be added is left in it. The accounts are counted above.
        unplaced.outbox.append(&mut recovery_unplaced::take(backup.data_mut(), &BTreeSet::new()).outbox);
    }
    let mut fetched = files_on_disk(&mut salvaged, messages, &directory)?;
    fetched.extend(fetch_files(&mut salvaged, unplaced.file_hashes(), messages, &places.backups)?);
    let mut salvaged_report = store.restore_backup(&salvaged, Origin::Own, now)?;
    let mut from_backup = None;
    if let Some(mut backup) = backup {
        keep_incomplete(backup.data_mut(), &addresses(&salvaged.data), &plan.incomplete);
        fetched.extend(files_on_disk(&mut backup, messages, &directory)?);
        fetched.extend(fetch_files(&mut backup, std::iter::empty(), messages, &places.backups)?);
        let mut report = store.restore_backup(&backup, Origin::Own, now)?;
        let (read, added) = (&mut salvaged_report.added, &mut report.added);
        for (read, added, taken) in [
            (&mut read.accounts, &mut added.accounts, taken.accounts),
            (&mut read.signatures, &mut added.signatures, taken.signatures),
            (&mut read.rules, &mut added.rules, taken.rules),
        ] {
            let taken = taken.min(*read);
            *read -= taken;
            *added += taken;
        }
        from_backup = Some((report, backup.header.created_at));
    }
    store.write(|tx| crate::templates::keep_removed_keys(tx, &plan.removed_templates))?;
    let mut lost = salvaged_report.lost.clone();
    lost.join(&lost_files);
    if let Some((report, _)) = &from_backup {
        lost.join(&report.lost);
        lost = store.still_lost(lost)?;
    }
    let (unsent, mut undelivered) = recovery_unplaced::keep_unsent(&store, messages, &unplaced, as_draft)?;
    salvaged_report.added.drafts += unsent;
    if unsent > 0 {
        // Any of these drafts may have had them. A message in the outbox is whole
        // without them.
        unread.stray_originals.iter().for_each(|file| undelivered.add(recovery_unplaced::lost_original(None, file)));
    }
    lost.join(&undelivered);
    if unplaced.counts != Counts::default() {
        tracing::warn!(counts = ?unplaced.counts, "what belongs to accounts that nobody can name is not put back");
    }
    // Those of templates, which are stored elsewhere by now. What was there
    // before may be a message's file, which is listed below.
    for hash in &fetched {
        store.discard_blob_if_unused(hash);
    }
    store.raise_account_ids(ids)?;
    let kept_files = keep_message_files(&store, work, messages, now)?;
    store.close()?;
    File::open(&new).and_then(|file| file.sync_all()).map_err(|e| BackupError::io(&new, e))?;
    Ok(RecoveryReport {
        salvaged: salvaged_report,
        salvaged_all: plan.incomplete.is_empty(),
        backup_created_at: from_backup.as_ref().map(|(_, created_at)| *created_at),
        from_backup: from_backup.map(|(report, _)| report),
        lost,
        without_account: unplaced.counts,
        damaged_files: places.damaged.join(&plan.folder),
        kept_files,
    })
}

/// Whether the file of a message in the outbox of an account could not be read.
fn lacks_file(account: &AccountData) -> bool {
    account.outbox.iter().any(recovery_outbox::lacks_file)
}

/// Whether an older backup may know what makes no sense in the data: the address
/// of an account or the file of a message.
fn has_gaps(data: &LocalData) -> bool {
    data.accounts.iter().any(|account| !validate::has_usable_address(account) || lacks_file(account))
}

/// Take the files of templates that a backup names and does not have from the
/// directory of template files, where they are under their keys.
///
/// Inputs: the backup, the message files, where they go, and that directory.
/// Returns what [`fetch_files`] does.
fn files_on_disk(
    backup: &mut Backup,
    messages: &BlobStore,
    directory: &Path,
) -> Result<Vec<ContentHash>, BackupError> {
    let mut fetched = Vec::new();
    for file in backup.data.templates.iter_mut().flat_map(|template| &mut template.files) {
        if backup.files.contains_key(&file.file) {
            continue;
        }
        let Some(name) = recovery_templates::hash_on_disk(directory, file) else { continue };
        let Some(hash) = message_file(&name).filter(|hash| !messages.holds(hash)) else {
            file.file = name;
            continue;
        };
        let bytes = crate::templates::file_path(directory, &file.key).and_then(|path| std::fs::read(path).ok());
        if let Some(bytes) = bytes.filter(|bytes| ContentHash::of(bytes) == hash) {
            if messages.replace(&hash, &bytes)? {
                fetched.push(hash);
            }
            file.file = name;
        }
    }
    Ok(fetched)
}

/// Bring back the files a backup names and that neither it nor this Mac has
/// from the automatic backups, each from the newest good one that has it.
///
/// Inputs: the backup; the hashes (hex) of other files that are needed, which
/// the backup itself may have too; the message files, where they go; and the
/// directory of automatic backups. A file is known by its hash. That of a template's
/// file that could not be read is not known: it is found by its key and
/// written into the data. Nothing but bytes is taken, so what the user
/// deleted since stays deleted. Returns the message files that were not
/// there before, to which nothing may refer once the backup is put back, or
/// the error of writing one; a backup that cannot be read is passed over.
fn fetch_files<'a>(
    backup: &mut Backup,
    others: impl Iterator<Item = &'a str>,
    messages: &BlobStore,
    backups: &Path,
) -> Result<Vec<ContentHash>, BackupError> {
    let absent = |hash: &str| message_file(hash).filter(|hash| !messages.holds(hash));
    let named = backup.data.file_hashes().into_iter().filter(|hash| !backup.files.contains_key(*hash));
    let find = |name: &str| Some((name.to_string(), absent(name)?));
    let mut wanted: HashMap<String, ContentHash> = named.filter_map(find).chain(others.filter_map(find)).collect();
    let mut fetched = take_files(backup, &mut wanted, messages)?;
    for file in automatic_backups(backups) {
        let templates = backup.data.templates.iter_mut().flat_map(|template| &mut template.files);
        let mut unknown: Vec<_> = templates.filter(|file| file.is_missing() && !file.key.is_empty()).collect();
        if wanted.is_empty() && unknown.is_empty() {
            break;
        }
        let Ok(older) = Backup::read(&file.path) else { continue };
        let known = older.data.templates.iter().flat_map(|template| &template.files);
        let known: HashMap<&str, &str> = known
            .filter(|file| !file.key.is_empty() && older.files.contains_key(&file.file))
            .map(|file| (file.key.as_str(), file.file.as_str()))
            .collect();
        for file in &mut unknown {
            let Some(name) = known.get(file.key.as_str()) else { continue };
            file.file = name.to_string();
            if let Some(hash) = absent(name) {
                wanted.insert(name.to_string(), hash);
            }
        }
        fetched.extend(take_files(&older, &mut wanted, messages)?);
    }
    Ok(fetched)
}

/// Take the bytes of files out of a backup.
///
/// Inputs: the backup, the files that are wanted, by name, of which those found
/// are taken out, and the message files, where they go. Returns those that were
/// not there before, or the error of writing one; what cannot be read is passed
/// over.
fn take_files(
    backup: &Backup,
    wanted: &mut HashMap<String, ContentHash>,
    messages: &BlobStore,
) -> Result<Vec<ContentHash>, BackupError> {
    let mut taken = Vec::new();
    if !wanted.keys().any(|name| backup.files.contains_key(name)) {
        return Ok(taken);
    }
    let read = backup.for_each_file(&mut |name, bytes| {
        if let Some(hash) = wanted.remove(name) {
            if messages.replace(&hash, &bytes)? {
                taken.push(hash);
            }
        }
        Ok(())
    });
    match read {
        Ok(()) => {}
        // A file could not be written, such as on a full disk.
        Err(BackupError::Store(error)) => return Err(error.into()),
        Err(
            error @ (BackupError::NotABackup
            | BackupError::TooNew { .. }
            | BackupError::Damaged(_)
            | BackupError::TooLarge
            | BackupError::NothingToBackUp
            | BackupError::NotDamaged),
        ) => tracing::warn!(%error, "a backup could not be read to its end"),
    }
    Ok(taken)
}

/// The addresses of the accounts of the data, in one spelling
/// ([`rimu_model::mailbox_key`]).
fn addresses(data: &LocalData) -> BTreeSet<String> {
    data.accounts.iter().map(|account| rimu_model::mailbox_key(&account.email)).collect()
}

/// Leave in a backup only what the damaged database may have held and did
/// not give up. The rest was read whole, and what the backup has beyond it
/// was deleted by the user since. Drafts, unsent messages, rules and templates
/// are settled before (`recovery_drafts.rs`, `recovery_outbox.rs`,
/// `recovery_rules.rs`, `recovery_templates.rs`).
///
/// Inputs: the backup's data, the addresses of the accounts of which it is
/// known what was read ([`addresses`]) and the tables that could not be read
/// whole.
fn keep_incomplete(data: &mut LocalData, read: &BTreeSet<String>, incomplete: &BTreeSet<String>) {
    let missing = |list: &[super::raw_table::Table]| list.iter().any(|table| incomplete.contains(table.name));
    if !missing(&[tables::ACCOUNT]) {
        // An account the damaged database does not have was removed.
        data.accounts.retain(|account| read.contains(&rimu_model::mailbox_key(&account.email)));
    }
    let messages = incomplete.contains("message") || incomplete.contains("thread");
    for account in &mut data.accounts {
        if read.contains(&rimu_model::mailbox_key(&account.email)) {
            if !missing(&[tables::ACCOUNT_ADDRESS]) {
                account.aliases.clear();
            }
            if !messages && !missing(&[tables::SNOOZE, tables::WAITING_SNOOZE, tables::WAITING_SNOOZE_MESSAGE]) {
                account.snoozes.clear();
            }
            if !missing(&[tables::INVITE_ANSWER]) {
                account.invite_answers.clear();
            }
            // Empty ones are as the user left them.
            account.signature.clear();
            account.display_name.clear();
            account.label.clear();
        }
    }
    if !missing(&[tables::TEMPLATE, tables::TEMPLATE_FILE]) {
        data.templates.clear();
    }
    if !missing(&[tables::SAVED_SEARCH]) {
        data.saved_searches.clear();
    }
    if !missing(&[tables::BLOCKED_SENDER]) {
        data.blocked_senders.clear();
    }
    if !missing(&[tables::REMOTE_SENDER]) {
        data.trusted_senders.clear();
    }
    if !missing(&[tables::UNSUBSCRIBE_REQUEST]) {
        data.unsubscribe_requests.clear();
    }
    if !missing(&[tables::SETTING]) {
        data.settings.clear();
    }
    if !missing(&[tables::PGP_KEY, tables::PGP_KEY_ID, tables::PGP_KEY_ADDRESS]) {
        data.pgp_keys.clear();
    }
}

/// List the message files on disk in the new database.
///
/// Inputs: the new store, the working directory with the copy, the message
/// files and the time. The old database says which file is which message;
/// only when it cannot (all of it) are the files themselves read. Returns
/// how many are listed.
fn keep_message_files(store: &Store, work: &Path, messages: &BlobStore, now: i64) -> Result<usize, BackupError> {
    let copy = open_copy(work).map(|(conn, _)| conn);
    let listed = store.write(|tx| {
        let mut complete = false;
        if let Some(copy) = &copy {
            for order in ["ASC", "DESC"] {
                let sql = format!(
                    "SELECT content_hash, account_id, message_id, size FROM message NOT INDEXED ORDER BY id {order}"
                );
                let Ok(mut stmt) = copy.prepare(&sql) else { break };
                let Ok(mut rows) = stmt.query([]) else { break };
                let mut files = std::iter::from_fn(|| match rows.next() {
                    Ok(Some(row)) => Some(kept_from_row(row)),
                    Ok(None) => {
                        complete = true;
                        None
                    }
                    Err(_) => None,
                })
                .flatten();
                list_kept_files(tx, &mut files, now)?;
                if complete {
                    break;
                }
            }
        }
        Ok(complete)
    })?;
    if !listed {
        let known: std::collections::HashSet<Vec<u8>> = store.read(|conn| {
            let mut stmt = conn.prepare("SELECT content_hash FROM kept_file")?;
            let rows = stmt.query_map([], |row| row.get(0))?;
            Ok(rows.collect::<rusqlite::Result<_>>()?)
        })?;
        let hashes: Vec<ContentHash> =
            messages.stored_hashes()?.into_iter().filter(|hash| !known.contains(&hash.0[..])).collect();
        for batch in hashes.chunks(500) {
            let mut files = batch.iter().filter_map(|hash| {
                let raw = messages.get(hash).ok()?;
                let message_id = header_message_id(&raw);
                Some(KeptFile { hash: *hash, account: None, message_id, size: raw.len() as u64 })
            });
            store.write(|tx| list_kept_files(tx, &mut files, now))?;
        }
    }
    let count: i64 =
        store.read(|conn| Ok(conn.query_row("SELECT count(*) FROM kept_file", [], |row| row.get(0))?))?;
    Ok(count as usize)
}

/// A message of the old database as a kept file.
///
/// Input: a row of `content_hash, account_id, message_id, size`. Returns
/// `None` for a row that makes no sense.
fn kept_from_row(row: &rusqlite::Row<'_>) -> Option<KeptFile> {
    let hash = ContentHash::from_slice(&row.get::<_, Vec<u8>>(0).ok()?).ok()?;
    let message_id: String = row.get(2).ok()?;
    // A message without an id of its own was given one the server does not know.
    let message_id = if message_id.ends_with("@synthetic") { String::new() } else { message_id };
    let size = u64::try_from(row.get::<_, i64>(3).ok()?).ok()?;
    Some(KeptFile { hash, account: Some(AccountId(row.get(1).ok()?)), message_id, size })
}

/// Step 4: move the damaged files away and the new database in.
///
/// Inputs: the places, the working directory and the plan. Every step can be
/// repeated: a file that was moved already is passed over.
fn switch(places: &RecoveryPlaces, work: &Path, plan: &Plan) -> Result<(), BackupError> {
    let original = places.store.join(DB_NAME);
    if !work.join(MOVED).exists() {
        crate::private_dir::create_private_dir(&places.damaged)?;
        let folder = places.damaged.join(&plan.folder);
        crate::private_dir::create_private_dir(&folder)?;
        if [tables::TEMPLATE, tables::TEMPLATE_FILE].iter().any(|table| plan.incomplete.contains(table.name)) {
            // A template that could not be read has files no row names now,
            // which the store deletes in time.
            copy_files(&places.store.join(TEMPLATE_FILES_DIR), &folder.join(TEMPLATE_FILES_DIR))?;
        }
        // The database last, as when it is renamed: its log belongs to it.
        let database = ["-wal", "-shm", ""].map(|suffix| with_suffix(&original, suffix));
        for from in database.into_iter().chain([places.store.join(crate::damage::DAMAGE_SEEN)]) {
            let Some(name) = from.file_name() else { continue };
            match std::fs::rename(&from, folder.join(name)) {
                Ok(()) => {}
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                Err(e) => return Err(BackupError::io(&from, e)),
            }
        }
        sync_dir(&folder.join(DB_NAME));
        sync_dir(&original);
        let moved = work.join(MOVED);
        write_private(&moved, |_| Ok(()), |_| Ok(()), |e| BackupError::io(&moved, e))?;
    }
    for derived in &places.derived {
        match std::fs::remove_dir_all(derived) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(BackupError::io(derived, e)),
        }
    }
    let new = work.join(NEW);
    std::fs::rename(&new, &original).map_err(|e| BackupError::io(&new, e))?;
    sync_dir(&original);
    remove_dir(work);
    Ok(())
}

/// Copy the files of a directory, not those of directories in it.
///
/// Inputs: the directory, which may be missing, and where the copies go.
fn copy_files(from: &Path, to: &Path) -> Result<(), BackupError> {
    let entries = match std::fs::read_dir(from) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(e) => return Err(BackupError::io(from, e)),
    };
    crate::private_dir::create_private_dir(to)?;
    for entry in entries.flatten().filter(|entry| entry.path().is_file()) {
        std::fs::copy(entry.path(), to.join(entry.file_name())).map_err(|e| BackupError::io(&entry.path(), e))?;
    }
    Ok(())
}

/// Delete the working directory. What cannot be deleted is logged; it is
/// tried again when the store is opened.
fn remove_dir(work: &Path) {
    if let Err(error) = std::fs::remove_dir_all(work) {
        tracing::warn!(%error, "could not delete the working files of a recovery");
    }
}

/// A name for the directory of the damaged files that is not taken.
fn free_folder(damaged: &Path, now: i64) -> String {
    let base = timestamp(now);
    let taken = |name: &String| damaged.join(name).exists();
    let numbered = (2..).map(|number| format!("{base}-{number}"));
    std::iter::once(base.clone()).chain(numbered).find(|name| !taken(name)).unwrap_or(base)
}

/// A path with something added to its name, as SQLite names its files.
fn with_suffix(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_os_string();
    name.push(suffix);
    PathBuf::from(name)
}

#[cfg(test)]
#[path = "recovery_tests.rs"]
pub(super) mod tests;
