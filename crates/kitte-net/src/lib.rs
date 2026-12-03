//! Outgoing HTTPS for Kitte's own lookups (sender logos, the tracker list).
//!
//! Mail sync has its own connections; this crate is only for the small
//! GETs the app makes on its own, all under the same rules: `https:` only,
//! public hosts only, one hop per call, a size cap per request, a generic
//! user agent, no cookies, no `Referer`, no credentials, no proxy.

pub mod http;

pub use http::{check_url_shape, is_public, HttpError, HttpGet, HttpReply, HttpRequest, UreqHttp};
