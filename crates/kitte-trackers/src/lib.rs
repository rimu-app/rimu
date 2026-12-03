//! Keeping the known-tracker list current.
//!
//! The list format, the bundled copy and the matching live in
//! `kitte-render` (pure); the store keeps the downloaded copy. This crate
//! adds the network side: at most once a day, [`Refresher::refresh`]
//! fetches the list from the configured URL ([`config`]), validates it
//! fully, stores it and swaps it into the shared holder that renders read.
//! A failure never affects reading mail: the list in use stays as it was.
//! See "Tracker list" in `docs/architecture.md`.
//!
//! - [`config`]: the list URL (unset until the repository is public) and
//!   its override.
//! - [`refresh`]: the check, its outcomes and the list information.
//! - [`dates`]: the list's `YYYY-MM-DD` date as a time.

pub mod config;
pub mod dates;
pub mod refresh;

pub use config::{configured_url, TRACKER_LIST_URL, URL_OVERRIDE_ENV};
pub use refresh::{info, Refresh, Refresher, TrackerListInfo, CHECK_INTERVAL_SECS};
