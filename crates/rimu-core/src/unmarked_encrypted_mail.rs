//! Looking at stored mail to tell what may be shown of it.
//!
//! Earlier versions marked a message as encrypted after they had stored it.
//! When the mark could not be written, or the program ended in between, the
//! message stayed unmarked, and turning "Search encrypted mail" off passed it
//! over. New mail is stored together with its mark; each message stored
//! before that is looked at once here. Until it was, turning the search off
//! treats it as encrypted (`Store::set_setting_against_encrypted_text`), and
//! while the search is off its subject, preview and files are withheld when
//! they may be from inside (`Store::withheld_messages`).
//!
//! What a file says counts only when it is the file of its message: one that
//! is missing, damaged or holds something else (`Store::message_file`) leaves
//! the message unknown. It is looked at again at the next start, and as soon
//! as sync has downloaded it anew.

use std::time::Duration;

use rimu_model::DocId;
use rimu_store::{InboxMessage, MessageFile};

use crate::encrypted_mail::is_encrypted;
use crate::error::Result;
use crate::Core;

/// Messages looked at per step of the look at all stored mail.
const STEP_MESSAGES: usize = 500;

/// How many of the newest withheld messages are looked at before the core is
/// open, so that the lists show them as before from the start.
const LOOKED_AT_BEFORE_OPEN: usize = 500;

/// What a look at stored mail did.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct EncryptionLook {
    /// How many messages turned out to be encrypted.
    pub found: usize,
    /// How many could not be read. They stay as they were, for the next start.
    pub unreadable: usize,
}

impl Core {
    /// Look at every stored message of which it is not known what may be shown.
    ///
    /// Input: the pause between two steps, so that reading mail and syncing go
    /// first when this runs in the background. The newest mail comes first. An
    /// encrypted message is marked, listed as the search choice of the moment
    /// allows, and indexed again; any other is shown from then on. Waits for
    /// a look under way on another thread, which leaves it only what that
    /// could not read. Returns what was found, or the first error of the
    /// store; what was looked at by then stays so.
    pub fn look_through_stored_mail(&self, pause: Duration) -> Result<EncryptionLook> {
        let _pass = self.looking.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let mut all = EncryptionLook::default();
        for ids in self.store().messages_to_look_at()?.chunks(STEP_MESSAGES) {
            let look = self.look_at(ids)?;
            all.found += look.found;
            all.unreadable += look.unreadable;
            if look.found > 0 {
                self.index_pending(look.found)?;
            }
            std::thread::sleep(pause);
        }
        Ok(all)
    }

    /// Look at the newest withheld messages while the core is opened.
    ///
    /// One query when nothing is withheld, as in a store whose user never
    /// turned the search of encrypted mail on. Returns the first error of the
    /// store.
    pub(crate) fn look_at_newest_withheld(&self) -> Result<()> {
        let newest = self.store().withheld_messages(LOOKED_AT_BEFORE_OPEN)?;
        self.look_at(&newest).map(|_| ())
    }

    /// Look at a message that was downloaded again, when it was not known
    /// what may be shown of it: its file is good now.
    ///
    /// Input: the message. One that is known is left as it is, at the cost of
    /// one query. Returns the first error of the store.
    pub(crate) fn look_again(&self, id: DocId) -> Result<()> {
        if self.store().is_to_be_looked_at(id)? {
            self.look_at(&[id])?;
        }
        Ok(())
    }

    /// Read Inbox rows for the rules, after a look at those whose subject and
    /// files are unknown.
    ///
    /// Input: how to read them. A rule must not take a withheld subject for an
    /// empty one: what can be read is known afterwards. Returns the rows,
    /// of which only messages whose file is bad are unknown still.
    pub(crate) fn inbox_rows(
        &self,
        read: impl Fn() -> rimu_store::Result<Vec<InboxMessage>>,
    ) -> rimu_store::Result<Vec<InboxMessage>> {
        let rows = read()?;
        let unknown: Vec<DocId> = rows.iter().filter(|row| row.is_unknown).map(|row| row.doc_id).collect();
        if unknown.is_empty() {
            return Ok(rows);
        }
        if let Err(error) = self.look_at(&unknown) {
            tracing::warn!(%error, "could not look at messages for the rules");
        }
        read()
    }

    /// Read some messages and store of each whether it is encrypted and how
    /// it is listed.
    ///
    /// Input: the messages. What the system's search has of one that cannot be
    /// read is taken out of it while the message is withheld. Returns what was
    /// found, or the first error of the store.
    fn look_at(&self, ids: &[DocId]) -> Result<EncryptionLook> {
        let mut found = 0;
        let (mut plain, mut unreadable) = (Vec::with_capacity(ids.len()), Vec::new());
        for &id in ids {
            match self.store().message_file(id) {
                Ok(MessageFile::Read(raw)) if is_encrypted(&raw) => {
                    self.mark_found(id, &raw)?;
                    found += 1;
                }
                Ok(MessageFile::Read(_)) => plain.push(id),
                Ok(MessageFile::Purged) => {}
                Ok(MessageFile::Unreadable) | Err(_) => unreadable.push(id),
            }
        }
        self.store().found_not_encrypted(&plain)?;
        self.store().withdraw_withheld_from_system_search(&unreadable)?;
        Ok(EncryptionLook { found, unreadable: unreadable.len() })
    }

    /// Mark a stored message as encrypted and bring its row and the indexes
    /// in line with that.
    ///
    /// Inputs: the message and its raw bytes. Indexing is held off meanwhile,
    /// as in [`Core::relist_encrypted_mail`]: a change of the search choice or
    /// the keys has its own pass after this. Returns an error when the store
    /// cannot be written.
    pub(crate) fn mark_found(&self, id: DocId, raw: &[u8]) -> Result<()> {
        let _gate = self.index_gate.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let Some((parsed, source)) = self.listed_from(raw, &rimu_mime::no_extract) else { return Ok(()) };
        self.store().relist_message(id, &parsed, source)?;
        self.remove_replaced_text();
        Ok(())
    }
}
