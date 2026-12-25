//! Search entries of messages the store no longer has.
//!
//! A message is deleted from the store first and from the search indexes
//! after that. When the second step fails (a full disk, a file that cannot
//! be written) the deletion itself has happened and cannot be taken back, so
//! its entries are left over. That is noted here, also for the next start,
//! and the next [`Core::index_pending`] deletes them.

use std::collections::HashSet;
use std::sync::atomic::Ordering;
use std::sync::PoisonError;

use rimu_model::DocId;
use rimu_store::Store;

use crate::error::{CoreError, Result};
use crate::Core;

/// The setting that says that the indexes hold entries of deleted messages.
const LEFTOVERS_SETTING: &str = "index-leftovers";

/// Whether an earlier run noted entries that are left over.
///
/// Input: the store. Returns the noted state, or the store's error.
pub(crate) fn noted(store: &Store) -> Result<bool> {
    Ok(store.setting(LEFTOVERS_SETTING)?.as_deref() == Some("1"))
}

impl Core {
    /// Note that the indexes hold entries of messages the store deleted.
    ///
    /// When the note cannot be stored it still holds until the core closes;
    /// the failure is logged.
    pub(crate) fn note_index_leftovers(&self) {
        self.index_leftovers.store(true, Ordering::SeqCst);
        if let Err(error) = self.store.set_setting(LEFTOVERS_SETTING, "1") {
            tracing::warn!(%error, "could not note that deleted messages are still in the search index");
        }
    }

    /// Delete what is left over, if anything is noted.
    ///
    /// Compares the ids in the indexes with those in the store, so it needs
    /// neither the deleted messages nor their account. A failure is logged
    /// and the note kept for the next call: it must not stop new mail from
    /// being indexed.
    pub(crate) fn clear_index_leftovers(&self) {
        if !self.index_leftovers.swap(false, Ordering::SeqCst) {
            return;
        }
        let cleared = self.leftover_ids().and_then(|ids| {
            self.delete_indexed(&ids)?;
            self.store.set_setting(LEFTOVERS_SETTING, "0")?;
            Ok(ids.len())
        });
        match cleared {
            Ok(count) => tracing::info!(count, "deleted messages removed from the search index"),
            Err(error) => {
                tracing::warn!(%error, "could not remove deleted messages from the search index");
                self.index_leftovers.store(true, Ordering::SeqCst);
            }
        }
    }

    /// The ids in the keyword index or the vector store without a message.
    ///
    /// The indexes are read before the store: a message is stored before it
    /// is indexed, so none that is there is taken for a deleted one. Returns
    /// the ids, or the first error.
    fn leftover_ids(&self) -> Result<Vec<DocId>> {
        let mut indexed: HashSet<DocId> = self.index.doc_ids().map_err(CoreError::Search)?.into_iter().collect();
        if let Some(semantic) = &self.semantic {
            indexed.extend(semantic.vectors.lock().unwrap_or_else(PoisonError::into_inner).doc_ids());
        }
        for id in self.store.all_message_ids()? {
            indexed.remove(&id);
        }
        Ok(indexed.into_iter().collect())
    }
}
