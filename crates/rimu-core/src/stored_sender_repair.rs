//! Mail whose stored sender is not the sender its own header names.
//!
//! For a short time (store schema 40) mail wrapped in its S/MIME signature
//! was listed with the header fields found inside the signature, so the
//! row of such a message, its address book entry and its index document
//! could name a sender and a subject the message's header does not, while
//! the signature was checked against the header. New mail is read right
//! (`rimu_mime::with_body_entity`); this module puts the rows stored
//! before that right, once, from the bytes already on disk, and lets no
//! signature mark stand beside a stored sender that still disagrees.
//!
//! A message the pass could not check (its file could not be read just
//! then) is remembered in a setting and tried again at later starts: at
//! most [`MAX_REMEMBERED`] messages, each at [`MAX_RETRIES`] starts. A
//! start with nothing remembered reads two settings and no message.

use rimu_mime::{is_opaque_signed, no_extract};
use rimu_model::DocId;

use crate::error::Result;
use crate::file_messages::is_file_id;
use crate::Core;

/// The setting that records that the repair ran over this store.
const REPAIR_SETTING: &str = "stored-sender-repair";

/// The value of [`REPAIR_SETTING`] once the repair ran.
const REPAIR_DONE: &str = "1";

/// The setting that lists the messages whose check failed and is tried
/// again at the next start: `id:failed retries` entries separated by
/// commas, empty or absent when there is nothing to try.
const RETRY_SETTING: &str = "stored-sender-repair-retry";

/// The most messages remembered for another try. A pass that fails for
/// more (a store whose files are all out of reach) keeps the first ones,
/// by id, and logs how many it left out, so a start never has more than
/// this many files to look at.
const MAX_REMEMBERED: usize = 500;

/// At how many starts after the pass a remembered message is tried again
/// before it is given up; a file that is still unreadable then is taken
/// for lost, not for busy.
const MAX_RETRIES: u32 = 5;

/// How much of each message the pass reads to see how it is signed: the
/// header of nearly every message is shorter.
pub(crate) const HEAD_BYTES: usize = 64 * 1024;

/// Whether bytes cut from the start of a message hold its whole header.
///
/// Inputs: the bytes and the limit they were read with. Returns true when
/// the message ended before the limit or the empty line that ends a
/// header block is among the bytes.
pub(crate) fn holds_the_header(head: &[u8], limit: usize) -> bool {
    head.len() < limit || head.windows(2).any(|pair| pair == b"\n\n") || head.windows(3).any(|three| three == b"\n\r\n")
}

/// A message whose check failed and is to be tried again.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Remembered {
    /// The stored message.
    id: DocId,
    /// How many starts after the pass have tried it and failed.
    failed_retries: u32,
}

/// What became of one remembered message at a start.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Retried {
    /// Its row was wrong and is right now.
    Repaired,
    /// Its row needed nothing.
    Fine,
    /// The store no longer has the message.
    Gone,
    /// It still cannot be checked.
    Failed,
}

/// Read the value of [`RETRY_SETTING`].
///
/// Input: the setting's text. Entries that are not `id:count` are passed
/// over, a message named twice is kept once, and no more than
/// [`MAX_REMEMBERED`] entries are taken, so a damaged or hand-made value
/// cannot make a start slow. Returns the entries in the order written.
fn remembered_from(value: &str) -> Vec<Remembered> {
    let mut entries: Vec<Remembered> = Vec::new();
    for entry in value.split(',') {
        if entries.len() == MAX_REMEMBERED {
            break;
        }
        let Some((id, count)) = entry.split_once(':') else { continue };
        let (Ok(id), Ok(failed_retries)) = (id.trim().parse::<DocId>(), count.trim().parse::<u32>()) else { continue };
        if !entries.iter().any(|known| known.id == id) {
            entries.push(Remembered { id, failed_retries });
        }
    }
    entries
}

/// Write remembered messages as the value of [`RETRY_SETTING`].
///
/// Input: the entries. Returns `id:count` entries joined by commas, the
/// empty text for none; [`remembered_from`] reads it back.
fn remembered_text(entries: &[Remembered]) -> String {
    let entries: Vec<String> = entries.iter().map(|entry| format!("{}:{}", entry.id, entry.failed_retries)).collect();
    entries.join(",")
}

impl Core {
    /// Put right, once per store, the rows of mail wrapped in its S/MIME
    /// signature that were stored with a sender or subject from inside
    /// the signature, and try again the messages an earlier start could
    /// not check.
    ///
    /// Called when the core is opened. When the store's
    /// [`REPAIR_SETTING`] says the pass has run, only the messages
    /// remembered in [`RETRY_SETTING`] are looked at
    /// ([`Core::retry_stored_senders`]); with none remembered that is two
    /// settings read and nothing else. Otherwise the start of every
    /// stored message is read from disk (nothing is downloaded); one that
    /// is opaque-signed is parsed the way it is listed now and its row is
    /// compared with that ([`Core::repair_stored_sender`]). A message
    /// that cannot be read or repaired is logged, passed over and
    /// remembered for the next starts (the first [`MAX_REMEMBERED`] of
    /// them), so one bad file never keeps the store from opening or makes
    /// the whole pass run at every start; its signature mark stays hidden
    /// while its row disagrees ([`Core::listed_sender_is`]). Returns how
    /// many rows were changed, or the first error of listing the messages
    /// or of reading or writing a setting.
    pub(crate) fn repair_stored_senders(&self) -> Result<usize> {
        if self.store.setting(REPAIR_SETTING)?.as_deref() == Some(REPAIR_DONE) {
            return self.retry_stored_senders();
        }
        let mut repaired = 0;
        let mut failed: Vec<Remembered> = Vec::new();
        let mut left_out = 0usize;
        for id in self.store.all_message_ids()? {
            match self.repair_stored_sender(id) {
                Ok(true) => repaired += 1,
                Ok(false) => {}
                Err(error) => {
                    tracing::warn!(%error, id, "could not check a stored message's sender");
                    if failed.len() < MAX_REMEMBERED {
                        failed.push(Remembered { id, failed_retries: 0 });
                    } else {
                        left_out += 1;
                    }
                }
            }
        }
        if left_out > 0 {
            tracing::warn!(left_out, kept = failed.len(), "too many unchecked messages to try them all again");
        }
        // The list first: a start cut short between the two writes runs
        // the pass again instead of forgetting the list.
        if !failed.is_empty() || self.store.setting(RETRY_SETTING)?.is_some_and(|old| !old.is_empty()) {
            self.store.set_setting(RETRY_SETTING, &remembered_text(&failed))?;
        }
        self.store.set_setting(REPAIR_SETTING, REPAIR_DONE)?;
        if repaired > 0 {
            tracing::info!(repaired, "stored senders of signed mail put right");
        }
        Ok(repaired)
    }

    /// Try again the messages whose sender an earlier start could not
    /// check.
    ///
    /// Reads [`RETRY_SETTING`]; when it is absent or empty nothing else
    /// is done. Otherwise each remembered message (at most
    /// [`MAX_REMEMBERED`]) is checked as the pass checks it, and no other
    /// message is looked at. One that is repaired, needs nothing or is no
    /// longer in the store is forgotten; one that fails again is kept
    /// with one more failed retry, and forgotten after [`MAX_RETRIES`] of
    /// them, with a log line. The setting is written once, with what is
    /// left. Returns how many rows were changed, or the error of reading
    /// or writing the setting.
    fn retry_stored_senders(&self) -> Result<usize> {
        let Some(value) = self.store.setting(RETRY_SETTING)? else { return Ok(0) };
        if value.is_empty() {
            return Ok(0);
        }
        let mut repaired = 0;
        let mut left: Vec<Remembered> = Vec::new();
        for entry in remembered_from(&value) {
            match self.retry_stored_sender(entry.id) {
                Retried::Repaired => repaired += 1,
                Retried::Fine | Retried::Gone => {}
                Retried::Failed => {
                    let failed_retries = entry.failed_retries.saturating_add(1);
                    if failed_retries >= MAX_RETRIES {
                        tracing::warn!(id = entry.id, "gave up checking a stored message's sender");
                    } else {
                        left.push(Remembered { id: entry.id, failed_retries });
                    }
                }
            }
        }
        self.store.set_setting(RETRY_SETTING, &remembered_text(&left))?;
        if repaired > 0 {
            tracing::info!(repaired, "stored senders of signed mail put right at a later start");
        }
        Ok(repaired)
    }

    /// Check one remembered message again.
    ///
    /// Input: the id an earlier start could not check. Returns what
    /// became of it: repaired or fine as [`Core::repair_stored_sender`]
    /// says, gone when the check fails and the store has no row for the
    /// id any more, failed (and logged) when it fails for a message that
    /// is still stored or when the row itself cannot be looked up.
    fn retry_stored_sender(&self, id: DocId) -> Retried {
        match self.repair_stored_sender(id) {
            Ok(true) => Retried::Repaired,
            Ok(false) => Retried::Fine,
            Err(error) => match self.store.summaries(&[id]) {
                Ok(rows) if rows.is_empty() => Retried::Gone,
                Ok(_) | Err(_) => {
                    tracing::warn!(%error, id, "still could not check a stored message's sender");
                    Retried::Failed
                }
            },
        }
    }

    /// Bring one stored message's row in line with its own header, when it
    /// is mail wrapped in its S/MIME signature.
    ///
    /// Input: the id of a stored message. Only the start of its file is
    /// read unless the message is opaque-signed (or its header is longer
    /// than [`HEAD_BYTES`]). An opaque-signed message is parsed as ingest
    /// parses it now and the store replaces the sender and the subject of
    /// its row when they differ, queueing it for the keyword index again
    /// (see `Store::relist_sender`). Returns whether the row was changed;
    /// false for any other message and for one that does not parse; an
    /// error when the file or the row cannot be read or written.
    fn repair_stored_sender(&self, id: DocId) -> Result<bool> {
        let head = self.store.raw_message_head(id, HEAD_BYTES)?;
        if holds_the_header(&head, HEAD_BYTES) && !is_opaque_signed(&head) {
            return Ok(false);
        }
        let raw = self.store.raw_message(id)?;
        if !is_opaque_signed(&raw) {
            return Ok(false);
        }
        let Some(parsed) = self.listed(&raw, &no_extract) else { return Ok(false) };
        Ok(self.store.relist_sender(id, &parsed)?)
    }

    /// Whether the list row of a message names a given sender.
    ///
    /// Inputs: the id of a stored or file message, and the lower-cased
    /// address its own `From` field names. The reader shows the signature
    /// mark beside the sender of the list row, so a mark is only right
    /// when the two are the same address (compared without case and
    /// surrounding space). Returns true when they are, and for a message
    /// opened from a file, which has no row; false when the row names
    /// another address or none.
    pub(crate) fn listed_sender_is(&self, doc_id: DocId, from: &str) -> Result<bool> {
        if is_file_id(doc_id) {
            return Ok(true);
        }
        let listed = self.store.summaries(&[doc_id])?.into_iter().next().and_then(|summary| summary.from_email);
        Ok(listed.is_some_and(|email| email.trim().to_lowercase() == from))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_cut_header_is_told_from_a_whole_one() {
        assert!(holds_the_header(b"Subject: hi\r\n\r\nbody", 19));
        assert!(holds_the_header(b"Subject: hi\n\nbody", 17));
        assert!(holds_the_header(b"Subject: hi\r\n", 64));
        assert!(!holds_the_header(b"Subject: hi\r\nX-A", 16));
    }

    #[test]
    fn the_remembered_list_is_read_back_as_written() {
        let entries = vec![Remembered { id: 7, failed_retries: 0 }, Remembered { id: 3, failed_retries: 4 }];
        assert_eq!(remembered_text(&entries), "7:0,3:4");
        assert_eq!(remembered_from("7:0,3:4"), entries);
        assert_eq!(remembered_text(&[]), "");
        assert!(remembered_from("").is_empty());
    }

    #[test]
    fn a_damaged_list_is_read_as_far_as_it_makes_sense() {
        let read = remembered_from("junk,7:x,,-1:0, 7:2 ,7:4,9");
        assert_eq!(read, vec![Remembered { id: 7, failed_retries: 2 }]);
    }

    #[test]
    fn no_more_than_the_bound_is_read() {
        let long: Vec<String> = (1..=MAX_REMEMBERED + 200).map(|id| format!("{id}:0")).collect();
        let read = remembered_from(&long.join(","));
        assert_eq!(read.len(), MAX_REMEMBERED);
        assert_eq!(read.last().map(|entry| entry.id), Some(MAX_REMEMBERED as DocId));
    }
}
