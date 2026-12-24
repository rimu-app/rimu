//! User actions on many messages at once: mark all as read. Each is one
//! batch, applied locally at once, sent in large commands and undone as one
//! (see `rimu_store`'s `batches.rs`).

use std::time::Duration;

use rimu_store::{BatchId, BatchStatus, BatchUndo, QueuedBatch, Scope};

use crate::actions::unix_now;
use crate::error::Result;
use crate::Core;

impl Core {
    /// Mark every unread message of a list read.
    ///
    /// Inputs: what the list is made of (a mailbox, several, or a smart
    /// mailbox) and how long the change stays undoable before it is sent.
    /// Covers the messages in the list now, not mail that arrives later.
    /// Returns the batch for [`Core::undo_batch`] and what it covers.
    pub fn mark_all_read(&self, scope: Scope<'_>, undo_window: Duration) -> Result<QueuedBatch> {
        Ok(self.store().enqueue_mark_all_read(scope, unix_now(), undo_window.as_secs() as i64)?)
    }

    /// Undo a batch as far as that is still possible.
    ///
    /// Input: the batch. See [`rimu_store::Store::undo_batch`]. Returns how
    /// many copies are back and for how many it was too late.
    pub fn undo_batch(&self, batch: BatchId) -> Result<BatchUndo> {
        Ok(self.store().undo_batch(batch, unix_now())?)
    }

    /// How far a batch has come on the server.
    ///
    /// Input: the batch. Returns its counts and last error, or `None` once
    /// it is forgotten.
    pub fn batch_status(&self, batch: BatchId) -> Result<Option<BatchStatus>> {
        Ok(self.store().batch_status(batch)?)
    }
}
