//! Finding encrypted mail that is stored without its mark.
//!
//! Earlier versions marked a message as encrypted after they had stored it.
//! When the mark could not be written, or the program ended in between, the
//! message stayed unmarked, and turning "Search encrypted mail" off passed it
//! over. New mail is stored together with its mark; each message stored
//! before that is looked at once here. Until it was, turning the search off
//! treats it as encrypted (`Store::set_setting_against_encrypted_text`).
//!
//! What a file says counts only when it is the file of its message: one that
//! is missing, damaged or holds something else (`Store::message_file`) leaves
//! the message unknown. It is looked at again at the next start, and as soon
//! as sync has downloaded it anew.

use rimu_model::DocId;
use rimu_store::MessageFile;

use crate::encrypted_mail::is_encrypted;
use crate::error::Result;
use crate::Core;

/// What one step of the look at stored mail did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EncryptionLook {
    /// The last message of the step, to go on after.
    pub last: DocId,
    /// How many messages turned out to be encrypted and are marked now.
    pub found: usize,
    /// How many could not be read. They stay unknown, for the next start.
    pub unreadable: usize,
}

impl Core {
    /// Look at some stored messages to tell whether they are encrypted.
    ///
    /// Inputs: the message to go on after (0 at first) and the most messages
    /// to look at. An encrypted one is marked, listed as the search choice of
    /// the moment allows, and leaves the search indexes until they have it as
    /// it may be found now. Returns what the step did, `None` when no message
    /// is left after the given one, or the first error of the store.
    pub fn look_for_encrypted_mail(&self, after: DocId, limit: usize) -> Result<Option<EncryptionLook>> {
        let ids = self.store().encryption_unknown(after, limit)?;
        let Some(last) = ids.last().copied() else { return Ok(None) };
        let (found, unreadable) = self.tell_whether_encrypted(&ids)?;
        Ok(Some(EncryptionLook { last, found, unreadable }))
    }

    /// Look at a message that was downloaded again, when nobody could tell
    /// yet whether it is encrypted: its file is good now.
    ///
    /// Input: the message. One that is known is left as it is, at the cost of
    /// one query. Returns the first error of the store.
    pub(crate) fn look_again(&self, id: DocId) -> Result<()> {
        if self.store().is_encryption_known(id)? {
            return Ok(());
        }
        self.tell_whether_encrypted(&[id]).map(|_| ())
    }

    /// Read some messages and store of each whether it is encrypted.
    ///
    /// Input: the messages. Returns how many are, and how many could not be
    /// read and stay unknown, or the first error of the store.
    fn tell_whether_encrypted(&self, ids: &[DocId]) -> Result<(usize, usize)> {
        let (mut found, mut unreadable) = (0, 0);
        let mut plain = Vec::with_capacity(ids.len());
        for &id in ids {
            match self.store().message_file(id) {
                Ok(MessageFile::Read(raw)) if is_encrypted(&raw) => {
                    self.mark_found(id, &raw)?;
                    found += 1;
                }
                Ok(MessageFile::Read(_)) => plain.push(id),
                Ok(MessageFile::Purged) => {}
                Ok(MessageFile::Unreadable) | Err(_) => unreadable += 1,
            }
        }
        self.store().found_not_encrypted(&plain)?;
        Ok((found, unreadable))
    }

    /// Mark a stored message as encrypted and bring its row and the indexes
    /// in line with that.
    ///
    /// Inputs: the message and its raw bytes. Indexing is held off meanwhile,
    /// as in [`Core::relist_encrypted_mail`]: a change of the search choice or
    /// the keys has its own pass after this. Returns an error when the store
    /// cannot be written.
    fn mark_found(&self, id: DocId, raw: &[u8]) -> Result<()> {
        let _gate = self.index_gate.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some(parsed) = self.listed(raw, &rimu_mime::no_extract) else { return Ok(()) };
        self.store().found_encrypted(id, &parsed)?;
        self.remove_replaced_text();
        Ok(())
    }
}
