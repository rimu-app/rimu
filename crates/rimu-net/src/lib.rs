//! Outgoing HTTPS for Rimu's own lookups (sender logos, the tracker list),
//! downloads (the search model) and one-click unsubscribe requests.
//!
//! Mail sync has its own connections; this crate is only for the requests
//! the app makes on its own, all under the same rules: `https:` only, public
//! hosts only, one hop per call, a generic user agent, no cookies, no
//! `Referer`, no credentials, no proxy. [`http`] is for small replies held
//! in memory, with a size cap per request; [`download`] streams a large
//! file to the caller and can continue one from a byte offset; [`follow`]
//! follows redirects hop by hop, each checked like the first; [`post`]
//! sends the one-click unsubscribe POST of RFC 8058.

pub mod download;
pub mod follow;
pub mod http;
pub mod post;

pub use download::{resolve_location, DownloadReply, DownloadSink, UreqDownload};
pub use follow::get_following;
pub use http::{
    check_url_shape, is_public, plain_https_url, HttpError, HttpGet, HttpReply, HttpRequest, PlainHttpsUrl, UreqHttp,
};
pub use post::{OneClickPost, PostError, UreqOneClick, ONE_CLICK_BODY, ONE_CLICK_CONTENT_TYPE};
