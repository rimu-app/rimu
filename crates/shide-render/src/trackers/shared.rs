//! The tracker list in use, shared between renders and the refresh.
//!
//! Renders take the current [`Arc`] (a cheap clone under a read lock) and
//! keep using it even if a refresh swaps in a newer list meanwhile.

use std::sync::{Arc, RwLock};

use super::list::TrackerList;

/// Where the list in use came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ListSource {
    /// Compiled into the app.
    Bundled,
    /// Downloaded by a refresh and kept in the store.
    Downloaded,
}

/// The list in use and where it came from.
#[derive(Debug)]
pub struct SharedTrackerList {
    /// The current list and its source.
    current: RwLock<(Arc<TrackerList>, ListSource)>,
}

impl Default for SharedTrackerList {
    /// Same as [`SharedTrackerList::bundled`].
    fn default() -> Self {
        Self::bundled()
    }
}

impl SharedTrackerList {
    /// Start with the bundled list.
    ///
    /// Returns the holder.
    pub fn bundled() -> Self {
        Self { current: RwLock::new((TrackerList::bundled(), ListSource::Bundled)) }
    }

    /// The list in use and its source.
    ///
    /// Returns a shared handle to the list.
    pub fn current(&self) -> (Arc<TrackerList>, ListSource) {
        let guard = self.current.read().unwrap_or_else(|poisoned| poisoned.into_inner());
        (Arc::clone(&guard.0), guard.1)
    }

    /// Use a downloaded list when it is newer than the bundled one.
    ///
    /// Input: the downloaded list. A list whose revision is not greater
    /// than the bundled list's (an old cache after an app update) is
    /// ignored and the bundled list is used instead. Returns the source now
    /// in use.
    pub fn offer_downloaded(&self, list: Arc<TrackerList>) -> ListSource {
        let bundled = TrackerList::bundled();
        let (list, source) = if list.revision() > bundled.revision() {
            (list, ListSource::Downloaded)
        } else {
            (bundled, ListSource::Bundled)
        };
        let mut guard = self.current.write().unwrap_or_else(|poisoned| poisoned.into_inner());
        *guard = (list, source);
        source
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A one-vendor list with the given revision.
    ///
    /// Input: the revision. Returns the list.
    fn list(revision: u64) -> Arc<TrackerList> {
        let text =
            format!("shide-tracker-list 1\nrevision {revision}\nupdated 2027-01-01\nvendor V\nmatch v.example\n");
        Arc::new(TrackerList::parse(&text).unwrap())
    }

    #[test]
    fn only_lists_newer_than_the_bundled_one_are_used() {
        let shared = SharedTrackerList::bundled();
        assert_eq!(shared.current().1, ListSource::Bundled);
        let bundled = TrackerList::bundled().revision();
        assert_eq!(shared.offer_downloaded(list(bundled)), ListSource::Bundled, "same revision");
        assert_eq!(shared.offer_downloaded(list(bundled - 1)), ListSource::Bundled, "older cache");
        assert_eq!(shared.offer_downloaded(list(bundled + 1)), ListSource::Downloaded);
        assert_eq!(shared.current().0.revision(), bundled + 1);
    }
}
