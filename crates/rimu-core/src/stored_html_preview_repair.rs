//! Stored list previews that show HTML tags.
//!
//! Some senders put a whole HTML document in the plain-text part of a
//! message. New mail of that kind is listed without the tags
//! (`rimu_mime::parse_message`); this module puts the rows stored before
//! that right, once, from the bytes already on disk.

use rimu_mime::no_extract;
use rimu_model::DocId;
use rimu_store::MessageFile;

use crate::encrypted_mail::is_encrypted;
use crate::error::Result;
use crate::Core;

/// The setting that records that the repair ran over this store.
const REPAIR_SETTING: &str = "stored-html-preview-repair";

/// The value of [`REPAIR_SETTING`] once the repair ran.
const REPAIR_DONE: &str = "1";

impl Core {
    /// Put right, once per store, the list previews that start like an
    /// HTML document.
    ///
    /// Called when the core is opened. When the store's
    /// [`REPAIR_SETTING`] says the pass has run, nothing else is read.
    /// Otherwise the messages the store finds by their preview are read
    /// from disk (nothing is downloaded) and listed as ingest lists them
    /// now ([`Core::repair_html_preview`]). One that cannot be read or
    /// written is logged and passed over, and not tried again: only its
    /// preview is wrong. Returns how many previews were changed, or the
    /// first error of finding the messages or of reading or writing the
    /// setting.
    pub(crate) fn repair_html_previews(&self) -> Result<usize> {
        if self.store.setting(REPAIR_SETTING)?.as_deref() == Some(REPAIR_DONE) {
            return Ok(0);
        }
        let mut repaired = 0;
        for id in self.store.messages_with_html_previews()? {
            match self.repair_html_preview(id) {
                Ok(true) => repaired += 1,
                Ok(false) => {}
                Err(error) => tracing::warn!(%error, id, "could not read a message to list it without HTML tags"),
            }
        }
        self.store.set_setting(REPAIR_SETTING, REPAIR_DONE)?;
        if repaired > 0 {
            tracing::info!(repaired, "stored previews with HTML tags put right");
        }
        Ok(repaired)
    }

    /// Replace one message's list preview with the one it gets now.
    ///
    /// Input: the id of a stored message. A changed one is queued for the
    /// keyword index and the system's search again
    /// (`Store::replace_preview`). An encrypted message is left alone: no
    /// key is loaded yet when the core opens, so it would be listed as
    /// unreadable; [`Core::relist_encrypted_mail`], which the app runs once
    /// it has handed over the keys, corrects its row. Returns whether the
    /// preview was changed, false also for a message whose file is missing or
    /// damaged, or an error when the row cannot be read or written.
    fn repair_html_preview(&self, id: DocId) -> Result<bool> {
        let MessageFile::Read(raw) = self.store.message_file(id)? else { return Ok(false) };
        if is_encrypted(&raw) {
            return Ok(false);
        }
        let Some(parsed) = self.listed(&raw, &no_extract) else { return Ok(false) };
        Ok(self.store.replace_preview(id, &parsed.preview)?)
    }
}
