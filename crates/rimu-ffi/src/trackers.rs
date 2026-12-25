//! Known trackers and link cleaning across the bridge.
//!
//! - [`clean_link`] strips tracking parameters from a link the user opens.
//! - [`Rimu::refresh_tracker_list`] checks the downloaded tracker list (at
//!   most once a day) and [`Rimu::tracker_list_info`] describes the list in
//!   use. See "Tracker list" in `docs/architecture.md`.

use rimu_net::UreqHttp;
use rimu_render::ListSource;
use rimu_trackers::{Refresh, Refresher};

use crate::{unix_now, Result, Rimu};

/// The tracker list refresher the bridge uses: the real HTTPS client.
pub(crate) type TrackerRefresher = Refresher<UreqHttp>;

/// Build the refresher for a [`Rimu`] object.
///
/// Returns a refresher that does nothing until asked.
pub(crate) fn tracker_refresher() -> TrackerRefresher {
    Refresher::new(UreqHttp::new())
}

/// A link after tracking parameters were removed.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CleanedLink {
    /// The link to open (the input itself when nothing was removed).
    pub url: String,
    /// The removed parameter names, in order.
    pub removed: Vec<String>,
}

/// One kind of tracker removed from a message.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BlockedTracker {
    /// The vendor from the tracker list; `None` for a tracking pixel that
    /// matched no list entry.
    pub vendor: Option<String>,
    /// The host it would have loaded from.
    pub host: String,
}

impl From<rimu_render::BlockedTracker> for BlockedTracker {
    /// Convert the renderer's record.
    fn from(blocked: rimu_render::BlockedTracker) -> Self {
        Self { vendor: blocked.vendor, host: blocked.host }
    }
}

/// Where the tracker list in use came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TrackerListSource {
    /// Compiled into the app.
    Bundled,
    /// Downloaded by a refresh.
    Downloaded,
}

impl From<ListSource> for TrackerListSource {
    /// Convert the renderer's source.
    fn from(source: ListSource) -> Self {
        match source {
            ListSource::Bundled => Self::Bundled,
            ListSource::Downloaded => Self::Downloaded,
        }
    }
}

/// The outcome of a tracker list refresh, for the activity log.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum TrackerListRefresh {
    /// No list URL is configured; nothing was done (log nothing).
    NotConfigured,
    /// Checked less than a day ago; nothing was done (log nothing).
    NotDue {
        /// When it was last checked, Unix seconds.
        checked_at: i64,
    },
    /// A newer list is now in use.
    Updated {
        /// Vendors in the new list.
        vendors: u32,
        /// URL patterns in the new list.
        patterns: u32,
        /// Its revision.
        revision: u64,
    },
    /// Nothing newer on the server.
    Unchanged {
        /// The revision in use.
        revision: u64,
    },
    /// The check failed; the list in use is unchanged.
    Failed {
        /// Why, in one line.
        reason: String,
    },
}

impl From<Refresh> for TrackerListRefresh {
    /// Convert the refresher's outcome.
    fn from(refresh: Refresh) -> Self {
        let count = |n: usize| u32::try_from(n).unwrap_or(u32::MAX);
        match refresh {
            Refresh::NotConfigured => Self::NotConfigured,
            Refresh::NotDue { checked_at } => Self::NotDue { checked_at },
            Refresh::Updated { vendors, patterns, revision } => {
                Self::Updated { vendors: count(vendors), patterns: count(patterns), revision }
            }
            Refresh::Unchanged { revision } => Self::Unchanged { revision },
            Refresh::Failed { reason } => Self::Failed { reason },
        }
    }
}

/// The most recent refresh failed.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TrackerListFailure {
    /// When, Unix seconds.
    pub at: i64,
    /// Why, in one line.
    pub reason: String,
}

/// The tracker list in use.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TrackerListInfo {
    /// Vendors in the list.
    pub entries: u32,
    /// URL patterns in the list.
    pub patterns: u32,
    /// Its revision.
    pub revision: u64,
    /// Where it came from.
    pub source: TrackerListSource,
    /// When it was updated, Unix seconds: the download time, or midnight
    /// UTC of the bundled list's own date.
    pub updated_at: i64,
    /// When the list was last checked online, if ever.
    pub checked_at: Option<i64>,
    /// Set when the most recent check failed; cleared by the next success.
    pub last_failure: Option<TrackerListFailure>,
    /// Whether there is an address to download a newer list from.
    pub has_address: bool,
}

/// The address the list is downloaded from: `RIMU_TRACKER_LIST_URL` when
/// set, else the built-in one, else `None`.
fn list_url() -> Option<String> {
    rimu_trackers::configured_url(std::env::var(rimu_trackers::URL_OVERRIDE_ENV).ok())
}

/// Remove tracking parameters (`utm_*`, `fbclid`, `mc_eid`, ...) from a link.
///
/// Input: the URL about to be opened. Only `http:`/`https:` query
/// parameters on Rimu's fixed list are removed; everything else, the
/// fragment included, stays byte for byte, and redirects are never
/// unwrapped. Returns the link to open and the removed names.
#[uniffi::export]
pub fn clean_link(url: String) -> CleanedLink {
    let cleaned = rimu_render::clean_link(&url);
    CleanedLink { url: cleaned.url, removed: cleaned.removed }
}

#[uniffi::export]
impl Rimu {
    /// Check the downloaded tracker list and use a newer one.
    ///
    /// Blocks for up to a few seconds: call it off the main thread. The URL
    /// is `RIMU_TRACKER_LIST_URL` when set, else the built-in one (none
    /// yet). Checks at most once a day. A failure leaves the list in use
    /// alone. Returns the outcome for the log.
    pub fn refresh_tracker_list(&self) -> TrackerListRefresh {
        let url = list_url();
        let shared = self.core.tracker_lists();
        self.trackers.refresh(self.core.store(), shared, url.as_deref(), unix_now()).into()
    }

    /// Describe the tracker list in use; never touches the network.
    ///
    /// Returns its size, revision, source, update time, last check, the
    /// last failure and whether it can be updated, or a storage error.
    pub fn tracker_list_info(&self) -> Result<TrackerListInfo> {
        let info = rimu_trackers::info(self.core.store(), self.core.tracker_lists())?;
        let count = |n: usize| u32::try_from(n).unwrap_or(u32::MAX);
        Ok(TrackerListInfo {
            entries: count(info.vendors),
            patterns: count(info.patterns),
            revision: info.revision,
            source: info.source.into(),
            updated_at: info.updated_at,
            checked_at: info.checked_at,
            last_failure: info.failure.map(|(at, reason)| TrackerListFailure { at, reason }),
            has_address: list_url().is_some(),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links_are_cleaned_across_the_bridge() {
        let cleaned = clean_link("https://a.example/p?utm_source=x&id=1#f".into());
        assert_eq!(
            cleaned,
            CleanedLink { url: "https://a.example/p?id=1#f".into(), removed: vec!["utm_source".into()] }
        );
        let mail = "mailto:a@example.com?utm_source=x";
        assert_eq!(clean_link(mail.into()), CleanedLink { url: mail.into(), removed: vec![] });
    }

    #[test]
    fn the_bundled_list_is_described_and_refresh_is_off_without_a_url() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let info = rimu.tracker_list_info().unwrap();
        assert_eq!(info.source, TrackerListSource::Bundled);
        assert!(info.entries >= 20 && info.patterns >= 70, "{info:?}");
        assert_eq!((info.checked_at, info.last_failure), (None, None));
        assert_eq!(info.has_address, list_url().is_some());
        if !info.has_address {
            assert_eq!(rimu.refresh_tracker_list(), TrackerListRefresh::NotConfigured);
        }
    }
}
