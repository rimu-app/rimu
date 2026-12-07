//! Saved searches across the bridge.
//!
//! The app lists the saved searches for its sidebar, saves the open search
//! under a name, renames and removes one, and puts a removed one back
//! (undo). A saved search is a query plus the order of its results; see
//! `rimu_store::saved_searches`.

use rimu_store::{SavedSearch, SavedSearchId, SavedSearchSort};

use crate::{Result, Rimu, SearchSort};

impl From<SavedSearchSort> for SearchSort {
    /// Convert the stored order.
    fn from(sort: SavedSearchSort) -> Self {
        match sort {
            SavedSearchSort::Relevance => SearchSort::Relevance,
            SavedSearchSort::NewestFirst => SearchSort::NewestFirst,
            SavedSearchSort::OldestFirst => SearchSort::OldestFirst,
        }
    }
}

impl From<SearchSort> for SavedSearchSort {
    /// Convert to the stored order.
    fn from(sort: SearchSort) -> Self {
        match sort {
            SearchSort::Relevance => SavedSearchSort::Relevance,
            SearchSort::NewestFirst => SavedSearchSort::NewestFirst,
            SearchSort::OldestFirst => SavedSearchSort::OldestFirst,
        }
    }
}

/// A saved search: a named query with the order of its results.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SavedSearchInfo {
    /// Its id.
    pub id: i64,
    /// The name shown in the sidebar.
    pub name: String,
    /// The query, as it goes into the search field.
    pub query: String,
    /// The order of its results.
    pub sort: SearchSort,
    /// Its place in the sidebar, ascending.
    pub position: i64,
}

impl From<SavedSearch> for SavedSearchInfo {
    /// Convert the stored row.
    fn from(saved: SavedSearch) -> Self {
        SavedSearchInfo {
            id: saved.id.0,
            name: saved.name,
            query: saved.query,
            sort: saved.sort.into(),
            position: saved.position,
        }
    }
}

impl From<SavedSearchInfo> for SavedSearch {
    /// Convert back to the stored row.
    fn from(info: SavedSearchInfo) -> Self {
        SavedSearch {
            id: SavedSearchId(info.id),
            name: info.name,
            query: info.query,
            sort: info.sort.into(),
            position: info.position,
        }
    }
}

#[uniffi::export]
impl Rimu {
    /// Every saved search in sidebar order (oldest first).
    ///
    /// Returns the saved searches, or a storage error.
    pub fn saved_searches(&self) -> Result<Vec<SavedSearchInfo>> {
        Ok(self.core.store().saved_searches()?.into_iter().map(SavedSearchInfo::from).collect())
    }

    /// Save a search under a name; it goes last in the sidebar.
    ///
    /// Inputs: the name (an empty one becomes the query), the query as typed
    /// and the order of its results. Returns the saved search; when that
    /// query is already saved with that order, the existing one, unchanged.
    /// An empty query is a not-found error.
    pub fn save_search(&self, name: String, query: String, sort: SearchSort) -> Result<SavedSearchInfo> {
        Ok(self.core.store().save_search(&name, &query, sort.into())?.into())
    }

    /// Give a saved search another name.
    ///
    /// Inputs: its id and the new name. Returns `false` when the name is
    /// empty, which leaves the old one; an unknown id is a not-found error.
    pub fn rename_saved_search(&self, id: i64, name: String) -> Result<bool> {
        Ok(self.core.store().rename_saved_search(SavedSearchId(id), &name)?)
    }

    /// Remove a saved search.
    ///
    /// Input: its id. Returns what was removed, for
    /// [`Rimu::restore_saved_search`], or `None` when there was none.
    pub fn remove_saved_search(&self, id: i64) -> Result<Option<SavedSearchInfo>> {
        Ok(self.core.store().remove_saved_search(SavedSearchId(id))?.map(SavedSearchInfo::from))
    }

    /// Put a removed saved search back in its place (undo).
    ///
    /// Input: what [`Rimu::remove_saved_search`] returned. Returns `false`
    /// when it could not come back because the same search was saved again
    /// meanwhile.
    pub fn restore_saved_search(&self, removed: SavedSearchInfo) -> Result<bool> {
        Ok(self.core.store().restore_saved_search(&removed.into())?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A core in a fresh directory.
    fn rimu() -> (tempfile::TempDir, std::sync::Arc<Rimu>) {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        (dir, rimu)
    }

    #[test]
    fn every_sort_crosses_the_bridge_both_ways() {
        for sort in SavedSearchSort::ALL {
            assert_eq!(SavedSearchSort::from(SearchSort::from(sort)), sort);
        }
    }

    #[test]
    fn a_search_is_saved_renamed_removed_and_restored() {
        let (_dir, rimu) = rimu();
        let saved = rimu.save_search(String::new(), " from:anna invoice ".into(), SearchSort::NewestFirst).unwrap();
        assert_eq!(saved.name, "from:anna invoice");
        assert_eq!(saved.sort, SearchSort::NewestFirst);
        assert!(rimu.rename_saved_search(saved.id, "Anna invoices".into()).unwrap());
        let listed = rimu.saved_searches().unwrap();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].name, "Anna invoices");
        let removed = rimu.remove_saved_search(saved.id).unwrap().unwrap();
        assert!(rimu.saved_searches().unwrap().is_empty());
        assert!(rimu.restore_saved_search(removed).unwrap());
        assert_eq!(rimu.saved_searches().unwrap(), listed);
    }

    #[test]
    fn an_empty_query_is_not_saved() {
        let (_dir, rimu) = rimu();
        assert!(rimu.save_search("Nothing".into(), "  ".into(), SearchSort::Relevance).is_err());
        assert!(rimu.saved_searches().unwrap().is_empty());
    }
}
