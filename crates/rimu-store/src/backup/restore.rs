//! Putting a backup into a store: merging, never overwriting.
//!
//! What the store has wins over what the backup has; the backup only adds.
//! Putting the same backup in twice adds nothing the second time. All rows
//! are written in one transaction, so a failure leaves the store as it was.
//! Two entries of one backup are two, however equal they are.
//!
//! Two kinds of backup come here ([`Origin`]). One of Rimu's own, put into
//! the new database of a recovery, is taken as it is: account ids stay (the
//! app's settings name accounts by them) and so do servers. One the user
//! chose may come from anyone: an account it adds gets no server, because
//! the password in the Keychain would go to whatever host the file names;
//! the servers are returned for the user to confirm.
//!
//! Nothing put into the outbox is ever sent by itself: it is held as a
//! message whose delivery is unknown, for it may have gone out after the
//! backup was made.

use std::collections::{BTreeSet, HashSet};

use rusqlite::{params, Transaction};

use super::data::*;
use super::error::BackupError;
use super::format::{Backup, HighestIds};
use super::omissions::{LostFile, LostFiles, OmittedFiles};
use super::summary::Counts;
use super::{hex, validate};
use crate::blobs::ContentHash;
use crate::db::Store;
use crate::error::{Result, StoreError};
use crate::imap_security::ImapSecurity;
use crate::types::AccountId;
use crate::waiting::{self, SnoozeTied};

mod accounts;
mod drafts;
mod outbox;
mod rules;
mod templates;

/// How far above the backup's highest ids a new database starts: more than
/// were given out between the backup and the damage. The app remembers ids,
/// and one that named another thing would be worse than a gap.
pub(super) const ID_MARGIN: HighestIds = HighestIds { account: 100, mailbox: 10_000, message: 100_000 };

/// Where a backup comes from, which decides how far it is trusted.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Origin {
    /// Rimu wrote it for itself; it goes into the new database of a recovery.
    Own,
    /// A file the user chose.
    ChosenFile,
}

/// An account an import added, which has no server yet.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AccountToSignIn {
    /// Its row id.
    pub id: AccountId,
    /// Its address.
    pub email: String,
    /// The IMAP server the file names, host and port. For the user to see
    /// and confirm before a password goes there.
    pub imap: Option<(String, u16)>,
    /// How the file says the connection to that server is encrypted.
    pub imap_security: ImapSecurity,
    /// The SMTP server the file names, likewise.
    pub smtp: Option<(String, u16)>,
}

/// What putting a backup in did.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RestoreReport {
    /// What was added.
    pub added: Counts,
    /// What was there already and left alone.
    pub already_there: Counts,
    /// Items the file holds that cannot be used (damaged, or of a kind this
    /// version does not know).
    pub unusable: usize,
    /// How many files are not in the backup, each counted once; the drafts
    /// and templates they belong to were added without them, and the messages
    /// of the outbox they are were not added.
    pub missing_files: usize,
    /// What was lost with them: more than files, where several things had
    /// the same one.
    pub lost: LostFiles,
    /// How many files the backup was made without, and why (as the backup
    /// says; see [`OmittedFiles`]).
    pub omitted: OmittedFiles,
    /// Rules added switched off, because the account has another rule of the
    /// same name.
    pub rules_switched_off: usize,
    /// Rules added whose folder the account does not have; they do not run
    /// until the user picks one.
    pub rules_without_folder: usize,
    /// Snoozed conversations that wait for their mail to be downloaded.
    pub snoozes_waiting: usize,
    /// Accounts to sign in to.
    pub accounts_to_sign_in: Vec<AccountToSignIn>,
}

/// One restore under way.
struct Restore<'a> {
    /// The store.
    store: &'a Store,
    /// The transaction everything is written in.
    tx: &'a Transaction<'a>,
    /// How far the backup is trusted.
    origin: Origin,
    /// The current time, Unix seconds.
    now: i64,
    /// The message files that are on disk, by hash (hex).
    files: &'a HashSet<String>,
    /// The tables of a damaged database whose rows are being completed.
    incomplete: &'a BTreeSet<String>,
    /// The files found missing so far, by hash (hex).
    missing: HashSet<String>,
    /// The permanent keys of the drafts and unsent messages that are in the
    /// store by now.
    keys: HashSet<String>,
    /// Those that were in the store before.
    keys_before: HashSet<String>,
    /// The rows that stand for a draft of the backup by now, found or made. A
    /// row stands for one only: two in one backup are never one.
    taken_drafts: HashSet<i64>,
    /// As [`Restore::taken_drafts`], for the messages in the outbox.
    taken_messages: HashSet<i64>,
    /// What was done so far.
    report: RestoreReport,
}

impl Store {
    /// Put a backup into the store.
    ///
    /// Inputs: the backup, where it comes from and the current time, Unix
    /// seconds. OpenPGP keys of a chosen file are left to the caller, which
    /// can parse them ([`Backup::data`]). Returns what was added, or an
    /// error with nothing changed.
    pub fn restore_backup(
        &self,
        backup: &Backup,
        origin: Origin,
        now: i64,
    ) -> std::result::Result<RestoreReport, BackupError> {
        self.restore(backup, origin, &BTreeSet::new(), now)
    }

    /// Fill what a damaged database did not give up from Rimu's own backup.
    ///
    /// Inputs: the backup, the tables that could not be read whole and the
    /// current time, Unix seconds. As [`Store::restore_backup`], and rules
    /// that were salvaged switched off for a part that might be missing are on
    /// again where the backup shows that they are whole.
    pub(super) fn complete_from_backup(
        &self,
        backup: &Backup,
        incomplete: &BTreeSet<String>,
        now: i64,
    ) -> std::result::Result<RestoreReport, BackupError> {
        self.restore(backup, Origin::Own, incomplete, now)
    }

    /// Start the mailbox and message ids of a new database above those the
    /// old one gave out.
    ///
    /// Input: the highest ids the old one is known to have given out. Comes
    /// before anything is put back: the folders get new ids.
    pub(super) fn raise_mail_ids(&self, ids: HighestIds) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE mailbox_id_floor SET id = max(id, ?1) WHERE one = 1",
                [ids.mailbox.saturating_add(ID_MARGIN.mailbox)],
            )?;
            tx.execute(
                "INSERT INTO message_id_floor (one, id) VALUES (1, ?1)
                 ON CONFLICT (one) DO UPDATE SET id = max(id, excluded.id)",
                [ids.message.saturating_add(ID_MARGIN.message)],
            )?;
            Ok(())
        })
    }

    /// Start the ids of accounts added later above those the old database
    /// gave out.
    ///
    /// Input: as [`Store::raise_mail_ids`]. Comes after everything is put
    /// back: an account keeps its id only while that is above the floor.
    pub(super) fn raise_account_ids(&self, ids: HighestIds) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "UPDATE account_id_floor SET id = max(id, ?1) WHERE one = 1",
                [ids.account.saturating_add(ID_MARGIN.account)],
            )?;
            Ok(())
        })
    }

    /// Put a backup in. Inputs and return value: see the two callers.
    fn restore(
        &self,
        backup: &Backup,
        origin: Origin,
        incomplete: &BTreeSet<String>,
        now: i64,
    ) -> std::result::Result<RestoreReport, BackupError> {
        let mut data = backup.data.clone();
        let unusable = validate::clean(&mut data)?;
        let mut put: Vec<ContentHash> = Vec::new();
        let result = self.write_backup(|tx| {
            // Under the write lock, so no cleanup takes a file before its row.
            let mut files = HashSet::new();
            backup.for_each_file(&mut |name, bytes| {
                let hash = ContentHash::of(&bytes);
                if !self.blobs.holds(&hash) && self.blobs.replace(&hash, &bytes)? {
                    put.push(hash);
                }
                files.insert(name.to_string());
                Ok(())
            })?;
            if origin == Origin::Own {
                // A file too large for the backup may still be on this Mac.
                for name in data.file_hashes().into_iter().filter(|name| !backup.files.contains_key(*name)) {
                    if message_file(name).is_some_and(|hash| self.blobs.holds(&hash)) {
                        files.insert(name.to_string());
                    }
                }
            }
            let report = RestoreReport { unusable, omitted: backup.omitted, ..RestoreReport::default() };
            let keys = permanent_keys(tx)?;
            let mut restore = Restore {
                store: self,
                tx,
                origin,
                now,
                files: &files,
                incomplete,
                missing: HashSet::new(),
                keys_before: keys.clone(),
                keys,
                taken_drafts: HashSet::new(),
                taken_messages: HashSet::new(),
                report,
            };
            restore.run(&data)?;
            Ok(restore.report)
        });
        // The files of templates and of what was there already. One that was
        // on the disk before may be a message's that waits for its sync.
        for hash in &put {
            self.discard_blob_if_unused(hash);
        }
        result
    }

    /// [`Store::write`] for a closure that fails with a [`BackupError`].
    fn write_backup<T>(
        &self,
        f: impl FnOnce(&Transaction<'_>) -> std::result::Result<T, BackupError>,
    ) -> std::result::Result<T, BackupError> {
        let mut failure = None;
        let result = self.write(|tx| {
            f(tx).map_err(|error| match error {
                BackupError::Store(error) => error,
                other @ (BackupError::NotABackup
                | BackupError::TooNew { .. }
                | BackupError::Damaged(_)
                | BackupError::TooLarge
                | BackupError::NothingToBackUp
                | BackupError::NotDamaged) => {
                    failure = Some(other);
                    StoreError::NotFound("backup")
                }
            })
        });
        result.map_err(|error| failure.unwrap_or(BackupError::Store(error)))
    }
}

/// The permanent keys of the drafts and unsent messages of a store.
fn permanent_keys(tx: &Transaction<'_>) -> Result<HashSet<String>> {
    let sql = "SELECT key FROM draft UNION ALL SELECT key FROM left_draft UNION ALL SELECT key FROM outbox";
    let mut stmt = tx.prepare(sql)?;
    let keys = stmt.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
    Ok(keys)
}

/// The content hash a backup's file name stands for.
pub(super) fn message_file(name: &str) -> Option<ContentHash> {
    ContentHash::from_slice(&hex::decode(name)?).ok()
}

impl Restore<'_> {
    /// Add everything the data has and the store does not.
    ///
    /// Input: the cleaned data.
    fn run(&mut self, data: &LocalData) -> std::result::Result<(), BackupError> {
        let had_accounts: bool =
            self.tx.query_row("SELECT EXISTS (SELECT 1 FROM account)", [], |row| row.get(0)).map_err(StoreError::from)?;
        self.lists(data)?;
        if !had_accounts {
            // In a store in use, a setting that is not there is a choice too.
            self.settings(&data.settings)?;
        }
        self.templates(&data.templates)?;
        let mut accounts: Vec<&AccountData> = data.accounts.iter().collect();
        // The trigger on `account` takes ids in ascending order only.
        accounts.sort_by_key(|account| account.id);
        for account in accounts {
            self.account(account)?;
        }
        for draft in &data.left_drafts {
            self.left_draft(draft)?;
        }
        match self.origin {
            Origin::Own => {
                self.own_pgp_keys(&data.pgp_keys)?;
            }
            Origin::ChosenFile => {}
        }
        Ok(())
    }

    /// Add the global lists of senders and the saved searches.
    fn lists(&mut self, data: &LocalData) -> Result<()> {
        let tx = self.tx;
        let add = |table: &str, senders: &[SenderData], added: &mut usize, there: &mut usize| -> Result<()> {
            let mut insert =
                tx.prepare(&format!("INSERT OR IGNORE INTO {table} (email, added_at) VALUES (?1, ?2)"))?;
            for sender in senders {
                count(insert.execute(params![sender.email, sender.added_at])? > 0, added, there);
            }
            Ok(())
        };
        let (added, there) = (&mut self.report.added, &mut self.report.already_there);
        add("blocked_sender", &data.blocked_senders, &mut added.blocked_senders, &mut there.blocked_senders)?;
        add("remote_sender", &data.trusted_senders, &mut added.trusted_senders, &mut there.trusted_senders)?;
        add(
            "unsubscribe_request",
            &data.unsubscribe_requests,
            &mut added.unsubscribe_requests,
            &mut there.unsubscribe_requests,
        )?;
        for search in &data.saved_searches {
            let inserted = tx.execute(
                "INSERT INTO saved_search (name, query, sort, position)
                 SELECT ?1, ?2, ?3, (SELECT coalesce(max(position), 0) + 1 FROM saved_search)
                 WHERE NOT EXISTS (SELECT 1 FROM saved_search WHERE query = ?2 AND sort = ?3)",
                params![search.name, search.query, search.sort],
            )?;
            count(inserted > 0, &mut added.saved_searches, &mut there.saved_searches);
        }
        Ok(())
    }

    /// Add the user's settings, in a store that has no account yet.
    fn settings(&mut self, settings: &[SettingData]) -> Result<()> {
        for setting in settings {
            let inserted = self.tx.execute(
                "INSERT OR IGNORE INTO setting (name, value) VALUES (?1, ?2)",
                params![setting.name, setting.value],
            )?;
            count(inserted > 0, &mut self.report.added.settings, &mut self.report.already_there.settings);
        }
        Ok(())
    }

    /// Snooze the conversations again: at once where the mail is stored,
    /// else when it arrives.
    fn snoozes(&mut self, account: AccountId, snoozes: &[SnoozeData]) -> Result<()> {
        for snooze in snoozes {
            let over = snooze.until <= self.now || snooze.returned_at.is_some();
            if over && self.origin == Origin::ChosenFile {
                // It came back to the Inbox long ago where it was made.
                self.report.already_there.snoozes += 1;
                continue;
            }
            match waiting::snooze_messages(self.tx, account, &snooze.messages, snooze.until, snooze.returned_at)? {
                SnoozeTied::Snoozed => self.report.added.snoozes += 1,
                SnoozeTied::Waits => {
                    self.report.added.snoozes += 1;
                    self.report.snoozes_waiting += 1;
                }
                SnoozeTied::AlreadySnoozed | SnoozeTied::AlreadyWaits => self.report.already_there.snoozes += 1,
            }
        }
        Ok(())
    }

    /// Add answers to invitations; of two for one event the later stays.
    fn invite_answers(&mut self, account: AccountId, answers: &[InviteAnswerData]) -> Result<()> {
        for answer in answers {
            let written = self.tx.execute(
                "INSERT INTO invite_answer (account_id, uid, recurrence_id, sequence, answer, answered_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                 ON CONFLICT (account_id, uid, recurrence_id) DO UPDATE
                 SET sequence = excluded.sequence, answer = excluded.answer, answered_at = excluded.answered_at
                 WHERE excluded.answered_at > invite_answer.answered_at",
                params![
                    account.0,
                    answer.uid,
                    answer.recurrence_id,
                    answer.sequence,
                    answer.answer,
                    answer.answered_at
                ],
            )?;
            count(written > 0, &mut self.report.added.invite_answers, &mut self.report.already_there.invite_answers);
        }
        Ok(())
    }

    /// Add OpenPGP keys of Rimu's own backup as they were stored.
    fn own_pgp_keys(&mut self, keys: &[PgpKeyData]) -> Result<()> {
        let source = crate::signing_keys::PgpKeySource::File.as_str();
        for key in keys {
            let (Some(bytes), Some(first)) = (hex::decode(&key.key), key.emails.first()) else { continue };
            let inserted = self.tx.execute(
                "INSERT OR IGNORE INTO pgp_key (fingerprint, email, key, source, first_seen)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![key.fingerprint, first, bytes, source, key.first_seen],
            )?;
            for id in &key.key_ids {
                self.tx.execute(
                    "INSERT OR IGNORE INTO pgp_key_id (key_id, fingerprint) VALUES (?1, ?2)",
                    params![id, key.fingerprint],
                )?;
            }
            for email in &key.emails {
                self.tx.execute(
                    "INSERT OR IGNORE INTO pgp_key_address (fingerprint, email, source, first_seen)
                     VALUES (?1, ?2, ?3, ?4)",
                    params![key.fingerprint, email, source, key.first_seen],
                )?;
            }
            count(inserted > 0, &mut self.report.added.pgp_keys, &mut self.report.already_there.pgp_keys);
        }
        Ok(())
    }
}

impl Restore<'_> {
    /// Note a file that is neither in the backup nor, for Rimu's own, on
    /// this Mac. Inputs: its hash (hex) and what was lost with it.
    fn lose(&mut self, file: &str, lost: LostFile) {
        self.miss(file);
        self.report.lost.add(lost);
    }

    /// The permanent key a draft or an unsent message is put back with.
    ///
    /// Input: the key in the backup. A row from Rimu's own backup keeps it,
    /// unless another has it. Returns nothing for any other: it gets a new one.
    fn permanent_key<'k>(&mut self, key: &'k str) -> &'k str {
        match self.origin {
            Origin::Own if self.keys.insert(key.to_string()) => key,
            Origin::Own | Origin::ChosenFile => "",
        }
    }

    /// Note a file as [`Restore::lose`] does, without which nothing is
    /// lost that has to be told. Input: its hash (hex).
    fn miss(&mut self, file: &str) {
        self.missing.insert(file.to_string());
        self.report.missing_files = self.missing.len();
    }
}

/// Count an item as added or as there already.
fn count(is_added: bool, added: &mut usize, there: &mut usize) {
    *(if is_added { added } else { there }) += 1;
}

#[cfg(test)]
#[path = "restore_tests.rs"]
mod tests;
