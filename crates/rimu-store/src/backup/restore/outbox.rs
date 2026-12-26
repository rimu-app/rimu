//! Putting messages into the outbox, held.

use rusqlite::{params, OptionalExtension};

use super::super::data::OutboxData;
use super::super::omissions::LostFile;
use super::super::snapshot::tables;
use super::{message_file, Restore};
use crate::error::Result;
use crate::kept_files::header_message_id;
use crate::outbox::{OutboxState, MAY_HAVE_BEEN_DELIVERED};
use crate::types::AccountId;

impl Restore<'_> {
    /// Put a message into the outbox, held.
    ///
    /// It gets the state of a message that failed after it may have been
    /// delivered: no pass sends it, and the user can look, send, edit or
    /// discard it. Without its file there is nothing to put back: it is
    /// noted as lost, unless the store has it.
    pub(super) fn outbox_message(&mut self, account: AccountId, source: &OutboxData) -> Result<()> {
        let Some(hash) = message_file(&source.file).filter(|_| self.files.contains(&source.file)) else {
            if self.has_message_file(account, &source.file)? {
                self.report.already_there.outbox += 1;
            } else {
                let (queued_at, file) = (source.queued_at, source.file.clone());
                self.lose(&source.file, LostFile::OutgoingMessage { account, queued_at, file });
                for file in source.files.iter().filter_map(|file| file.file.as_ref()) {
                    if !self.files.contains(file) {
                        self.miss(file);
                    }
                }
            }
            return Ok(());
        };
        // A copy in the mailbox, most often in Sent, says that it went out.
        let message_id = header_message_id(&self.store.blobs.get(&hash)?);
        let there: bool = self.tx.query_row(
            "SELECT EXISTS (SELECT 1 FROM outbox WHERE account_id = ?1 AND content_hash = ?2)
                 OR EXISTS (SELECT 1 FROM message WHERE account_id = ?1
                            AND (content_hash = ?2 OR (message_id = ?3 AND ?3 <> '')))",
            params![account.0, &hash.0[..], message_id],
            |row| row.get(0),
        )?;
        if there {
            self.report.already_there.outbox += 1;
            if self.incomplete.contains(tables::OUTBOX_FILE.name) {
                let sql = "SELECT id FROM outbox WHERE account_id = ?1 AND content_hash = ?2 ORDER BY id LIMIT 1";
                let held: Option<i64> =
                    self.tx.query_row(sql, params![account.0, &hash.0[..]], |row| row.get(0)).optional()?;
                if let Some(message) = held {
                    self.outbox_files(message, source)?;
                }
            }
            return Ok(());
        }
        let key = self.permanent_key(&source.key);
        self.tx.execute(
            "INSERT INTO outbox (account_id, content_hash, mail_from, rcpt_to, subject, state, not_before, attempts,
                                 last_error, queued_at, thread_anchor, preview, scheduled, date_on_send, sign,
                                 signed_as, footer, delivery_doubt, key)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, 0, ?13, ?14, ?15, ?16, 1, ?17)",
            params![
                account.0,
                &hash.0[..],
                source.mail_from,
                source.rcpt_to.join("\n"),
                source.subject,
                OutboxState::Failed.as_str(),
                self.now,
                source.attempts.clamp(0, i64::from(u32::MAX)),
                held_because(&source.state),
                source.queued_at,
                source.thread_anchor,
                source.preview,
                source.date_on_send,
                source.sign,
                source.signed_as,
                source.footer,
                key
            ],
        )?;
        self.report.added.outbox += 1;
        self.outbox_files(self.tx.last_insert_rowid(), source)
    }

    /// Give a message its files as the user attached them.
    ///
    /// Inputs: its row id and the message in the backup. Those it has stay.
    /// Of a picture whose original is not there it has the smaller copy only.
    fn outbox_files(&mut self, message: i64, source: &OutboxData) -> Result<()> {
        for (ord, file) in source.files.iter().enumerate() {
            let hash = file.file.as_ref().filter(|name| self.files.contains(*name)).and_then(|name| message_file(name));
            if let (Some(name), None) = (&file.file, &hash) {
                self.miss(name);
                continue;
            }
            self.tx.execute(
                "INSERT OR IGNORE INTO outbox_file (outbox_id, ord, inline_cid, place, filename, mime,
                                                    reduce_file_size, content_hash)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
                params![
                    message,
                    ord as i64,
                    file.inline_cid,
                    file.place,
                    file.filename,
                    file.mime,
                    file.reduce_file_size,
                    hash.as_ref().map(|hash| &hash.0[..])
                ],
            )?;
        }
        Ok(())
    }

    /// Whether the outbox or the mail of an account has a raw message.
    ///
    /// Inputs: the account and the message's hash (hex). Returns false also
    /// for a text that is no hash.
    fn has_message_file(&self, account: AccountId, file: &str) -> Result<bool> {
        let Some(hash) = message_file(file) else { return Ok(false) };
        Ok(self.tx.query_row(
            "SELECT EXISTS (SELECT 1 FROM outbox WHERE account_id = ?1 AND content_hash = ?2)
                 OR EXISTS (SELECT 1 FROM message WHERE account_id = ?1 AND content_hash = ?2)",
            params![account.0, &hash.0[..]],
            |row| row.get(0),
        )?)
    }
}

/// Why a restored message is held.
///
/// Input: the state it was in, as stored. Returns the text shown with it. It
/// starts with [`MAY_HAVE_BEEN_DELIVERED`] whatever the state was: a queued
/// message may have been sent after the backup was made.
fn held_because(state: &str) -> String {
    match OutboxState::parse(state) {
        Ok(OutboxState::Sent) => {
            format!("{MAY_HAVE_BEEN_DELIVERED} It was restored from a backup, and the server had accepted it.")
        }
        // Also a word this build does not know: held like the rest.
        Ok(OutboxState::Queued | OutboxState::Sending | OutboxState::Failed) | Err(_) => {
            format!("{MAY_HAVE_BEEN_DELIVERED} It was restored from a backup.")
        }
    }
}
