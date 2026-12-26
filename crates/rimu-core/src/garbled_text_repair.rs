//! Stored mail whose text was read in the wrong charset.
//!
//! Mail in the charsets of Chinese, Japanese and Korean was once read as
//! UTF-8: its row, the keyword index, the vectors and the system's search
//! hold garbled text. New mail is read right (`rimu_mime::parse_message`).
//! The store lists the older messages that may be meant; this module reads
//! them again from disk, a few at a time, and corrects what is stored. The
//! list only gets shorter, so a pass that was cut short goes on where it
//! stopped, and a finished one costs one query.
//!
//! The list also holds the mail that was stored with a `winmail.dat` before
//! the files inside one were listed (migration 0056). It is put right the
//! same way: read again, compared, corrected and indexed again. So is the
//! mail whose preview was stored with HTML tags left in its plain text
//! (migration 0086).

use rimu_mime::no_extract;
use rimu_model::{DocId, ParsedMessage};
use rimu_store::{MessageFile, TextSource};

use crate::encrypted_mail::is_encrypted;
use crate::error::Result;
use crate::Core;

/// What one step of the repair did.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct GarbledTextStep {
    /// Messages looked at and taken off the list; zero when the list is
    /// empty and the work is done.
    pub checked: usize,
    /// Messages of those whose row said something else and was corrected.
    pub corrected: usize,
}

impl Core {
    /// Read a few of the messages again whose stored text may be garbled
    /// or that are listed with a `winmail.dat`, and correct those whose row
    /// says something else than the message.
    ///
    /// Input: the most messages to look at in this call. Made to be called
    /// again and again from a background thread until nothing is left. A
    /// corrected message's row, its people's names in the address book and the
    /// lists of what waits for the indexes change in one short transaction,
    /// from which on no search uses its old text; then it leaves the keyword
    /// index and the vectors, or does so at the next indexing when they
    /// cannot be written (see `stale_index`). The caller
    /// then runs [`Core::index_pending`]. Flags, dates and threads stay. A
    /// message that cannot be read is logged and not tried again. Returns
    /// what was done, or the first error of the store or an index.
    pub fn repair_garbled_text_step(&self, max_messages: usize) -> Result<GarbledTextStep> {
        // A batch being indexed would mark a message read with its old text.
        let _gate = self.index_gate.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        let ids = self.store.garbled_messages(max_messages)?;
        let mut wrong: Vec<(DocId, ParsedMessage, TextSource)> = Vec::new();
        let mut fine: Vec<DocId> = Vec::new();
        for &id in &ids {
            match self.reread(id) {
                Some((parsed, source)) if self.store.text_differs(id, &parsed)? => wrong.push((id, parsed, source)),
                Some(_) | None => fine.push(id),
            }
        }
        self.store.forget_garbled(&fine)?;
        let mut corrected = 0;
        for (id, parsed, source) in &wrong {
            if self.store.repair_garbled(*id, parsed, *source)? {
                corrected += 1;
            }
        }
        if let Err(error) = self.remove_stale_entries() {
            tracing::warn!(%error, "the old text of corrected messages is still in a search index");
        }
        Ok(GarbledTextStep { checked: ids.len(), corrected })
    }

    /// A stored message as it is listed now, for comparing with its row.
    ///
    /// Input: the message. An encrypted one is listed by its outer header
    /// and the fixed preview while "Search encrypted mail" is off; while it
    /// is on, its row depends on keys that may not be loaded yet, so it is
    /// left to [`Core::relist_encrypted_mail`]. Returns it with where its text
    /// is from, or `None` for such a
    /// message, for one that was purged, and for one whose file cannot be
    /// read (which is logged) or is not a message.
    fn reread(&self, id: DocId) -> Option<(ParsedMessage, TextSource)> {
        let raw = match self.store.message_file(id) {
            Ok(MessageFile::Read(raw)) => raw,
            Ok(MessageFile::Purged | MessageFile::Unreadable) => return None,
            Err(error) => {
                tracing::warn!(%error, id, "could not read a message to correct its text");
                return None;
            }
        };
        if is_encrypted(&raw) && self.search_encrypted_mail() {
            return None;
        }
        self.listed_from(&raw, &no_extract)
    }
}
