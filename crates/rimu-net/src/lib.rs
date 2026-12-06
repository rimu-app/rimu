//! Outgoing HTTPS for Rimu's own lookups (sender logos, the tracker list)
//! and downloads (the search model).
//!
//! Mail sync has its own connections; this crate is only for the GETs the
//! app makes on its own, all under the same rules: `https:` only, public
//! hosts only, one hop per call, a generic user agent, no cookies, no
//! `Referer`, no credentials, no proxy. [`http`] is for small replies held
//! in memory, with a size cap per request; [`download`] streams a large
//! file to the caller and can continue one from a byte offset.

pub mod download;
pub mod http;

pub use download::{resolve_location, DownloadReply, DownloadSink, UreqDownload};
pub use http::{check_url_shape, is_public, HttpError, HttpGet, HttpReply, HttpRequest, UreqHttp};
