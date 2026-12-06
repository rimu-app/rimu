//! One streamed HTTPS GET for large files, with the same destination checks
//! as [`crate::http`].
//!
//! [`UreqDownload`] makes exactly one request and does not follow
//! redirects: the caller follows them (their `Location` is returned as an
//! absolute URL), so its hop limit is testable. A 200 or 206 body is handed
//! to a [`DownloadSink`] in chunks instead of being held in memory, and a
//! request can start from a byte offset (`Range`) to continue a file.
//! Nothing about the user is sent: a generic user agent, no cookies, no
//! `Referer`, no credentials, no proxy.

use std::io::Read;
use std::time::Duration;

use url::Url;

use crate::http::{check_destination, public_agent, HttpError, USER_AGENT};

/// Time allowed to connect.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
/// Time allowed between sending the request and the reply's headers.
const RESPONSE_TIMEOUT: Duration = Duration::from_secs(30);
/// Time allowed for one body. A slower transfer ends as a network error and
/// the caller continues it from the bytes it has.
const BODY_TIMEOUT: Duration = Duration::from_secs(30 * 60);
/// Bytes read per chunk.
const CHUNK: usize = 64 * 1024;

/// What one streamed GET answered.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DownloadReply {
    /// The status code.
    pub status: u16,
    /// The `Location` header resolved against the request URL, if any.
    pub location: Option<String>,
}

/// Receives the body of a 200 or 206 reply.
pub trait DownloadSink {
    /// Called once before the first chunk.
    ///
    /// Input: whether the body continues from the requested offset (206) or
    /// starts at the first byte (200). Returns an error to stop.
    fn begin(&mut self, resumed: bool) -> std::io::Result<()>;

    /// Called for each chunk, in order.
    ///
    /// Input: the bytes. Returns an error to stop the transfer.
    fn write(&mut self, chunk: &[u8]) -> std::io::Result<()>;
}

/// Streamed GETs over `ureq` with rustls and the platform's certificate
/// verifier.
pub struct UreqDownload {
    /// The configured agent.
    agent: ureq::Agent,
}

impl UreqDownload {
    /// Build the client.
    ///
    /// Returns a client that never follows redirects, allows 15 seconds to
    /// connect, 30 for the reply to start and 30 minutes for a body, reports
    /// every status as a reply, sends a generic user agent, uses no proxy
    /// and keeps no cookies.
    pub fn new() -> Self {
        let config = ureq::Agent::config_builder()
            .https_only(true)
            .max_redirects(0)
            .timeout_connect(Some(CONNECT_TIMEOUT))
            .timeout_recv_response(Some(RESPONSE_TIMEOUT))
            .timeout_recv_body(Some(BODY_TIMEOUT))
            .http_status_as_error(false)
            .user_agent(USER_AGENT)
            .proxy(None)
            .tls_config(ureq::tls::TlsConfig::builder().root_certs(ureq::tls::RootCerts::PlatformVerifier).build())
            .build();
        Self { agent: public_agent(config) }
    }

    /// Check the URL and its addresses, then GET it once, streaming the body.
    ///
    /// Inputs: the absolute URL, the byte to start from (sent as
    /// `Range: bytes=<offset>-` when above zero) and the sink for a 200 or
    /// 206 body. Returns the status and redirect target; an error when the
    /// URL is refused, the request fails, or the sink stops the transfer
    /// (its error text is in [`HttpError::Network`]).
    pub fn get(&self, url: &str, offset: u64, sink: &mut dyn DownloadSink) -> Result<DownloadReply, HttpError> {
        check_destination(url)?;
        let mut call = self.agent.get(url).header("Accept", "*/*");
        if offset > 0 {
            call = call.header("Range", format!("bytes={offset}-"));
        }
        let mut response = call.call().map_err(|e| HttpError::Network(e.to_string()))?;
        let status = response.status().as_u16();
        let location = response
            .headers()
            .get("location")
            .and_then(|value| value.to_str().ok())
            .and_then(|value| resolve_location(url, value));
        if status != 200 && status != 206 {
            return Ok(DownloadReply { status, location });
        }
        sink.begin(status == 206).map_err(|e| HttpError::Network(e.to_string()))?;
        let mut reader = response.body_mut().with_config().limit(u64::MAX).reader();
        let mut buffer = vec![0u8; CHUNK];
        loop {
            let read = reader.read(&mut buffer).map_err(|e| HttpError::Network(e.to_string()))?;
            if read == 0 {
                break;
            }
            sink.write(&buffer[..read]).map_err(|e| HttpError::Network(e.to_string()))?;
        }
        Ok(DownloadReply { status, location })
    }
}

impl Default for UreqDownload {
    /// Same as [`UreqDownload::new`].
    fn default() -> Self {
        Self::new()
    }
}

/// Turn a `Location` header into an absolute URL.
///
/// Inputs: the URL that was requested and the header's value (absolute, or
/// relative to the request). Returns the absolute URL, or `None` when the
/// two do not form one.
pub fn resolve_location(request_url: &str, location: &str) -> Option<String> {
    let base = Url::parse(request_url).ok()?;
    base.join(location).ok().map(String::from)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A sink that must never be reached.
    struct Unused;

    impl DownloadSink for Unused {
        fn begin(&mut self, _resumed: bool) -> std::io::Result<()> {
            panic!("no body expected");
        }

        fn write(&mut self, _chunk: &[u8]) -> std::io::Result<()> {
            panic!("no body expected");
        }
    }

    /// Relative and absolute redirect targets become absolute URLs.
    #[test]
    fn locations_are_resolved_against_the_request() {
        let request = "https://hub.example/org/model/resolve/abc/config.json";
        assert_eq!(
            resolve_location(request, "/api/cache/abc/config.json?x=1").as_deref(),
            Some("https://hub.example/api/cache/abc/config.json?x=1")
        );
        assert_eq!(resolve_location(request, "https://cdn.example/blob").as_deref(), Some("https://cdn.example/blob"));
        assert_eq!(resolve_location("not a url", "/x"), None);
    }

    /// URLs the client must not fetch are refused before any request.
    #[test]
    fn refuses_urls_that_are_not_public_https() {
        let client = UreqDownload::new();
        for url in [
            "http://example.org/file",
            "https://127.0.0.1/file",
            "https://example.org:8443/file",
            "https://u:p@example.org/f",
        ] {
            let result = client.get(url, 0, &mut Unused);
            assert!(matches!(result, Err(HttpError::Refused(_))), "{url}: {result:?}");
        }
    }
}
