//! Bringing the search indexes in line with messages that changed or went.
//!
//! The store notes a message whose text changed, or that was deleted, in the
//! transaction of that change (`rimu_store::StaleEntry`), so the note cannot
//! be lost when the program ends or an index cannot be written. From then on
//! no search uses what the indexes hold of the message ([`Core::search`]
//! passes over it), and the next [`Core::index_pending`] removes that: the
//! message is then indexed and embedded again from the text it may be found
//! by now. A core opened without an embedder does not reach the vectors:
//! their notes stay until one that has the vector store followed them.

use std::collections::HashSet;
use std::path::Path;
use std::sync::atomic::Ordering;
use std::sync::PoisonError;

use rimu_model::DocId;
use rimu_store::{IndexKind, StaleEntry};

use crate::error::{CoreError, Result};
use crate::Core;

/// The setting that says entries of messages deleted by an earlier version
/// may be left: "1" in any index, "vectors" in the vector store only, "0" in
/// none. Only migration 0071 asks for this look; what is deleted since is
/// noted one by one.
const LEFTOVERS_SETTING: &str = "index-leftovers";

/// Whether a data directory may hold vectors.
///
/// Input: the vector store's directory. Returns false only when it surely
/// has none: it does not exist, or it was read and is empty. One that cannot
/// be looked at now may be readable, vectors and all, at a later start.
pub(crate) fn has_vectors(dir: &Path) -> bool {
    match std::fs::read_dir(dir) {
        // An entry that cannot be read is an entry.
        Ok(mut files) => files.next().is_some(),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => false,
        Err(error) => {
            tracing::warn!(%error, "cannot tell whether there are vectors");
            true
        }
    }
}

impl Core {
    /// Remove from the indexes what they hold of messages that changed or
    /// were deleted.
    ///
    /// The caller holds `index_gate`. The messages that still exist are
    /// queued for the keyword index again. Returns the first error; what
    /// could not be removed stays noted, and no search uses it.
    pub(crate) fn remove_stale_entries(&self) -> Result<()> {
        self.follow(&self.store.stale_entries()?)
    }

    /// [`Core::remove_stale_entries`] for the deleted messages only, which
    /// needs no lock: what a batch being indexed adds of them meanwhile, it
    /// removes itself.
    pub(crate) fn remove_deleted_entries(&self) -> Result<()> {
        let mut entries = self.store.stale_entries()?;
        entries.retain(|entry| entry.deleted);
        self.follow(&entries)
    }

    /// Remove noted messages from the indexes and clear their notes.
    ///
    /// Input: the notes. The two indexes are independent: when one cannot be
    /// written the other still is. The keyword index is committed first:
    /// background embedding writes a vector only for a message in the
    /// committed index, under the vector store's lock, and never one it read
    /// before this call took that lock. Returns the first error.
    fn follow(&self, entries: &[StaleEntry]) -> Result<()> {
        if entries.is_empty() {
            return Ok(());
        }
        let in_index = |has: fn(&StaleEntry) -> bool| entries.iter().filter(|e| has(e)).copied().collect::<Vec<_>>();
        let words = in_index(|entry| entry.keywords);
        let words = self
            .delete_words(&words.iter().map(|entry| entry.doc).collect::<Vec<_>>())
            .and_then(|()| Ok(self.store.stale_removed(IndexKind::Keywords, &words)?));
        let vectors = in_index(|entry| entry.vectors);
        let vectors =
            self.delete_vectors(&vectors.iter().map(|entry| entry.doc).collect::<Vec<_>>()).and_then(|gone| {
                if gone {
                    self.store.stale_removed(IndexKind::Vectors, &vectors)?;
                }
                Ok(())
            });
        words.and(vectors)
    }

    /// Delete messages from the keyword index and commit that. Does nothing
    /// for an empty list. Returns the index's error.
    pub(crate) fn delete_words(&self, ids: &[DocId]) -> Result<()> {
        if ids.is_empty() {
            return Ok(());
        }
        for id in ids {
            self.index.delete(*id).map_err(CoreError::Search)?;
        }
        self.index.commit().map_err(CoreError::Search)
    }

    /// Delete messages from the vector store and write that to disk.
    ///
    /// Input: the ids. Returns whether they are gone from it: not when there
    /// may be vectors on disk and no embedder to open them with; or the store's
    /// error, after which they are gone in memory only.
    fn delete_vectors(&self, ids: &[DocId]) -> Result<bool> {
        let Some(semantic) = &self.semantic else {
            return Ok(!self.has_unopened_vectors);
        };
        let mut vectors = semantic.vectors.lock().unwrap_or_else(PoisonError::into_inner);
        semantic.changes.fetch_add(1, Ordering::SeqCst);
        for id in ids {
            vectors.remove(*id).map_err(CoreError::Search)?;
        }
        vectors.flush().map_err(CoreError::Search)?;
        Ok(true)
    }

    /// Look once for entries of messages that an earlier version deleted
    /// without a note, and note them.
    ///
    /// Does nothing unless [`LEFTOVERS_SETTING`] asks for it. Compares the
    /// ids in the indexes with those in the store. Without an embedder the
    /// look at existing vectors stays asked for. Returns the first error; the
    /// next call tries again.
    pub(crate) fn note_old_leftovers(&self) -> Result<()> {
        let asked = self.store.setting(LEFTOVERS_SETTING)?;
        let left = match asked.as_deref() {
            None | Some("0") => return Ok(()),
            Some("vectors") if self.has_unopened_vectors => return Ok(()),
            // "1", "vectors", and deliberately whatever else is there: a look costs only time.
            Some(_) if self.has_unopened_vectors => "vectors",
            Some(_) => "0",
        };
        // The indexes are read before the store: a message is stored before
        // it is indexed, so none that is there is taken for a deleted one.
        let mut indexed: HashSet<DocId> = self.index.doc_ids().map_err(CoreError::Search)?.into_iter().collect();
        if let Some(semantic) = &self.semantic {
            indexed.extend(semantic.vectors.lock().unwrap_or_else(PoisonError::into_inner).doc_ids());
        }
        for id in self.store.all_message_ids()? {
            indexed.remove(&id);
        }
        self.store.note_stale_messages(&indexed.into_iter().collect::<Vec<_>>())?;
        Ok(self.store.set_setting(LEFTOVERS_SETTING, left)?)
    }
}
