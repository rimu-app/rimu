//! Pure rendering for Shide: no I/O.
//!
//! * [`render_html`] sanitizes incoming HTML mail into a CSP-wrapped document.
//! * [`render_plain_text`] wraps a plain-text body safely.
//! * [`markdown_to_email`] and [`markdown_preview`] render outgoing Markdown.
//! * [`TrackerList`] holds known email trackers ([`trackers`]).
//! * [`clean_link`] strips tracking parameters from a clicked link.

mod document;
mod images;
mod links;
mod markdown;
mod remote;
mod sanitize;
mod scheme;
pub mod trackers;
mod url;

pub use document::{csp_for, render_plain_text, BASE_STYLE, CSP_ALLOW, CSP_BLOCK};
pub use links::{clean_link, CleanedLink, TRACKING_PARAMETERS, TRACKING_PARAMETER_PREFIXES};
pub use markdown::{markdown_preview, markdown_to_email, EmailBody};
pub use sanitize::{render_html, BlockedTracker, ContentPolicy, RemoteContent, RenderedHtml};
pub use scheme::ColorSupport;
pub use trackers::{ListError, ListSource, SharedTrackerList, TrackerList};
pub use url::CID_SCHEME;
