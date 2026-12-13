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
//! (not an IP literal) are allowed. `ureq` resolves the name again when it
//! connects; that lookup goes through [`PublicOnlyResolver`], which drops
//! every non-public address and fails when none is left, so the address
//! connected to is always one that passed [`is_public`], even when a DNS
//! server answers differently the second time (DNS rebinding). TLS still
//! verifies the certificate against the host name. The early check remains
//! for its clearer error.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, ToSocketAddrs};
use std::time::Duration;

use ureq::config::Config;
use ureq::http::Uri;
use ureq::unversioned::resolver::{DefaultResolver, ResolvedSocketAddrs, Resolver};
use ureq::unversioned::transport::{DefaultConnector, NextTimeout};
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
        let config = ureq::Agent::config_builder()
            .https_only(true)
            .max_redirects(0)
            .timeout_global(Some(REQUEST_TIMEOUT))
            .http_status_as_error(false)
            .user_agent(USER_AGENT)
            .proxy(None)
            .tls_config(ureq::tls::TlsConfig::builder().root_certs(ureq::tls::RootCerts::PlatformVerifier).build())
            .build();
        Self { agent: public_agent(config) }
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

/// Build an agent that connects only to public addresses.
///
/// Input: the agent's configuration. Returns an agent using ureq's default
/// connector (TCP, then rustls verifying against the URL's host name) and
/// [`PublicOnlyResolver`] for every lookup it makes.
pub(crate) fn public_agent(config: Config) -> ureq::Agent {
    ureq::Agent::with_parts(config, DefaultConnector::new(), PublicOnlyResolver::default())
}

/// The resolver `ureq` uses to connect: ureq's default lookup, keeping only
/// public addresses.
#[derive(Debug, Default)]
pub(crate) struct PublicOnlyResolver {
    /// The lookup whose answers are filtered.
    inner: DefaultResolver,
}

impl Resolver for PublicOnlyResolver {
    /// Resolve the URI's host and drop every non-public address.
    ///
    /// Inputs: the URI, the agent configuration and the time left. Returns
    /// the public addresses, or an error when the lookup fails or yields
    /// only non-public ones.
    fn resolve(&self, uri: &Uri, config: &Config, timeout: NextTimeout) -> Result<ResolvedSocketAddrs, ureq::Error> {
        let resolved = self.inner.resolve(uri, config, timeout)?;
        keep_public(resolved.iter().copied(), self.empty()).ok_or_else(|| {
            let host = uri.host().unwrap_or_default();
            ureq::Error::Io(std::io::Error::new(
                std::io::ErrorKind::PermissionDenied,
                format!("{host} has no public address"),
            ))
        })
    }
}

/// Keep the public addresses of a lookup.
///
/// Inputs: the resolved addresses and an empty list to fill. Returns the
/// list holding, in order, every address that passes [`is_public`], or
/// `None` when there is none.
fn keep_public(
    resolved: impl IntoIterator<Item = SocketAddr>,
    mut kept: ResolvedSocketAddrs,
) -> Option<ResolvedSocketAddrs> {
    for address in resolved {
        if is_public(address.ip()) {
            kept.push(address);
        }
    }
    (!kept.is_empty()).then_some(kept)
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

/// A URL that passed [`check_url_shape`], as written back by the URL parser.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlainHttpsUrl {
    /// The whole URL, normalized (lower-case scheme and host, `:443`
    /// dropped, spaces and other unsafe characters percent-encoded).
    pub url: String,
    /// Its host name, lower-case (international names in their `xn--` form).
    pub host: String,
}

/// Parse a URL from text and check the parts that need no lookup.
///
/// Input: the text of the URL. Returns the normalized URL and its host when
/// it parses and passes [`check_url_shape`] (`https`, default port, no
/// credentials, a host name); otherwise [`HttpError::Refused`]. Nothing is
/// resolved or contacted.
pub fn plain_https_url(text: &str) -> Result<PlainHttpsUrl, HttpError> {
    let parsed = Url::parse(text).map_err(|e| HttpError::Refused(format!("{text}: {e}")))?;
    let host = check_url_shape(&parsed)?.to_lowercase();
    Ok(PlainHttpsUrl { url: parsed.into(), host })
}

/// Whether an address is on the public internet.
///
/// Input: the address. For IPv4 returns false for the special-purpose
/// ranges of the IANA registry: "this network" (0.0.0.0/8), private (10/8,
/// 172.16/12, 192.168/16), shared carrier-grade NAT (100.64/10), loopback,
/// link-local (169.254/16), IETF protocol assignments (192.0.0.0/24),
/// documentation (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24), the
/// deprecated 6to4 relay anycast (192.88.99.0/24), benchmarking
/// (198.18.0.0/15), multicast, reserved (240/4) and broadcast. An IPv6
/// address must be global unicast (2000::/3), which leaves out unspecified,
/// loopback, IPv4-compatible, discard (100::/64), local-use NAT64
/// (64:ff9b:1::/48), SRv6 (5f00::/16), unique-local, link-local, site-local
/// and multicast addresses, and must not be in IETF protocol assignments
/// (2001::/23, Teredo included), documentation (2001:db8::/32, 3fff::/20).
/// Forms that carry an IPv4 address are judged by that address:
/// IPv4-mapped `::ffff:a.b.c.d`, NAT64 `64:ff9b::a.b.c.d` (on IPv6-only
/// networks every IPv4 host is reached this way) and 6to4 `2002:aabb:ccdd::`.
/// True otherwise.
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
    let [a, b, c, _] = ip.octets();
    let private = a == 0
        || a == 10
        || a == 127
        || (a == 100 && (64..128).contains(&b))
        || (a == 169 && b == 254)
        || (a == 172 && (16..32).contains(&b))
        || (a == 192 && b == 168)
        || (a == 192 && b == 0 && (c == 0 || c == 2))
        || (a == 192 && b == 88 && c == 99)
        || (a == 198 && (b == 18 || b == 19))
        || (a == 198 && b == 51 && c == 100)
        || (a == 203 && b == 0 && c == 113)
        || a >= 224;
    !private
}

/// [`is_public`] for IPv6.
///
/// Input: the address. Returns whether it is public.
fn is_public_v6(ip: Ipv6Addr) -> bool {
    let segments = ip.segments();
    let embedded = |high: u16, low: u16| Ipv4Addr::new((high >> 8) as u8, high as u8, (low >> 8) as u8, low as u8);
    let mapped = segments[..5] == [0; 5] && segments[5] == 0xFFFF;
    let nat64 = segments[..6] == [0x64, 0xFF9B, 0, 0, 0, 0];
    if mapped || nat64 {
        return is_public_v4(embedded(segments[6], segments[7]));
    }
    if segments[0] == 0x2002 {
        // 6to4: the IPv4 address of the site follows the prefix.
        return is_public_v4(embedded(segments[1], segments[2]));
    }
    let global_unicast = segments[0] & 0xE000 == 0x2000;
    let protocol_assignments = segments[0] == 0x2001 && segments[1] & 0xFE00 == 0;
    let documentation =
        (segments[0] == 0x2001 && segments[1] == 0x0DB8) || (segments[0] == 0x3FFF && segments[1] & 0xF000 == 0);
    global_unicast && !protocol_assignments && !documentation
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
            "::ffff:8.8.8.8",
            "64:ff9b::808:808",
        ] {
            assert!(is_public(ip(text)), "{text}");
        }
    }

    /// Every special-purpose range of the IANA IPv4 and IPv6 registries (and
    /// the rest of the IPv6 space outside global unicast 2000::/3), with an
    /// address just inside it, which is refused, and one just outside it,
    /// which is public.
    #[test]
    fn special_purpose_ranges_are_refused_at_their_edges() {
        let ranges: &[(&str, &str, &str)] = &[
            // (range, just inside, just outside)
            ("0.0.0.0/8 this network", "0.255.255.255", "1.0.0.0"),
            ("10.0.0.0/8 private", "10.255.255.255", "11.0.0.0"),
            ("100.64.0.0/10 shared CGN", "100.64.0.0", "100.63.255.255"),
            ("100.64.0.0/10 shared CGN, top", "100.127.255.255", "100.128.0.0"),
            ("127.0.0.0/8 loopback", "127.255.255.255", "128.0.0.0"),
            ("169.254.0.0/16 link-local", "169.254.0.0", "169.253.255.255"),
            ("172.16.0.0/12 private", "172.31.255.255", "172.32.0.0"),
            ("192.0.0.0/24 IETF protocol assignments", "192.0.0.255", "192.0.1.0"),
            ("192.0.2.0/24 TEST-NET-1", "192.0.2.0", "192.0.1.255"),
            ("192.0.2.0/24 TEST-NET-1, top", "192.0.2.255", "192.0.3.0"),
            ("192.88.99.0/24 6to4 relay anycast", "192.88.99.1", "192.88.100.0"),
            ("192.168.0.0/16 private", "192.168.255.255", "192.169.0.0"),
            ("198.18.0.0/15 benchmarking", "198.18.0.0", "198.17.255.255"),
            ("198.18.0.0/15 benchmarking, top", "198.19.255.255", "198.20.0.0"),
            ("198.51.100.0/24 TEST-NET-2", "198.51.100.255", "198.51.101.0"),
            ("203.0.113.0/24 TEST-NET-3", "203.0.113.0", "203.0.112.255"),
            ("224.0.0.0/4 multicast", "224.0.0.0", "223.255.255.255"),
            ("240.0.0.0/4 reserved", "240.0.0.0", "223.255.255.255"),
            ("255.255.255.255 broadcast", "255.255.255.255", "8.8.8.8"),
            ("::/128 unspecified", "::", "2000::"),
            ("::1/128 loopback", "::1", "2000::1"),
            ("::/96 IPv4-compatible (deprecated)", "::808:808", "2000::808:808"),
            ("::ffff:0:0/96 mapped, private IPv4", "::ffff:10.0.0.1", "::ffff:8.8.8.8"),
            ("::ffff:0:0/96 mapped, TEST-NET IPv4", "::ffff:192.0.2.1", "::ffff:192.0.3.1"),
            ("::ffff:0:0:0/96 IPv4-translated", "::ffff:0:808:808", "2000::808:808"),
            ("64:ff9b::/96 NAT64, private IPv4", "64:ff9b::a00:1", "64:ff9b::808:808"),
            ("64:ff9b::/96 NAT64, benchmarking IPv4", "64:ff9b::c612:1", "64:ff9b::c614:1"),
            ("64:ff9b:1::/48 local-use NAT64", "64:ff9b:1::808:808", "64:ff9b::808:808"),
            ("100::/64 discard-only", "100::1", "2000::1"),
            ("100:0:0:1::/64 dummy prefix", "100:0:0:1::1", "2000::1"),
            ("2001::/23 IETF protocol assignments", "2001:1ff:ffff::1", "2001:200::1"),
            ("2001::/32 Teredo", "2001:0:4136:e378:8000:63bf:3fff:fdd2", "2001:200::1"),
            ("2001:2::/48 benchmarking", "2001:2::1", "2001:200::1"),
            ("2001:db8::/32 documentation", "2001:db8::1", "2001:db9::1"),
            ("2001:db8::/32 documentation, bottom", "2001:db8::", "2001:db7:ffff:ffff:ffff:ffff:ffff:ffff"),
            ("2002::/16 6to4 of a private IPv4", "2002:a00:1::1", "2002:808:808::1"),
            ("2002::/16 6to4 of a TEST-NET IPv4", "2002:cb00:7101::1", "2002:cb00:7201::1"),
            ("3fff::/20 documentation", "3fff:fff::1", "3fff:1000::1"),
            ("4000::/3 and up, not global unicast", "4000::1", "3fff:1000::1"),
            ("5f00::/16 SRv6 SIDs", "5f00::1", "2a00::1"),
            ("fc00::/7 unique-local", "fdff::1", "2a00::1"),
            ("fe80::/10 link-local", "febf::1", "2a00::1"),
            ("fec0::/10 site-local (deprecated)", "fec0::1", "2a00::1"),
            ("ff00::/8 multicast", "ff02::1", "2a00::1"),
            ("1fff::/16 below global unicast", "1fff:ffff::1", "2000::1"),
        ];
        for (range, inside, outside) in ranges {
            assert!(!is_public(ip(inside)), "{range}: {inside} must be refused");
            assert!(is_public(ip(outside)), "{range}: {outside} must pass");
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
    fn plain_urls_are_normalized_with_their_host() {
        assert_eq!(
            plain_https_url("HTTPS://News.Example.COM:443/u?id=1"),
            Ok(PlainHttpsUrl { url: "https://news.example.com/u?id=1".into(), host: "news.example.com".into() })
        );
        for refused in ["http://example.com/a", "https://10.0.0.1/a", "https://a@example.com/", "not a url"] {
            assert!(matches!(plain_https_url(refused), Err(HttpError::Refused(_))), "{refused}");
        }
    }

    /// Parse a socket address literal.
    ///
    /// Input: the text. Returns the address.
    fn socket(text: &str) -> SocketAddr {
        text.parse().unwrap()
    }

    #[test]
    fn resolver_keeps_only_public_addresses() {
        let empty = PublicOnlyResolver::default().empty();
        let mixed = [socket("10.0.0.1:443"), socket("8.8.8.8:443"), socket("[::1]:443")];
        let kept = keep_public(mixed, empty.clone()).expect("one public address");
        assert_eq!(&kept[..], &[socket("8.8.8.8:443")]);
        assert!(keep_public([socket("127.0.0.1:443"), socket("[fd00::1]:443")], empty.clone()).is_none());
        assert!(keep_public([], empty).is_none());
    }

    #[test]
    fn agent_connects_to_no_local_address_even_without_the_early_check() {
        let config = ureq::Agent::config_builder().proxy(None).build();
        let error = public_agent(config).get("https://localhost/favicon.ico").call().unwrap_err();
        assert!(error.to_string().contains("localhost has no public address"), "{error}");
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
