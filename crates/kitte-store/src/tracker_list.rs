//! The downloaded copy of the known-tracker list and when it was checked.
//!
//! Fetching and validating live in `kitte-trackers`; the store keeps one row:
//! the last list accepted (text, revision, validators) and the time of the
//! last check, so checks run at most once a day.

use rusqlite::{params, OptionalExtension};

use crate::db::Store;
use crate::error::Result;

/// A downloaded list kept in the store.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CachedTrackerList {
    /// The list text, already validated when it was stored.
    pub body: String,
    /// Its revision.
    pub revision: u64,
    /// When it was downloaded, Unix seconds.
    pub fetched_at: i64,
}

/// What the store knows about the tracker list.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackerListCheck {
    /// The URL last checked.
    pub url: String,
    /// When it was last checked, Unix seconds.
    pub checked_at: i64,
    /// The `ETag` of the kept list, for `If-None-Match`.
    pub etag: Option<String>,
    /// The `Last-Modified` of the kept list, for `If-Modified-Since`.
    pub last_modified: Option<String>,
    /// The kept list, if any.
    pub list: Option<CachedTrackerList>,
    /// The most recent check failed: when (Unix seconds) and why. `None`
    /// once a later check succeeded.
    pub failure: Option<(i64, String)>,
}

impl Store {
    /// What is stored about the tracker list.
    ///
    /// Returns the row, or `None` when the list was never checked. A body
    /// without a revision or download time (which the writes never produce)
    /// is reported without its list.
    pub fn tracker_list_check(&self) -> Result<Option<TrackerListCheck>> {
        type Row = (
            String,
            Option<String>,
            Option<i64>,
            Option<i64>,
            i64,
            Option<String>,
            Option<String>,
            Option<i64>,
            Option<String>,
        );
        let row: Option<Row> = self.read(|conn| {
            Ok(conn
                .query_row(
                    "SELECT url, body, revision, fetched_at, checked_at, etag, last_modified, failed_at, failure
                     FROM tracker_list WHERE id = 1",
                    [],
                    |row| {
                        Ok((
                            row.get(0)?,
                            row.get(1)?,
                            row.get(2)?,
                            row.get(3)?,
                            row.get(4)?,
                            row.get(5)?,
                            row.get(6)?,
                            row.get(7)?,
                            row.get(8)?,
                        ))
                    },
                )
                .optional()?)
        })?;
        Ok(row.map(|(url, body, revision, fetched_at, checked_at, etag, last_modified, failed_at, failure)| {
            let list = match (body, revision.and_then(|r| u64::try_from(r).ok()), fetched_at) {
                (Some(body), Some(revision), Some(fetched_at)) => {
                    Some(CachedTrackerList { body, revision, fetched_at })
                }
                (_, _, _) => None,
            };
            let failure = match (failed_at, failure) {
                (Some(at), Some(reason)) => Some((at, reason)),
                (_, _) => None,
            };
            TrackerListCheck { url, checked_at, etag, last_modified, list, failure }
        }))
    }

    /// Keep a downloaded, validated list, replacing the previous one.
    ///
    /// Inputs: the URL it came from, the list (text, revision, download
    /// time, which is also the check time), and its `ETag` and
    /// `Last-Modified` headers. Clears a recorded failure.
    pub fn store_tracker_list(
        &self,
        url: &str,
        list: &CachedTrackerList,
        etag: Option<&str>,
        last_modified: Option<&str>,
    ) -> Result<()> {
        let revision = i64::try_from(list.revision).unwrap_or(i64::MAX);
        self.write(|tx| {
            tx.execute(
                "INSERT OR REPLACE INTO tracker_list
                 (id, url, body, revision, fetched_at, checked_at, etag, last_modified)
                 VALUES (1, ?1, ?2, ?3, ?4, ?4, ?5, ?6)",
                params![url, list.body, revision, list.fetched_at, etag, last_modified],
            )?;
            Ok(())
        })
    }

    /// Record a check that kept no new list.
    ///
    /// Inputs: the URL checked, the time (Unix seconds), and the reason when
    /// the check failed (`None` for a check that found nothing new, which
    /// clears a recorded failure). The kept list and its validators stay
    /// when the URL is the same; a check of another URL drops them, since
    /// they describe the old URL.
    pub fn mark_tracker_list_checked(&self, url: &str, now: i64, failure: Option<&str>) -> Result<()> {
        let failed_at = failure.map(|_| now);
        self.write(|tx| {
            let same_url: Option<String> =
                tx.query_row("SELECT url FROM tracker_list WHERE id = 1", [], |row| row.get(0)).optional()?;
            match same_url {
                Some(stored) if stored == url => {
                    tx.execute(
                        "UPDATE tracker_list SET checked_at = ?1, failed_at = ?2, failure = ?3 WHERE id = 1",
                        params![now, failed_at, failure],
                    )?;
                }
                Some(_) | None => {
                    tx.execute(
                        "INSERT OR REPLACE INTO tracker_list (id, url, checked_at, failed_at, failure)
                         VALUES (1, ?1, ?2, ?3, ?4)",
                        params![url, now, failed_at, failure],
                    )?;
                }
            }
            Ok(())
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn checks_and_lists_are_kept_in_one_row() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        assert_eq!(store.tracker_list_check().unwrap(), None);

        store.mark_tracker_list_checked("https://a.example/list.txt", 10, Some("offline")).unwrap();
        let check = store.tracker_list_check().unwrap().unwrap();
        assert_eq!((check.url.as_str(), check.checked_at, check.list), ("https://a.example/list.txt", 10, None));
        assert_eq!(check.failure, Some((10, "offline".to_string())));

        let list = CachedTrackerList { body: "text".into(), revision: 2026120100, fetched_at: 20 };
        store.store_tracker_list("https://a.example/list.txt", &list, Some("\"e1\""), None).unwrap();
        assert_eq!(store.tracker_list_check().unwrap().unwrap().failure, None, "a success clears the failure");
        store.mark_tracker_list_checked("https://a.example/list.txt", 25, Some("HTTP 500")).unwrap();
        store.mark_tracker_list_checked("https://a.example/list.txt", 30, None).unwrap();
        let check = store.tracker_list_check().unwrap().unwrap();
        assert_eq!((check.checked_at, check.failure), (30, None));
        assert_eq!(check.etag.as_deref(), Some("\"e1\""));
        assert_eq!(check.list, Some(list));

        store.mark_tracker_list_checked("https://b.example/list.txt", 40, None).unwrap();
        let check = store.tracker_list_check().unwrap().unwrap();
        assert_eq!((check.url.as_str(), check.etag, check.list), ("https://b.example/list.txt", None, None));
    }
}
