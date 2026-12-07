//! Saved searches: searches the user named, listed in the sidebar.
//!
//! A saved search is a query as typed in the search field plus the order of
//! its results. The pair is what identifies it: the same query can be saved
//! once per order, and saving a pair that is already saved hands back the
//! existing row. Names are free text and need not be unique. Everything here
//! stays on this device.

use rusqlite::{params, Connection, OptionalExtension, Row};

use crate::db::Store;
use crate::error::{Result, StoreError};

/// Row id of a saved search.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct SavedSearchId(pub i64);

/// The order of a saved search's results.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SavedSearchSort {
    /// Best match first.
    Relevance,
    /// Newest first.
    NewestFirst,
    /// Oldest first.
    OldestFirst,
}

impl SavedSearchSort {
    /// Every order, for iteration in tests.
    pub const ALL: [SavedSearchSort; 3] =
        [SavedSearchSort::Relevance, SavedSearchSort::NewestFirst, SavedSearchSort::OldestFirst];

    /// The order's name as stored in the database.
    pub fn as_str(self) -> &'static str {
        match self {
            SavedSearchSort::Relevance => "relevance",
            SavedSearchSort::NewestFirst => "newest_first",
            SavedSearchSort::OldestFirst => "oldest_first",
        }
    }

    /// Parse a stored order name.
    ///
    /// Input: the database text. Returns the order, or
    /// [`StoreError::Corrupt`] for an unknown name.
    pub fn parse(text: &str) -> Result<Self> {
        SavedSearchSort::ALL
            .into_iter()
            .find(|sort| sort.as_str() == text)
            .ok_or_else(|| StoreError::Corrupt(format!("saved search sort {text:?}")))
    }
}

/// A saved search as stored.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SavedSearch {
    /// Its row id.
    pub id: SavedSearchId,
    /// The name shown in the sidebar.
    pub name: String,
    /// The query, without surrounding spaces.
    pub query: String,
    /// The order of its results.
    pub sort: SavedSearchSort,
    /// Its place in the sidebar, ascending.
    pub position: i64,
}

/// The columns [`saved_search_from_row`] reads, in order.
const COLUMNS: &str = "id, name, query, sort, position";

/// Build a [`SavedSearch`] from a row of [`COLUMNS`].
///
/// Input: the row. Returns the saved search, or [`StoreError::Corrupt`] for
/// an order name this build does not know.
fn saved_search_from_row(row: &Row<'_>) -> Result<SavedSearch> {
    let sort: String = row.get(3)?;
    Ok(SavedSearch {
        id: SavedSearchId(row.get(0)?),
        name: row.get(1)?,
        query: row.get(2)?,
        sort: SavedSearchSort::parse(&sort)?,
        position: row.get(4)?,
    })
}

/// The saved search of a query and order, if there is one.
///
/// Inputs: a connection, the trimmed query and the order. Returns the row.
fn find(conn: &Connection, query: &str, sort: SavedSearchSort) -> Result<Option<SavedSearch>> {
    let mut stmt = conn.prepare(&format!("SELECT {COLUMNS} FROM saved_search WHERE query = ?1 AND sort = ?2"))?;
    let mut rows = stmt.query(params![query, sort.as_str()])?;
    match rows.next()? {
        Some(row) => Ok(Some(saved_search_from_row(row)?)),
        None => Ok(None),
    }
}

impl Store {
    /// Every saved search in sidebar order (oldest first).
    ///
    /// Returns the rows, or [`StoreError::Corrupt`] when one has an order
    /// this build does not know.
    pub fn saved_searches(&self) -> Result<Vec<SavedSearch>> {
        self.read(|conn| {
            let mut stmt = conn.prepare(&format!("SELECT {COLUMNS} FROM saved_search ORDER BY position, id"))?;
            let mut rows = stmt.query([])?;
            let mut out = Vec::new();
            while let Some(row) = rows.next()? {
                out.push(saved_search_from_row(row)?);
            }
            Ok(out)
        })
    }

    /// Save a search under a name; it goes last in the sidebar.
    ///
    /// Inputs: the name (surrounding spaces are dropped; an empty name
    /// becomes the query), the query as typed (surrounding spaces are
    /// dropped) and the order of its results. Returns the stored row. When
    /// that query is already saved with that order the existing row is
    /// returned unchanged, name included. An empty query is
    /// [`StoreError::NotFound`]: there is no search to save.
    pub fn save_search(&self, name: &str, query: &str, sort: SavedSearchSort) -> Result<SavedSearch> {
        let query = query.trim();
        if query.is_empty() {
            return Err(StoreError::NotFound("search to save"));
        }
        let name = match name.trim() {
            "" => query,
            name => name,
        };
        self.write(|tx| {
            if let Some(existing) = find(tx, query, sort)? {
                return Ok(existing);
            }
            let position: i64 =
                tx.query_row("SELECT coalesce(max(position), 0) + 1 FROM saved_search", [], |row| row.get(0))?;
            tx.execute(
                "INSERT INTO saved_search (name, query, sort, position) VALUES (?1, ?2, ?3, ?4)",
                params![name, query, sort.as_str(), position],
            )?;
            Ok(SavedSearch {
                id: SavedSearchId(tx.last_insert_rowid()),
                name: name.to_string(),
                query: query.to_string(),
                sort,
                position,
            })
        })
    }

    /// Give a saved search another name.
    ///
    /// Inputs: the saved search and the new name (surrounding spaces are
    /// dropped). Returns `true` when it was renamed and `false` when the new
    /// name is empty, which leaves the old name; an unknown id is
    /// [`StoreError::NotFound`].
    pub fn rename_saved_search(&self, id: SavedSearchId, name: &str) -> Result<bool> {
        let name = name.trim();
        self.write(|tx| {
            let known: bool =
                tx.query_row("SELECT EXISTS (SELECT 1 FROM saved_search WHERE id = ?1)", params![id.0], |row| {
                    row.get(0)
                })?;
            if !known {
                return Err(StoreError::NotFound("saved search"));
            }
            if name.is_empty() {
                return Ok(false);
            }
            tx.execute("UPDATE saved_search SET name = ?1 WHERE id = ?2", params![name, id.0])?;
            Ok(true)
        })
    }

    /// Remove a saved search.
    ///
    /// Input: the saved search. Returns the removed row, which
    /// [`Store::restore_saved_search`] puts back, or `None` when there was
    /// no such saved search.
    pub fn remove_saved_search(&self, id: SavedSearchId) -> Result<Option<SavedSearch>> {
        self.write(|tx| {
            let mut stmt = tx.prepare(&format!("SELECT {COLUMNS} FROM saved_search WHERE id = ?1"))?;
            let removed = stmt
                .query_row(params![id.0], |row| Ok(saved_search_from_row(row)))
                .optional()?
                .transpose()?;
            if removed.is_some() {
                tx.execute("DELETE FROM saved_search WHERE id = ?1", params![id.0])?;
            }
            Ok(removed)
        })
    }

    /// Put a removed saved search back where it was (undo of a removal).
    ///
    /// Input: the row [`Store::remove_saved_search`] returned. It comes back
    /// with its id, name and place. Returns `true` when it was put back and
    /// `false` when it could not be: its id is in use again, or the same
    /// query and order were saved anew meanwhile.
    pub fn restore_saved_search(&self, removed: &SavedSearch) -> Result<bool> {
        self.write(|tx| {
            let inserted = tx.execute(
                "INSERT OR IGNORE INTO saved_search (id, name, query, sort, position) VALUES (?1, ?2, ?3, ?4, ?5)",
                params![removed.id.0, removed.name, removed.query, removed.sort.as_str(), removed.position],
            )?;
            Ok(inserted > 0)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// An empty store in a fresh directory.
    fn fixture() -> (tempfile::TempDir, Store) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        (dir, store)
    }

    /// The names of the saved searches in sidebar order.
    fn names(store: &Store) -> Vec<String> {
        store.saved_searches().unwrap().into_iter().map(|saved| saved.name).collect()
    }

    #[test]
    fn every_sort_name_round_trips_and_unknown_names_are_corrupt() {
        for sort in SavedSearchSort::ALL {
            assert_eq!(SavedSearchSort::parse(sort.as_str()).unwrap(), sort);
        }
        assert!(matches!(SavedSearchSort::parse("loudest"), Err(StoreError::Corrupt(_))));
    }

    #[test]
    fn saved_searches_are_listed_in_the_order_they_were_saved() {
        let (_dir, store) = fixture();
        assert!(store.saved_searches().unwrap().is_empty());
        let first = store.save_search("Invoices", "  invoice has:attachment ", SavedSearchSort::Relevance).unwrap();
        let second = store.save_search(" From Anna ", "from:anna", SavedSearchSort::NewestFirst).unwrap();
        assert_eq!(first.query, "invoice has:attachment");
        assert_eq!(second.name, "From Anna");
        assert_eq!(store.saved_searches().unwrap(), vec![first, second]);
    }

    #[test]
    fn an_empty_name_becomes_the_query_and_an_empty_query_is_refused() {
        let (_dir, store) = fixture();
        let saved = store.save_search("  ", "from:anna invoice", SavedSearchSort::Relevance).unwrap();
        assert_eq!(saved.name, "from:anna invoice");
        assert!(matches!(store.save_search("Nothing", "   ", SavedSearchSort::Relevance), Err(StoreError::NotFound(_))));
        assert_eq!(names(&store), ["from:anna invoice"]);
    }

    #[test]
    fn the_same_query_is_saved_once_per_sort() {
        let (_dir, store) = fixture();
        let relevance = store.save_search("Anna", "from:anna", SavedSearchSort::Relevance).unwrap();
        let again = store.save_search("Anna again", "from:anna ", SavedSearchSort::Relevance).unwrap();
        assert_eq!(again, relevance, "the existing row comes back, name unchanged");
        let newest = store.save_search("Anna", "from:anna", SavedSearchSort::NewestFirst).unwrap();
        assert_ne!(newest.id, relevance.id);
        assert_eq!(names(&store), ["Anna", "Anna"], "equal names are allowed");
    }

    #[test]
    fn renaming_keeps_the_place_and_ignores_an_empty_name() {
        let (_dir, store) = fixture();
        let first = store.save_search("Invoices", "invoice", SavedSearchSort::Relevance).unwrap();
        store.save_search("Anna", "from:anna", SavedSearchSort::Relevance).unwrap();
        assert!(store.rename_saved_search(first.id, " Bills ").unwrap());
        assert!(!store.rename_saved_search(first.id, "   ").unwrap());
        assert_eq!(names(&store), ["Bills", "Anna"]);
        assert!(matches!(store.rename_saved_search(SavedSearchId(999), "x"), Err(StoreError::NotFound(_))));
    }

    #[test]
    fn a_removed_saved_search_comes_back_in_its_place() {
        let (_dir, store) = fixture();
        let first = store.save_search("Invoices", "invoice", SavedSearchSort::Relevance).unwrap();
        store.save_search("Anna", "from:anna", SavedSearchSort::Relevance).unwrap();
        let removed = store.remove_saved_search(first.id).unwrap().unwrap();
        assert_eq!(removed, first);
        assert_eq!(names(&store), ["Anna"]);
        assert_eq!(store.remove_saved_search(first.id).unwrap(), None);
        assert!(store.restore_saved_search(&removed).unwrap());
        assert_eq!(store.saved_searches().unwrap()[0], first);
        assert_eq!(names(&store), ["Invoices", "Anna"]);
        assert!(!store.restore_saved_search(&removed).unwrap(), "already back");
    }

    #[test]
    fn a_removed_saved_search_stays_gone_when_its_search_was_saved_again() {
        let (_dir, store) = fixture();
        let first = store.save_search("Invoices", "invoice", SavedSearchSort::Relevance).unwrap();
        let removed = store.remove_saved_search(first.id).unwrap().unwrap();
        store.save_search("Bills", "invoice", SavedSearchSort::Relevance).unwrap();
        assert!(!store.restore_saved_search(&removed).unwrap());
        assert_eq!(names(&store), ["Bills"]);
    }

    #[test]
    fn an_unknown_stored_sort_fails_the_listing() {
        let (_dir, store) = fixture();
        store
            .write(|tx| {
                tx.execute(
                    "INSERT INTO saved_search (name, query, sort, position) VALUES ('x', 'x', 'loudest', 1)",
                    [],
                )?;
                Ok(())
            })
            .unwrap();
        assert!(matches!(store.saved_searches(), Err(StoreError::Corrupt(_))));
    }
}
