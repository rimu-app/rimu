//! Cached company logos for sender avatars, keyed by lookup domain.
//!
//! The lookup itself (BIMI, favicon) lives in `shide-logo`; the store only
//! keeps what it found, or that it found nothing, and when.

use rusqlite::{params, OptionalExtension};

use crate::db::Store;
use crate::error::{Result, StoreError};

/// Where a cached logo came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum LogoSource {
    /// The SVG named by the domain's BIMI DNS record.
    Bimi,
    /// The site's `/favicon.ico`.
    Favicon,
}

impl LogoSource {
    /// The value stored in the `source` column.
    ///
    /// Input: the source. Returns `"bimi"` or `"favicon"`.
    pub fn as_str(self) -> &'static str {
        match self {
            LogoSource::Bimi => "bimi",
            LogoSource::Favicon => "favicon",
        }
    }

    /// Read a stored `source` value.
    ///
    /// Input: the column text. Returns the source, or `None` for an unknown
    /// value.
    pub fn parse(text: &str) -> Option<Self> {
        match text {
            "bimi" => Some(LogoSource::Bimi),
            "favicon" => Some(LogoSource::Favicon),
            // Open-ended input: any other text is not a known source.
            _ => None,
        }
    }
}

/// One cached lookup result.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CachedLogo {
    /// A logo was found.
    Hit {
        /// MIME type of the image, e.g. `image/svg+xml`.
        mime: String,
        /// The image bytes.
        bytes: Vec<u8>,
        /// Where it came from.
        source: LogoSource,
        /// When it was fetched, Unix seconds.
        fetched_at: i64,
    },
    /// Nothing was found.
    Miss {
        /// When the lookup finished, Unix seconds.
        fetched_at: i64,
    },
}

impl CachedLogo {
    /// When this result was recorded, Unix seconds.
    ///
    /// Input: the cached result. Returns its `fetched_at`.
    pub fn fetched_at(&self) -> i64 {
        match self {
            CachedLogo::Hit { fetched_at, .. } | CachedLogo::Miss { fetched_at } => *fetched_at,
        }
    }
}

/// Lower-case and trim a lookup domain, as stored.
///
/// Input: the domain. Returns the key used in the table.
fn key(domain: &str) -> String {
    domain.trim().to_lowercase()
}

impl Store {
    /// The cached logo lookup for a domain.
    ///
    /// Input: the lookup domain (case does not matter). Returns the hit or
    /// miss recorded for it, or `None` when it was never looked up. A row
    /// with an unknown source or a missing MIME type for its bytes is
    /// reported as [`StoreError::Corrupt`].
    pub fn sender_logo(&self, domain: &str) -> Result<Option<CachedLogo>> {
        type Row = (Option<String>, Option<Vec<u8>>, Option<String>, i64);
        let row: Option<Row> = self.read(|conn| {
            Ok(conn
                .query_row(
                    "SELECT mime, bytes, source, fetched_at FROM sender_logo WHERE domain = ?1",
                    params![key(domain)],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
                )
                .optional()?)
        })?;
        let Some((mime, bytes, source, fetched_at)) = row else {
            return Ok(None);
        };
        match (mime, bytes, source) {
            (Some(mime), Some(bytes), Some(source)) => {
                let source = LogoSource::parse(&source)
                    .ok_or_else(|| StoreError::Corrupt(format!("unknown sender logo source {source:?}")))?;
                Ok(Some(CachedLogo::Hit { mime, bytes, source, fetched_at }))
            }
            (None, None, None) => Ok(Some(CachedLogo::Miss { fetched_at })),
            _ => Err(StoreError::Corrupt(format!("incomplete sender logo row for {}", key(domain)))),
        }
    }

    /// Record a found logo, replacing what was cached for the domain.
    ///
    /// Inputs: the lookup domain (case does not matter), the image's MIME
    /// type and bytes, where it came from, and the current time in Unix
    /// seconds.
    pub fn store_sender_logo(
        &self,
        domain: &str,
        mime: &str,
        bytes: &[u8],
        source: LogoSource,
        now: i64,
    ) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "INSERT OR REPLACE INTO sender_logo (domain, mime, bytes, source, fetched_at)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![key(domain), mime, bytes, source.as_str(), now],
            )?;
            Ok(())
        })
    }

    /// Record that no logo was found, replacing what was cached for the domain.
    ///
    /// Inputs: the lookup domain (case does not matter) and the current time
    /// in Unix seconds.
    pub fn store_sender_logo_miss(&self, domain: &str, now: i64) -> Result<()> {
        self.write(|tx| {
            tx.execute(
                "INSERT OR REPLACE INTO sender_logo (domain, mime, bytes, source, fetched_at)
                 VALUES (?1, NULL, NULL, NULL, ?2)",
                params![key(domain), now],
            )?;
            Ok(())
        })
    }

    /// Total size of the cached logo images, in bytes.
    ///
    /// Returns the sum of the image lengths (misses count as zero), so
    /// storage statistics can leave logos out of the mail size.
    pub fn sender_logo_bytes(&self) -> Result<u64> {
        self.read(|conn| {
            let total: i64 =
                conn.query_row("SELECT COALESCE(SUM(length(bytes)), 0) FROM sender_logo", [], |row| row.get(0))?;
            Ok(u64::try_from(total).unwrap_or(0))
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Open a store in a fresh temporary directory.
    ///
    /// Returns the directory guard (keep it alive) and the store.
    fn store() -> (tempfile::TempDir, Store) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        (dir, store)
    }

    #[test]
    fn unknown_domains_have_no_row() {
        let (_dir, store) = store();
        assert_eq!(store.sender_logo("example.com").unwrap(), None);
        assert_eq!(store.sender_logo_bytes().unwrap(), 0);
    }

    #[test]
    fn hits_and_misses_replace_each_other() {
        let (_dir, store) = store();
        store.store_sender_logo(" Example.COM ", "image/svg+xml", b"<svg/>", LogoSource::Bimi, 10).unwrap();
        assert_eq!(
            store.sender_logo("example.com").unwrap(),
            Some(CachedLogo::Hit {
                mime: "image/svg+xml".into(),
                bytes: b"<svg/>".to_vec(),
                source: LogoSource::Bimi,
                fetched_at: 10
            })
        );
        assert_eq!(store.sender_logo_bytes().unwrap(), 6);

        store.store_sender_logo_miss("EXAMPLE.com", 20).unwrap();
        let miss = store.sender_logo("example.com").unwrap().unwrap();
        assert_eq!((miss.clone(), miss.fetched_at()), (CachedLogo::Miss { fetched_at: 20 }, 20));
        assert_eq!(store.sender_logo_bytes().unwrap(), 0, "a miss has no bytes");

        store.store_sender_logo("example.com", "image/png", &[1, 2, 3], LogoSource::Favicon, 30).unwrap();
        store.store_sender_logo("other.org", "image/png", &[1; 10], LogoSource::Favicon, 30).unwrap();
        let hit = store.sender_logo("example.com").unwrap().unwrap();
        assert!(matches!(hit, CachedLogo::Hit { source: LogoSource::Favicon, fetched_at: 30, .. }));
        assert_eq!(store.sender_logo_bytes().unwrap(), 13);
    }

    #[test]
    fn corrupt_rows_are_reported() {
        let (_dir, store) = store();
        store
            .write(|tx| {
                tx.execute(
                    "INSERT INTO sender_logo (domain, mime, bytes, source, fetched_at)
                     VALUES ('a.com', 'image/png', x'00', 'gravatar', 1), ('b.com', 'image/png', NULL, NULL, 1)",
                    [],
                )?;
                Ok(())
            })
            .unwrap();
        assert!(matches!(store.sender_logo("a.com"), Err(StoreError::Corrupt(_))));
        assert!(matches!(store.sender_logo("b.com"), Err(StoreError::Corrupt(_))));
    }

    #[test]
    fn sources_round_trip() {
        for source in [LogoSource::Bimi, LogoSource::Favicon] {
            assert_eq!(LogoSource::parse(source.as_str()), Some(source));
        }
        assert_eq!(LogoSource::parse("other"), None);
    }
}
