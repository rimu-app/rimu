//! One HTTPS GET at a time, with destination checks.
//!
//! [`HttpGet`] makes exactly one request and does not follow redirects;
//! callers follow them themselves so their rules (hop limit, HTTPS only) are
//! testable. The real client, [`UreqHttp`], sends nothing about the user: a
//! generic user agent, the caller's `Accept`, optional conditional-request
//! validators, no cookies, no `Referer`, no credentials, no proxy.
//!
//! Before each request the host is resolved and the request is refused when
//! any of its addresses is not public (loopback, private, link-local and so
//! on; see [`is_public`]), so a hostile record cannot point the app at the
//! local network. Only `https:` URLs on the default port with a host name
//! (not an IP literal) are allowed. Known gap: `ureq` resolves the name again
//! when it connects, so a DNS server that answers differently the second
//! time (DNS rebinding) is not stopped. The exposure is a GET with no
//! credentials whose reply is only ever used as data by the caller.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, ToSocketAddrs};
use std::time::Duration;

use url::{Host, Url};

/// Time allowed for one request, connecting and reading included.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(5);
/// The user agent sent: generic, naming neither the app nor its version.
pub(crate) const USER_AGENT: &str = "Mozilla/5.0 (compatible)";

/// One GET to make.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HttpRequest {
    /// The absolute URL.
    pub url: String,
    /// The `Accept` header, e.g. `image/*` or `text/plain`.
    pub accept: String,
    /// Largest body accepted, in bytes; a larger one is [`HttpError::TooLarge`].
    pub max_bytes: usize,
    /// Sent as `If-None-Match` when present.
    pub if_none_match: Option<String>,
    /// Sent as `If-Modified-Since` when present.
    pub if_modified_since: Option<String>,
}

impl HttpRequest {
    /// A plain GET without validators.
    ///
    /// Inputs: the URL, the `Accept` value and the body size limit. Returns
    /// the request.
    pub fn new(url: &str, accept: &str, max_bytes: usize) -> Self {
        Self {
            url: url.to_string(),
            accept: accept.to_string(),
            max_bytes,
            if_none_match: None,
            if_modified_since: None,
        }
    }
}

/// One HTTP response, without following redirects.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct HttpReply {
    /// The status code.
    pub status: u16,
    /// The `Location` header, if any.
    pub location: Option<String>,
    /// The `Content-Type` header, if any.
    pub content_type: Option<String>,
    /// The `ETag` header, if any.
    pub etag: Option<String>,
    /// The `Last-Modified` header, if any.
    pub last_modified: Option<String>,
    /// The body of a 2xx reply (at most the request's limit); empty otherwise.
    pub body: Vec<u8>,
}

/// Why a request gave no reply.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum HttpError {
    /// The URL is not allowed: not `https:`, an IP literal, another port,
    /// credentials in the URL, or a host with a non-public address.
    #[error("refused: {0}")]
    Refused(String),
    /// The body is larger than the request allows.
    #[error("the reply is larger than allowed")]
    TooLarge,
    /// The request failed: DNS, connection, TLS, timeout.
    #[error("request failed: {0}")]
    Network(String),
}

/// Fetches one URL, one hop.
pub trait HttpGet: Send + Sync {
    /// GET a URL without following redirects.
    ///
    /// Input: the request. Returns the reply, or why there is none.
    fn get(&self, request: &HttpRequest) -> Result<HttpReply, HttpError>;
}

/// [`HttpGet`] over `ureq` with rustls and the platform's certificate
/// verifier.
pub struct UreqHttp {
    /// The configured agent.
    agent: ureq::Agent,
}

impl UreqHttp {
    /// Build the client.
    ///
    /// Returns a client that never follows redirects, gives up after 5
    /// seconds, reports every status as a reply, sends a generic user agent,
    /// uses no proxy and keeps no cookies.
    pub fn new() -> Self {
        let agent: ureq::Agent = ureq::Agent::config_builder()
            .https_only(true)
            .max_redirects(0)
            .timeout_global(Some(REQUEST_TIMEOUT))
            .http_status_as_error(false)
            .user_agent(USER_AGENT)
            .proxy(None)
            .tls_config(ureq::tls::TlsConfig::builder().root_certs(ureq::tls::RootCerts::PlatformVerifier).build())
            .build()
            .into();
        Self { agent }
    }
}

impl Default for UreqHttp {
    /// Same as [`UreqHttp::new`].
    fn default() -> Self {
        Self::new()
    }
}

impl HttpGet for UreqHttp {
    /// Check the URL and its addresses, then GET it once.
    ///
    /// Input: the request. Returns the reply (body read only for a 2xx,
    /// refused early when `Content-Length` is over the limit), or an error.
    fn get(&self, request: &HttpRequest) -> Result<HttpReply, HttpError> {
        check_destination(&request.url)?;
        let mut call = self.agent.get(&request.url).header("Accept", &request.accept);
        if let Some(etag) = &request.if_none_match {
            call = call.header("If-None-Match", etag);
        }
        if let Some(date) = &request.if_modified_since {
            call = call.header("If-Modified-Since", date);
        }
        let mut response = call.call().map_err(|e| HttpError::Network(e.to_string()))?;
        let status = response.status().as_u16();
        let header = |name: &str| response.headers().get(name).and_then(|v| v.to_str().ok()).map(str::to_string);
        let location = header("location");
        let content_type = header("content-type");
        let etag = header("etag");
        let last_modified = header("last-modified");
        let declared = header("content-length").and_then(|v| v.trim().parse::<u64>().ok());
        let reply = HttpReply { status, location, content_type, etag, last_modified, body: Vec::new() };
        if !(200..300).contains(&status) {
            return Ok(reply);
        }
        let limit = request.max_bytes as u64;
        if declared.is_some_and(|length| length > limit) {
            return Err(HttpError::TooLarge);
        }
        let body = response.body_mut().with_config().limit(limit).read_to_vec().map_err(|e| match e {
            ureq::Error::BodyExceedsLimit(_) => HttpError::TooLarge,
            other => HttpError::Network(other.to_string()),
        })?;
        Ok(HttpReply { body, ..reply })
    }
}

/// Refuse URLs the client must not fetch.
///
/// Input: the URL. Accepts only `https:` on the default port, without
/// credentials, with a host name whose every resolved address is public.
/// Returns `Ok(())`, [`HttpError::Refused`], or [`HttpError::Network`] when
/// the name does not resolve.
pub(crate) fn check_destination(url: &str) -> Result<(), HttpError> {
    let parsed = Url::parse(url).map_err(|e| HttpError::Refused(format!("{url}: {e}")))?;
    let host = check_url_shape(&parsed)?;
    let addresses = (host.as_str(), 443).to_socket_addrs().map_err(|e| HttpError::Network(format!("{host}: {e}")))?;
    let mut any = false;
    for address in addresses {
        any = true;
        if !is_public(address.ip()) {
            return Err(HttpError::Refused(format!("{host} resolves to the non-public address {}", address.ip())));
        }
    }
    if any {
        Ok(())
    } else {
        Err(HttpError::Network(format!("{host} has no address")))
    }
}

/// Check the parts of a URL that need no lookup.
///
/// Input: the parsed URL. Returns its host name when the scheme is `https`,
/// the port is the default one, there are no credentials and the host is a
/// name rather than an IP literal; otherwise [`HttpError::Refused`].
pub fn check_url_shape(url: &Url) -> Result<String, HttpError> {
    let refuse = |why: &str| Err(HttpError::Refused(format!("{url}: {why}")));
    if url.scheme() != "https" {
        return refuse("not https");
    }
    if url.port().is_some() {
        return refuse("not the default port");
    }
    if !url.username().is_empty() || url.password().is_some() {
        return refuse("credentials in the URL");
    }
    match url.host() {
        Some(Host::Domain(name)) => Ok(name.to_string()),
        Some(Host::Ipv4(_) | Host::Ipv6(_)) => refuse("IP address instead of a host name"),
        None => refuse("no host"),
    }
}

/// Whether an address is on the public internet.
///
/// Input: the address. Returns false for unspecified, "this network"
/// (0.0.0.0/8), loopback, private (10/8, 172.16/12, 192.168/16), shared
/// carrier-grade NAT (100.64/10), link-local (169.254/16, fe80::/10),
/// reserved and broadcast (240/4), multicast, unique-local (fc00::/7)
/// addresses, and for IPv6 forms that embed such an IPv4 address
/// (IPv4-mapped `::ffff:a.b.c.d`, IPv4-compatible `::a.b.c.d`, NAT64
/// `64:ff9b::a.b.c.d`). True otherwise.
pub fn is_public(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_public_v4(v4),
        IpAddr::V6(v6) => is_public_v6(v6),
    }
}

/// [`is_public`] for IPv4.
///
/// Input: the address. Returns whether it is public.
fn is_public_v4(ip: Ipv4Addr) -> bool {
    let [a, b, _, _] = ip.octets();
    let private = a == 0
        || a == 10
        || a == 127
        || (a == 100 && (64..128).contains(&b))
        || (a == 169 && b == 254)
        || (a == 172 && (16..32).contains(&b))
        || (a == 192 && b == 168)
        || a >= 224;
    !private
}

/// [`is_public`] for IPv6.
///
/// Input: the address. Returns whether it is public.
fn is_public_v6(ip: Ipv6Addr) -> bool {
    let segments = ip.segments();
    if ip.is_unspecified() || ip.is_loopback() {
        return false;
    }
    if segments[0] & 0xFFC0 == 0xFE80 || segments[0] & 0xFE00 == 0xFC00 || segments[0] & 0xFF00 == 0xFF00 {
        return false;
    }
    let embedded = |high: u16, low: u16| Ipv4Addr::new((high >> 8) as u8, high as u8, (low >> 8) as u8, low as u8);
    let mapped = segments[..5] == [0; 5] && segments[5] == 0xFFFF;
    let compatible = segments[..6] == [0; 6];
    let nat64 = segments[..6] == [0x64, 0xFF9B, 0, 0, 0, 0];
    if mapped || compatible || nat64 {
        return is_public_v4(embedded(segments[6], segments[7]));
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Parse an address literal.
    ///
    /// Input: the text. Returns the address.
    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    #[test]
    fn non_public_addresses_are_recognised() {
        for text in [
            "0.0.0.0",
            "0.1.2.3",
            "127.0.0.1",
            "10.1.2.3",
            "172.16.0.1",
            "172.31.255.255",
            "192.168.1.1",
            "100.64.0.1",
            "100.127.255.255",
            "169.254.169.254",
            "224.0.0.1",
            "255.255.255.255",
            "240.0.0.1",
            "::",
            "::1",
            "fe80::1",
            "febf::1",
            "fc00::1",
            "fd12:3456::1",
            "ff02::1",
            "::ffff:127.0.0.1",
            "::ffff:10.0.0.1",
            "::192.168.0.1",
            "64:ff9b::a9fe:a9fe",
        ] {
            assert!(!is_public(ip(text)), "{text}");
        }
    }

    #[test]
    fn public_addresses_pass() {
        for text in [
            "1.1.1.1",
            "8.8.8.8",
            "100.63.255.255",
            "100.128.0.1",
            "172.15.255.255",
            "172.32.0.1",
            "192.169.0.1",
            "223.255.255.255",
            "2606:4700::1111",
            "2001:4860:4860::8888",
            "fec0::1",
            "::ffff:8.8.8.8",
            "64:ff9b::808:808",
        ] {
            assert!(is_public(ip(text)), "{text}");
        }
    }

    #[test]
    fn only_https_host_names_on_the_default_port() {
        let shape = |text: &str| check_url_shape(&Url::parse(text).unwrap());
        assert_eq!(shape("https://example.com/favicon.ico"), Ok("example.com".to_string()));
        assert_eq!(shape("https://example.com:443/a"), Ok("example.com".to_string()), "443 is the default");
        for refused in [
            "http://example.com/a",
            "ftp://example.com/a",
            "https://example.com:8443/a",
            "https://user:pw@example.com/a",
            "https://127.0.0.1/a",
            "https://[::1]/a",
        ] {
            assert!(matches!(shape(refused), Err(HttpError::Refused(_))), "{refused}");
        }
    }

    #[test]
    fn local_destinations_are_refused_before_any_request() {
        // "localhost" resolves without the network to loopback addresses.
        assert!(matches!(check_destination("https://localhost/favicon.ico"), Err(HttpError::Refused(_))));
        let request = HttpRequest::new("https://localhost/favicon.ico", "image/*", 1024);
        assert!(matches!(UreqHttp::new().get(&request), Err(HttpError::Refused(_))));
        assert!(matches!(check_destination("not a url"), Err(HttpError::Refused(_))));
    }
}
