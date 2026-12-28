//! Counting the people of stored mail in the address book.
//!
//! New mail is counted as it is stored. What this counts was stored before
//! messages were counted one by one, came from an address that the user sends
//! from only now, or was a draft when it was stored.

use rimu_mime::{no_extract, parse_message};
use rimu_model::{DocId, ParsedMessage};
use rimu_store::{AccountId, MessageFile};

use crate::error::Result;
use crate::stored_sender_repair::{holds_the_header, HEAD_BYTES};
use crate::Core;

impl Core {
    /// Count the people of a few stored messages that are not counted yet.
    ///
    /// Inputs: the message to go on after (0 to begin) and the most to look at.
    /// Made to be called again and again from a background thread with what it
    /// returned. A message that cannot be read is logged and passed over; the
    /// next time counting begins it is tried again. Returns the last message
    /// looked at, `None` when there was none left, or the first error of the store.
    pub fn count_people_step(&self, after: DocId, max_messages: usize) -> Result<Option<DocId>> {
        let ids = self.store.uncounted_messages(after, max_messages)?;
        self.count_people(&ids)?;
        Ok(ids.last().copied())
    }

    /// Count the people of an account's stored messages that are not counted yet.
    ///
    /// Input: the account. Returns the first error of the store.
    pub fn count_people_of(&self, account: AccountId) -> Result<()> {
        let mut after = 0;
        loop {
            let ids = self.store.uncounted_messages_of(account, after, 200)?;
            let Some(&last) = ids.last() else { return Ok(()) };
            self.count_people(&ids)?;
            after = last;
        }
    }

    /// Count the people of some stored messages, for example of one that sync
    /// knew as a draft only.
    ///
    /// Input: the messages. One that is counted, is a draft or cannot be read
    /// is passed over. Returns the first error of the store.
    pub fn count_people(&self, ids: &[DocId]) -> Result<()> {
        let waiting = self.store.waiting_to_be_counted(ids)?;
        let read: Vec<(DocId, ParsedMessage)> =
            waiting.iter().filter_map(|&id| self.header_of(id).map(|parsed| (id, parsed))).collect();
        Ok(self.store.count_message_people(&read)?)
    }

    /// The header of a stored message, parsed.
    ///
    /// Input: the message. Mostly only the start of its file is read. Returns
    /// `None` for one that is gone, cannot be read or is not a message.
    fn header_of(&self, id: DocId) -> Option<ParsedMessage> {
        match self.store.raw_message_head(id, HEAD_BYTES) {
            Ok(head) if holds_the_header(&head, HEAD_BYTES) => return parse_message(&head, &no_extract),
            Ok(_) => {}
            Err(error) => {
                tracing::warn!(%error, id, "could not read a message to count its people");
                return None;
            }
        }
        match self.store.message_file(id) {
            Ok(MessageFile::Read(raw)) => parse_message(&raw, &no_extract),
            Ok(MessageFile::Purged | MessageFile::Unreadable) => None,
            Err(error) => {
                tracing::warn!(%error, id, "could not read a message to count its people");
                None
            }
        }
    }
}
