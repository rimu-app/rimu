//! Search entries of messages the store no longer has.
//!
//! A message is deleted from the store first and from the search indexes
//! after that. When the second step fails (a full disk, a file that cannot
//! be written) the deletion itself has happened and cannot be taken back, so
//! its entries are left over. That is noted here, also for the next start,
//! and the next [`Core::index_pending`] deletes them. A core opened without
//! an embedder does not reach the vectors: what it deletes leaves a note for
//! them, which stays until a core that has the vector store looked at it.

use std::collections::HashSet;
use std::sync::PoisonError;

use rimu_model::DocId;
use rimu_store::Store;

use crate::error::{CoreError, Result};
use crate::Core;

/// The setting that says which indexes hold entries of deleted messages.
const LEFTOVERS_SETTING: &str = "index-leftovers";

/// Which indexes may hold entries of deleted messages; a later one includes
/// the ones before it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum Leftovers {
    /// None.
    Nowhere,
    /// The vector store.
    Vectors,
    /// The keyword index and the vector store.
    Everywhere,
}

impl Leftovers {
    /// The text the setting has for this.
    fn as_setting(self) -> &'static str {
        match self {
            Self::Nowhere => "0",
            Self::Vectors => "vectors",
            Self::Everywhere => "1",
        }
    }

    /// Read the setting.
    ///
    /// Input: its text, if it was ever stored. Returns what it says; text no
    /// version writes means looking everywhere, which costs only time.
    fn from_setting(text: Option<&str>) -> Self {
        match text {
            None | Some("0") => Self::Nowhere,
            Some("vectors") => Self::Vectors,
            // "1", and deliberately whatever else is there.
            Some(_) => Self::Everywhere,
        }
    }
}

/// What an earlier run noted.
///
/// Input: the store. Returns the noted state, or the store's error.
pub(crate) fn noted(store: &Store) -> Result<Leftovers> {
    Ok(Leftovers::from_setting(store.setting(LEFTOVERS_SETTING)?.as_deref()))
}

impl Core {
    /// Note that indexes hold entries of messages the store deleted.
    ///
    /// Input: which ones, in addition to what is noted already. When the
    /// note cannot be stored it still holds until the core closes; the
    /// failure is logged.
    pub(crate) fn note_index_leftovers(&self, found: Leftovers) {
        let mut noted = self.index_leftovers.lock().unwrap_or_else(PoisonError::into_inner);
        if found <= *noted {
            return;
        }
        *noted = found;
        if let Err(error) = self.store.set_setting(LEFTOVERS_SETTING, found.as_setting()) {
            tracing::warn!(%error, "could not note that deleted messages are still in the search index");
        }
    }

    /// Delete what is left over in the indexes this core has, if anything is
    /// noted for them.
    ///
    /// Compares the ids in the indexes with those in the store, so it needs
    /// neither the deleted messages nor their account. Without an embedder
    /// the note for the vectors stays. A failure is logged and the note kept
    /// for the next call: it must not stop new mail from being indexed.
    pub(crate) fn clear_index_leftovers(&self) {
        let remaining = if self.semantic.is_some() { Leftovers::Nowhere } else { Leftovers::Vectors };
        let before = {
            let mut noted = self.index_leftovers.lock().unwrap_or_else(PoisonError::into_inner);
            if *noted <= remaining {
                return;
            }
            // What is noted from here on is not covered by this look.
            std::mem::replace(&mut *noted, Leftovers::Nowhere)
        };
        let cleared = self.leftover_ids().and_then(|ids| {
            self.delete_indexed(&ids)?;
            // Vectors removed before, but not written then, are in no list of ids any more.
            self.flush_vectors()?;
            Ok(ids.len())
        });
        let left = match &cleared {
            Ok(_) => remaining,
            Err(_) => before,
        };
        let mut noted = self.index_leftovers.lock().unwrap_or_else(PoisonError::into_inner);
        *noted = left.max(*noted);
        let stored = self.store.set_setting(LEFTOVERS_SETTING, noted.as_setting()).map_err(CoreError::from);
        match cleared.and_then(|count| stored.map(|()| count)) {
            Ok(count) => tracing::info!(count, "deleted messages removed from the search index"),
            Err(error) => {
                // A note that is only in the store is one look too many at the next start.
                tracing::warn!(%error, "could not finish removing deleted messages from the search index");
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

#[cfg(test)]
mod tests {
    use super::*;

    /// Every state is read back as it was stored, an old or unknown note means everywhere.
    #[test]
    fn a_note_is_read_as_it_was_stored() {
        for state in [Leftovers::Nowhere, Leftovers::Vectors, Leftovers::Everywhere] {
            assert_eq!(Leftovers::from_setting(Some(state.as_setting())), state);
        }
        assert_eq!(Leftovers::from_setting(None), Leftovers::Nowhere);
        assert_eq!(Leftovers::from_setting(Some("?")), Leftovers::Everywhere);
    }
}
