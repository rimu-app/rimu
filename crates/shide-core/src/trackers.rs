//! The known-tracker list used when rendering mail.
//!
//! The core starts with the list compiled into the app and, when the store
//! holds a downloaded copy that is newer, uses that instead. Downloading is
//! not the core's job (it does no network I/O): `shide-trackers` refreshes
//! the copy and swaps it into the same [`SharedTrackerList`].

use std::sync::Arc;

use shide_render::{ListSource, SharedTrackerList, TrackerList};
use shide_store::Store;

use crate::error::Result;
use crate::Core;

/// Build the list holder for a store.
///
/// Input: the store. Returns a holder with the stored copy when it parses
/// and is newer than the bundled list, else the bundled list. A stored copy
/// that no longer parses (written by another build) is ignored.
pub(crate) fn load_tracker_list(store: &Store) -> Result<Arc<SharedTrackerList>> {
    let shared = Arc::new(SharedTrackerList::bundled());
    if let Some(cached) = store.tracker_list_check()?.and_then(|check| check.list) {
        match TrackerList::parse(&cached.body) {
            Ok(list) => {
                let source = shared.offer_downloaded(Arc::new(list));
                match source {
                    ListSource::Downloaded => {}
                    ListSource::Bundled => tracing::debug!("the stored tracker list is not newer than the bundled one"),
                }
            }
            Err(error) => tracing::warn!("ignoring the stored tracker list: {error}"),
        }
    }
    Ok(shared)
}

impl Core {
    /// The tracker list in use, shared with the refresh.
    ///
    /// Returns the holder; renders read it, a refresh may replace its list.
    pub fn tracker_lists(&self) -> &Arc<SharedTrackerList> {
        &self.trackers
    }
}
