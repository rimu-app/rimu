//! Known email trackers: Shide's list format, the bundled list, matching,
//! and the removal of tracker references from CSS.
//!
//! - [`parse`]: the file format (documented there) and its limits.
//! - [`list`]: the parsed list and URL matching.
//! - [`css`]: neutralising tracker URLs inside CSS text.
//! - [`shared`]: the list in use, shared by renders and the refresh.

pub(crate) mod css;
pub(crate) mod list;
pub(crate) mod parse;
pub(crate) mod shared;

pub use list::{TrackerList, BUNDLED_TRACKER_LIST};
pub use parse::{ListError, FORMAT_VERSION, MAX_LIST_BYTES, MAX_PATTERNS, MAX_VENDORS};
pub use shared::{ListSource, SharedTrackerList};
