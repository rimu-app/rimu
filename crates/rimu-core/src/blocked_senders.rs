//! Blocking senders: keeping the list. What blocking does to arriving mail
//! is in `rules::blocked`, which runs before the rules.

use rimu_store::BlockedSender;

use crate::actions::unix_now;
use crate::error::Result;
use crate::Core;

impl Core {
    /// Block a sender, or unblock it.
    ///
    /// Inputs: the sender's address (case and surrounding spaces do not
    /// matter; a display name is not part of it) and whether it should be
    /// blocked. Blocking records the current time and keeps an earlier
    /// block as it was; it does not move mail that is already stored, only
    /// new Inbox mail from the sender goes to Junk. Returns an error when
    /// the store fails.
    pub fn set_sender_blocked(&self, email: &str, blocked: bool) -> Result<()> {
        if blocked {
            self.store().block_sender(email, unix_now())?;
        } else {
            self.store().unblock_sender(email)?;
        }
        Ok(())
    }

    /// Put back a block that was removed (undo), with its original time.
    ///
    /// Inputs: the address and the `added_at` the [`BlockedSender`] had.
    /// When the sender is blocked again meanwhile, that block is kept.
    /// Returns an error when the store fails.
    pub fn restore_blocked_sender(&self, email: &str, added_at: i64) -> Result<()> {
        self.store().block_sender(email, added_at)?;
        Ok(())
    }

    /// Every blocked sender, ordered by address, each with when it was blocked.
    pub fn blocked_senders(&self) -> Result<Vec<BlockedSender>> {
        Ok(self.store().blocked_senders()?)
    }

    /// Whether a sender is blocked.
    ///
    /// Input: the sender's address (case does not matter). Returns the answer.
    pub fn is_sender_blocked(&self, email: &str) -> Result<bool> {
        Ok(self.store().is_blocked_sender(email)?)
    }
}
