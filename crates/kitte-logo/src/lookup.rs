//! Finding a domain's logo: BIMI first, then the favicon.
//!
//! The domain is reduced to its organisational domain first (subdomains are
//! never looked up: see [`crate::domain::normalize_domain`]). The BIMI record
//! at `default._bimi.<domain>` is read and its `l=` SVG fetched. Without a
//! BIMI logo, `https://<domain>/favicon.ico` is tried. The home page's `<link rel="icon">` is not read: parsing
//! HTML from arbitrary sites is not small or safe enough for an avatar.

use url::Url;

use crate::bimi::{find_record, BimiRecord};
use crate::dns::{DnsError, TxtResolver};
use crate::domain::{candidates, normalize_domain};
use crate::http::{HttpError, LogoHttp, MAX_LOGO_BYTES};
use crate::Logo;
use kitte_store::LogoSource;

/// Redirects followed for one image.
const MAX_REDIRECTS: usize = 3;
/// Bytes of an SVG body searched for the `<svg` tag.
const SVG_SNIFF_BYTES: usize = 1024;
/// Content types accepted for a favicon.
const FAVICON_TYPES: &[&str] = &[
    "image/x-icon",
    "image/vnd.microsoft.icon",
    "image/png",
    "image/svg+xml",
    "image/gif",
    "image/jpeg",
    "image/webp",
];
/// The content type of a BIMI logo.
const SVG_TYPE: &str = "image/svg+xml";

/// What a lookup found.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// A logo.
    Found(Logo),
    /// The domain has no usable logo; safe to remember.
    Missing,
    /// DNS could not be reached, so the answer is unknown (offline); do not
    /// remember it.
    Unavailable,
}

/// Looks logos up with a DNS resolver and an HTTP client.
pub struct LogoFinder<R: TxtResolver, H: LogoHttp> {
    /// TXT lookups for BIMI records.
    pub(crate) resolver: R,
    /// One-hop GETs.
    pub(crate) http: H,
}

impl<R: TxtResolver, H: LogoHttp> LogoFinder<R, H> {
    /// Create a finder.
    ///
    /// Inputs: the resolver and the HTTP client. Returns the finder.
    pub fn new(resolver: R, http: H) -> Self {
        Self { resolver, http }
    }

    /// Find the logo of a domain.
    ///
    /// Inputs: the domain (normalised again; an invalid or personal-provider
    /// domain is [`Outcome::Missing`] without any query) and whether to skip
    /// BIMI and go straight to the favicon (the app asks for that when it
    /// could not draw the BIMI SVG). Returns the logo, [`Outcome::Missing`],
    /// or [`Outcome::Unavailable`] when the first BIMI DNS query could not
    /// be answered. HTTP failures are plain misses.
    pub fn find(&self, domain: &str, skip_bimi: bool) -> Outcome {
        let Some(domain) = normalize_domain(domain) else {
            return Outcome::Missing;
        };
        let candidates = candidates(&domain);
        if !skip_bimi {
            match self.bimi(&candidates) {
                Ok(Some(logo)) => return Outcome::Found(logo),
                Ok(None) => {}
                Err(DnsError::Unavailable(why)) => {
                    tracing::debug!("logo lookup for {domain}: DNS unavailable: {why}");
                    return Outcome::Unavailable;
                }
                Err(DnsError::NoRecords) => {}
            }
        }
        candidates
            .iter()
            .find_map(|candidate| self.image(&format!("https://{candidate}/favicon.ico"), FAVICON_TYPES))
            .map_or(Outcome::Missing, |(mime, bytes)| Outcome::Found(Logo { mime, bytes, source: LogoSource::Favicon }))
    }

    /// The BIMI step.
    ///
    /// Input: the candidate domains. Returns the logo of the first candidate
    /// with a BIMI record, `Ok(None)` when no candidate has a usable one, or
    /// the DNS error of the first candidate when it is
    /// [`DnsError::Unavailable`] (later candidates' DNS errors count as no
    /// record).
    fn bimi(&self, candidates: &[String]) -> Result<Option<Logo>, DnsError> {
        for (index, candidate) in candidates.iter().enumerate() {
            let records = match self.resolver.txt(&format!("default._bimi.{candidate}")) {
                Ok(records) => records,
                Err(DnsError::Unavailable(why)) if index == 0 => return Err(DnsError::Unavailable(why)),
                Err(DnsError::Unavailable(_) | DnsError::NoRecords) => continue,
            };
            let Some(record) = find_record(&records) else {
                continue;
            };
            return Ok(match record {
                BimiRecord::NoLogo => None,
                BimiRecord::Logo(url) => self
                    .image(&url, &[SVG_TYPE])
                    .filter(|(_, bytes)| looks_like_svg(bytes))
                    .map(|(mime, bytes)| Logo { mime, bytes, source: LogoSource::Bimi }),
            });
        }
        Ok(None)
    }

    /// Fetch an image, following up to [`MAX_REDIRECTS`] HTTPS redirects.
    ///
    /// Inputs: the URL and the accepted content types. A relative `Location`
    /// is resolved against the current URL; a redirect to anything but
    /// `https:` ends the fetch. Returns the content type (without
    /// parameters, lower-cased) and a non-empty body of at most
    /// [`MAX_LOGO_BYTES`] from a 2xx reply with an accepted type, or `None`.
    fn image(&self, url: &str, types: &[&str]) -> Option<(String, Vec<u8>)> {
        let mut current = Url::parse(url).ok()?;
        for _ in 0..=MAX_REDIRECTS {
            if current.scheme() != "https" {
                return None;
            }
            let reply = match self.http.get(current.as_str()) {
                Ok(reply) => reply,
                Err(error @ (HttpError::Refused(_) | HttpError::TooLarge | HttpError::Network(_))) => {
                    tracing::debug!("logo fetch {current}: {error}");
                    return None;
                }
            };
            match reply.status {
                301 | 302 | 303 | 307 | 308 => {
                    current = current.join(reply.location.as_deref()?).ok()?;
                }
                200..=299 => {
                    let mime = essence(reply.content_type.as_deref()?);
                    let acceptable =
                        types.contains(&mime.as_str()) && !reply.body.is_empty() && reply.body.len() <= MAX_LOGO_BYTES;
                    return acceptable.then_some((mime, reply.body));
                }
                // Open-ended: every other status (4xx, 5xx, 1xx, other 3xx) is a miss.
                _ => return None,
            }
        }
        None
    }
}

/// The media type of a `Content-Type` value, without parameters.
///
/// Input: the header value. Returns the part before `;`, trimmed and
/// lower-cased.
fn essence(content_type: &str) -> String {
    content_type.split(';').next().unwrap_or_default().trim().to_ascii_lowercase()
}

/// Whether a body looks like an SVG document.
///
/// Input: the body. Returns true when its first KiB (after decoding as
/// lossy UTF-8 and lower-casing) contains `<svg`, which allows a BOM, an XML
/// prolog, comments and a doctype before the root element.
pub(crate) fn looks_like_svg(body: &[u8]) -> bool {
    let head = &body[..body.len().min(SVG_SNIFF_BYTES)];
    String::from_utf8_lossy(head).to_ascii_lowercase().contains("<svg")
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::http::HttpReply;
    use std::collections::HashMap;
    use std::sync::Mutex;

    /// A resolver with canned answers that records every query.
    #[derive(Default)]
    pub(crate) struct FakeDns {
        /// Answers by name; a missing name has no records.
        pub(crate) answers: HashMap<String, Result<Vec<String>, DnsError>>,
        /// Names asked, in order.
        pub(crate) asked: Mutex<Vec<String>>,
    }

    impl FakeDns {
        /// Add an answer.
        ///
        /// Inputs: the name and its records or error. Returns the resolver.
        pub(crate) fn with(mut self, name: &str, answer: Result<Vec<String>, DnsError>) -> Self {
            self.answers.insert(name.to_string(), answer);
            self
        }
    }

    impl TxtResolver for FakeDns {
        /// Record the query and return the canned answer.
        fn txt(&self, name: &str) -> Result<Vec<String>, DnsError> {
            self.asked.lock().unwrap().push(name.to_string());
            self.answers.get(name).cloned().unwrap_or(Err(DnsError::NoRecords))
        }
    }

    /// An HTTP client with canned replies that records every request.
    #[derive(Default)]
    pub(crate) struct FakeHttp {
        /// Replies by URL; a missing URL is a 404.
        pub(crate) replies: HashMap<String, Result<HttpReply, HttpError>>,
        /// URLs requested, in order.
        pub(crate) asked: Mutex<Vec<String>>,
        /// How long each request takes.
        pub(crate) delay: std::time::Duration,
    }

    impl FakeHttp {
        /// Add a reply.
        ///
        /// Inputs: the URL and its reply or error. Returns the client.
        pub(crate) fn with(mut self, url: &str, reply: Result<HttpReply, HttpError>) -> Self {
            self.replies.insert(url.to_string(), reply);
            self
        }
    }

    impl LogoHttp for FakeHttp {
        /// Record the request and return the canned reply.
        fn get(&self, url: &str) -> Result<HttpReply, HttpError> {
            self.asked.lock().unwrap().push(url.to_string());
            std::thread::sleep(self.delay);
            self.replies.get(url).cloned().unwrap_or(Ok(HttpReply { status: 404, ..HttpReply::default() }))
        }
    }

    /// A 200 reply.
    ///
    /// Inputs: the content type and body. Returns the reply.
    pub(crate) fn ok(content_type: &str, body: &[u8]) -> Result<HttpReply, HttpError> {
        Ok(HttpReply {
            status: 200,
            content_type: Some(content_type.into()),
            body: body.to_vec(),
            ..HttpReply::default()
        })
    }

    /// A redirect reply.
    ///
    /// Inputs: the status and the `Location`. Returns the reply.
    fn redirect(status: u16, location: &str) -> Result<HttpReply, HttpError> {
        Ok(HttpReply { status, location: Some(location.into()), ..HttpReply::default() })
    }

    /// A BIMI record naming a logo URL.
    ///
    /// Input: the URL. Returns the DNS answer.
    pub(crate) fn bimi(url: &str) -> Result<Vec<String>, DnsError> {
        Ok(vec![format!("v=BIMI1; l={url}")])
    }

    /// An SVG body.
    pub(crate) const SVG: &[u8] =
        b"\xEF\xBB\xBF<?xml version=\"1.0\"?>\n<!-- logo -->\n<svg xmlns=\"http://www.w3.org/2000/svg\"/>";

    /// Run a lookup.
    ///
    /// Inputs: the fakes, the domain and `skip_bimi`. Returns the outcome
    /// with the DNS names and URLs asked.
    fn run(dns: FakeDns, http: FakeHttp, domain: &str, skip_bimi: bool) -> (Outcome, Vec<String>, Vec<String>) {
        let finder = LogoFinder::new(dns, http);
        let outcome = finder.find(domain, skip_bimi);
        let dns_asked = finder.resolver.asked.lock().unwrap().clone();
        let http_asked = finder.http.asked.lock().unwrap().clone();
        (outcome, dns_asked, http_asked)
    }

    /// A found logo.
    ///
    /// Inputs: its type, bytes and source. Returns the outcome.
    fn found(mime: &str, bytes: &[u8], source: LogoSource) -> Outcome {
        Outcome::Found(Logo { mime: mime.into(), bytes: bytes.to_vec(), source })
    }

    #[test]
    fn a_bimi_logo_wins() {
        let dns = FakeDns::default().with("default._bimi.example.com", bimi("https://cdn.example.net/logo.svg"));
        let http =
            FakeHttp::default().with("https://cdn.example.net/logo.svg", ok("image/svg+xml; charset=utf-8", SVG));
        let (outcome, asked, fetched) = run(dns, http, "Example.com", false);
        assert_eq!(outcome, found("image/svg+xml", SVG, LogoSource::Bimi));
        assert_eq!(asked, vec!["default._bimi.example.com"]);
        assert_eq!(fetched, vec!["https://cdn.example.net/logo.svg"]);
    }

    #[test]
    fn a_declined_bimi_record_falls_through_to_the_favicon() {
        let dns = FakeDns::default().with("default._bimi.example.com", Ok(vec!["v=BIMI1; l=".into()]));
        let http = FakeHttp::default().with("https://example.com/favicon.ico", ok("image/x-icon", b"ICO"));
        let (outcome, asked, fetched) = run(dns, http, "example.com", false);
        assert_eq!(outcome, found("image/x-icon", b"ICO", LogoSource::Favicon));
        assert_eq!(asked, vec!["default._bimi.example.com"]);
        assert_eq!(fetched, vec!["https://example.com/favicon.ico"]);
    }

    #[test]
    fn only_the_organisational_domain_is_looked_up() {
        let (outcome, asked, fetched) = run(FakeDns::default(), FakeHttp::default(), "u123.news.example.co.uk", false);
        assert_eq!(outcome, Outcome::Missing);
        assert_eq!(asked, vec!["default._bimi.example.co.uk"], "a per-recipient subdomain is never queried");
        assert_eq!(fetched, vec!["https://example.co.uk/favicon.ico"]);

        let dns = FakeDns::default().with("default._bimi.example.co.uk", bimi("https://example.co.uk/b.svg"));
        let http = FakeHttp::default().with("https://example.co.uk/b.svg", ok("image/svg+xml", SVG));
        let (outcome, _, _) = run(dns, http, "news.example.co.uk", false);
        assert_eq!(outcome, found("image/svg+xml", SVG, LogoSource::Bimi));

        let http = FakeHttp::default().with("https://example.co.uk/favicon.ico", ok("image/png", b"PNG"));
        let (outcome, _, _) = run(FakeDns::default(), http, "news.example.co.uk", false);
        assert_eq!(outcome, found("image/png", b"PNG", LogoSource::Favicon));
    }

    #[test]
    fn a_broken_bimi_logo_falls_back_to_the_favicon() {
        let dns = FakeDns::default().with("default._bimi.example.com", bimi("https://example.com/l.svg"));
        let http = FakeHttp::default()
            .with("https://example.com/l.svg", ok("image/svg+xml", b"<html>not svg</html>"))
            .with("https://example.com/favicon.ico", ok("image/png", b"PNG"));
        let (outcome, _, _) = run(dns, http, "example.com", false);
        assert_eq!(outcome, found("image/png", b"PNG", LogoSource::Favicon));
    }

    #[test]
    fn redirects_are_followed_up_to_three_hops() {
        let http = FakeHttp::default()
            .with("https://example.com/favicon.ico", redirect(301, "https://www.example.com/favicon.ico"))
            .with("https://www.example.com/favicon.ico", redirect(302, "/static/icon.png"))
            .with("https://www.example.com/static/icon.png", redirect(308, "icons/i.png"))
            .with("https://www.example.com/static/icons/i.png", ok("image/png", b"PNG"));
        let (outcome, _, fetched) = run(FakeDns::default(), http, "example.com", false);
        assert_eq!(outcome, found("image/png", b"PNG", LogoSource::Favicon), "relative locations resolve");
        assert_eq!(fetched.len(), 4);

        let http = FakeHttp::default()
            .with("https://example.com/favicon.ico", redirect(301, "/1"))
            .with("https://example.com/1", redirect(302, "/2"))
            .with("https://example.com/2", redirect(303, "/3"))
            .with("https://example.com/3", redirect(307, "/4"))
            .with("https://example.com/4", ok("image/png", b"PNG"));
        let (outcome, _, fetched) = run(FakeDns::default(), http, "example.com", false);
        assert_eq!(outcome, Outcome::Missing, "a fourth redirect is one too many");
        assert_eq!(fetched.len(), 4);
    }

    #[test]
    fn redirects_to_http_are_refused() {
        let http = FakeHttp::default()
            .with("https://example.com/favicon.ico", redirect(301, "http://example.com/favicon.ico"))
            .with("http://example.com/favicon.ico", ok("image/png", b"PNG"));
        let (outcome, _, fetched) = run(FakeDns::default(), http, "example.com", false);
        assert_eq!(outcome, Outcome::Missing);
        assert_eq!(fetched, vec!["https://example.com/favicon.ico"]);
        let http = FakeHttp::default().with("https://example.com/favicon.ico", redirect(302, "data:image/png,x"));
        assert_eq!(run(FakeDns::default(), http, "example.com", false).0, Outcome::Missing);
    }

    #[test]
    fn non_images_empty_and_oversized_bodies_miss() {
        for reply in [
            ok("text/html", b"<html>"),
            ok("application/octet-stream", b"ICO"),
            ok("image/png", b""),
            ok("image/tiff", b"TIFF"),
            Ok(HttpReply { status: 200, body: b"ICO".to_vec(), ..HttpReply::default() }),
            ok("image/png", &vec![0u8; MAX_LOGO_BYTES + 1]),
            Err(HttpError::TooLarge),
            Err(HttpError::Network("reset".into())),
            Ok(HttpReply {
                status: 500,
                content_type: Some("image/png".into()),
                body: b"x".to_vec(),
                ..HttpReply::default()
            }),
            redirect(301, ""),
        ] {
            let http = FakeHttp::default().with("https://example.com/favicon.ico", reply.clone());
            assert_eq!(run(FakeDns::default(), http, "example.com", false).0, Outcome::Missing, "{reply:?}");
        }
        let http = FakeHttp::default().with("https://example.com/favicon.ico", ok("IMAGE/PNG ; q=1", b"PNG"));
        assert_eq!(
            run(FakeDns::default(), http, "example.com", false).0,
            found("image/png", b"PNG", LogoSource::Favicon)
        );
    }

    #[test]
    fn bimi_needs_an_svg_type() {
        let dns = FakeDns::default().with("default._bimi.example.com", bimi("https://example.com/l.svg"));
        let http = FakeHttp::default().with("https://example.com/l.svg", ok("image/png", SVG));
        assert_eq!(run(dns, http, "example.com", false).0, Outcome::Missing);
    }

    #[test]
    fn offline_dns_is_unavailable() {
        let dns = FakeDns::default().with("default._bimi.example.com", Err(DnsError::Unavailable("timeout".into())));
        let (outcome, _, fetched) = run(dns, FakeHttp::default(), "example.com", false);
        assert_eq!(outcome, Outcome::Unavailable);
        assert!(fetched.is_empty());
    }

    #[test]
    fn skip_bimi_goes_straight_to_the_favicon() {
        let dns = FakeDns::default().with("default._bimi.example.com", bimi("https://example.com/l.svg"));
        let http = FakeHttp::default()
            .with("https://example.com/l.svg", ok("image/svg+xml", SVG))
            .with("https://example.com/favicon.ico", ok("image/vnd.microsoft.icon", b"ICO"));
        let (outcome, asked, fetched) = run(dns, http, "example.com", true);
        assert_eq!(outcome, found("image/vnd.microsoft.icon", b"ICO", LogoSource::Favicon));
        assert!(asked.is_empty());
        assert_eq!(fetched, vec!["https://example.com/favicon.ico"]);
    }

    #[test]
    fn personal_and_invalid_domains_are_never_queried() {
        for domain in ["gmail.com", "mail.yahoo.co.uk", "127.0.0.1", "", "localhost"] {
            let (outcome, asked, fetched) = run(FakeDns::default(), FakeHttp::default(), domain, false);
            assert_eq!((outcome, asked.len(), fetched.len()), (Outcome::Missing, 0, 0), "{domain}");
        }
    }

    #[test]
    fn svg_sniffing() {
        assert!(looks_like_svg(SVG));
        assert!(looks_like_svg(b"  <SVG viewBox='0 0 1 1'/>"));
        assert!(!looks_like_svg(b"<html><body>no</body></html>"));
        let late = [vec![b' '; SVG_SNIFF_BYTES], b"<svg/>".to_vec()].concat();
        assert!(!looks_like_svg(&late));
    }
}
