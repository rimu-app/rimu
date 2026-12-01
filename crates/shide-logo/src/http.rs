//! Logo images over the shared one-hop HTTPS client (`shide-net`).
//!
//! [`LogoHttp`] is the narrow interface the lookup needs: a GET of one URL
//! with `Accept: image/*` and the logo size cap. The real client is
//! [`shide_net::UreqHttp`]; see that crate for what is sent and which
//! destinations are refused.

pub use shide_net::{HttpError, HttpReply, UreqHttp};
use shide_net::{HttpGet, HttpRequest};

/// Largest image accepted, in bytes.
pub const MAX_LOGO_BYTES: usize = 512 * 1024;
/// The `Accept` header of a logo request.
const ACCEPT_IMAGES: &str = "image/*";

/// Fetches one URL, one hop.
pub trait LogoHttp: Send + Sync {
    /// GET `url` without following redirects.
    ///
    /// Input: an absolute URL. Returns the reply, or why there is none.
    fn get(&self, url: &str) -> Result<HttpReply, HttpError>;
}

impl LogoHttp for UreqHttp {
    /// GET an image with `Accept: image/*` and a body of at most
    /// [`MAX_LOGO_BYTES`].
    ///
    /// Input: the URL. Returns the reply or the client's error.
    fn get(&self, url: &str) -> Result<HttpReply, HttpError> {
        HttpGet::get(self, &HttpRequest::new(url, ACCEPT_IMAGES, MAX_LOGO_BYTES))
    }
}
