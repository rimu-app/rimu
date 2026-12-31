//! Putting messages into the outbox, held.

use rusqlite::params;

use super::super::data::OutboxData;
use super::super::omissions::LostFile;
use super::{message_file, Origin, Restore};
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
        let hash = message_file(&source.file).filter(|_| self.files.contains(&source.file));
        let message_id = match &hash {
            Some(hash) => header_message_id(&self.store.blobs.get(hash)?),
            None => String::new(),
        };
        if self.has_outgoing(account, source)? || self.has_mail(account, &source.file, &message_id)? {
            self.report.already_there.outbox += 1;
            return Ok(());
        }
        let Some(hash) = hash else {
            let (queued_at, file) = (source.queued_at, source.file.clone());
            self.lose(&source.file, LostFile::OutgoingMessage { account, queued_at, file });
            for file in source.files.iter().filter_map(|file| file.file.as_ref()) {
                if !self.files.contains(file) {
                    self.miss(file);
                }
            }
            return Ok(());
        };
        let key = self.permanent_key(&source.key);
        self.tx.execute(
            "INSERT INTO outbox (account_id, content_hash, mail_from, rcpt_to, subject, state, not_before, attempts,
                                 last_error, queued_at, thread_anchor, preview, scheduled, date_on_send, sign,
                                 signed_as, footer, delivery_doubt, key, encrypt)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, 0, ?13, ?14, ?15, ?16, 1, ?17, ?18)",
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
                key,
                source.encrypt
            ],
        )?;
        self.report.added.outbox += 1;
        let message = self.tx.last_insert_rowid();
        self.taken_messages.insert(message);
        self.outbox_files(message, source)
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

    /// Whether the outbox has a message of the backup, which it then stands for.
    ///
    /// Inputs: the account and the message. In a recovery only the permanent
    /// key says so; for a chosen file the raw message and its envelope do.
    fn has_outgoing(&mut self, account: AccountId, source: &OutboxData) -> Result<bool> {
        match self.origin {
            Origin::Own => return Ok(!source.key.is_empty() && self.keys_before.contains(&source.key)),
            Origin::ChosenFile => {}
        }
        let hash = message_file(&source.file).map(|hash| hash.0.to_vec());
        let sql =
            "SELECT id FROM outbox WHERE account_id = ?1 AND content_hash = ?2 AND mail_from = ?3 AND rcpt_to = ?4
                   ORDER BY id";
        let equal = self.ids(sql, params![account.0, hash, source.mail_from, source.rcpt_to.join("\n")])?;
        let found = equal.into_iter().find(|message| !self.taken_messages.contains(message));
        Ok(found.is_some_and(|message| self.taken_messages.insert(message)))
    }

    /// Whether the mail of an account has a message, most often in Sent: then
    /// it went out.
    ///
    /// Inputs: the account, the hash of the raw message (hex) and its
    /// `Message-ID`, which may be empty.
    fn has_mail(&self, account: AccountId, file: &str, message_id: &str) -> Result<bool> {
        let hash = message_file(file).map(|hash| hash.0.to_vec());
        let sql = "SELECT id FROM message
                   WHERE account_id = ?1 AND (content_hash = ?2 OR (message_id = ?3 AND ?3 <> '')) LIMIT 1";
        Ok(!self.ids(sql, params![account.0, hash, message_id])?.is_empty())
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
