//! Snoozing conversations: out of the Inbox until a time, then back on top.
//!
//! The rows live in the store (`rimu_store`'s `snooze.rs`); this adds the
//! rule that only Inbox mail is snoozed. Everything that takes a time takes
//! `now` from the caller, so it can be tested without a clock. See "Snooze"
//! in `docs/architecture.md`.

use rimu_store::{Conversation, ThreadId};

use crate::error::{CoreError, Result};
use crate::Core;

impl Core {
    /// Snooze a conversation until a time: it leaves every Inbox list and
    /// count until then, and stays wherever else it is listed.
    ///
    /// Inputs: the thread and the time it comes back, Unix seconds (a time
    /// already past brings it back at the next [`Core::return_due_snoozes`]).
    /// A conversation snoozed before gets the new time. Returns
    /// [`CoreError::NotInInbox`] when none of its messages is in an Inbox.
    pub fn snooze_thread(&self, thread: ThreadId, until: i64) -> Result<()> {
        if self.store().snooze_thread(thread, until)? {
            Ok(())
        } else {
            Err(CoreError::NotInInbox)
        }
    }

    /// End a snooze now, at the user's request: the conversation is back in
    /// the Inbox in its usual place, without the returned marker.
    ///
    /// Input: the thread. Returns the time it was snoozed until, to snooze
    /// it again for undo, or `None` when it was not snoozed.
    pub fn unsnooze_thread(&self, thread: ThreadId) -> Result<Option<i64>> {
        Ok(self.store().unsnooze_thread(thread)?)
    }

    /// Bring back the snoozed conversations whose time has come: they are
    /// listed at the top of the Inbox with the returned marker.
    ///
    /// Input: the current time, Unix seconds; at launch this also brings
    /// back everything that fell due while the app was closed. Returns one
    /// row per conversation that came back (its newest Inbox message and
    /// that copy's mailbox), for a notification.
    pub fn return_due_snoozes(&self, now: i64) -> Result<Vec<Conversation>> {
        Ok(self.store().return_due_snoozes(now)?)
    }

    /// The earliest time a snoozed conversation comes back.
    ///
    /// Returns it as Unix seconds, or `None` when nothing is snoozed.
    pub fn next_snooze_due(&self) -> Result<Option<i64>> {
        Ok(self.store().next_snooze_due()?)
    }

    /// Take the returned marker off a conversation the user opened.
    ///
    /// Input: the thread. A conversation without the marker (still
    /// snoozed, or ordinary) is left as it is. Returns whether a marker was
    /// removed.
    pub fn clear_returned(&self, thread: ThreadId) -> Result<bool> {
        Ok(self.store().clear_returned(thread)?)
    }
}
