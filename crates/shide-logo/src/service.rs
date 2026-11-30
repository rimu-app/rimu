//! The cache policy around the lookup, and one lookup per domain at a time.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};

use shide_store::{CachedLogo, LogoSource, Store, StoreError};

use crate::dns::TxtResolver;
use crate::domain::normalize_domain;
use crate::http::{LogoHttp, MAX_LOGO_BYTES};
use crate::lookup::{LogoFinder, Outcome};
use crate::Logo;

/// A found logo is looked up again once it is this old (30 days).
pub const REFRESH_HITS_AFTER_SECS: i64 = 30 * 24 * 60 * 60;
/// A miss is looked up again once it is this old (7 days).
pub const RETRY_MISSES_AFTER_SECS: i64 = 7 * 24 * 60 * 60;
/// The content type of an SVG logo.
const SVG_TYPE: &str = "image/svg+xml";

/// Where lookups are remembered.
pub trait LogoCache {
    /// The cached result for a domain.
    ///
    /// Input: the normalised domain. Returns the hit or miss, or `None`.
    fn cached_logo(&self, domain: &str) -> Result<Option<CachedLogo>, StoreError>;
    /// Remember a found logo.
    ///
    /// Inputs: the domain, the logo and the current time in Unix seconds.
    fn put_logo(&self, domain: &str, logo: &Logo, now: i64) -> Result<(), StoreError>;
    /// Remember that nothing was found.
    ///
    /// Inputs: the domain and the current time in Unix seconds.
    fn put_miss(&self, domain: &str, now: i64) -> Result<(), StoreError>;
}

impl LogoCache for Store {
    /// Read the `sender_logo` row.
    fn cached_logo(&self, domain: &str) -> Result<Option<CachedLogo>, StoreError> {
        self.sender_logo(domain)
    }

    /// Write a hit row.
    fn put_logo(&self, domain: &str, logo: &Logo, now: i64) -> Result<(), StoreError> {
        self.store_sender_logo(domain, &logo.mime, &logo.bytes, logo.source, now)
    }

    /// Write a miss row.
    fn put_miss(&self, domain: &str, now: i64) -> Result<(), StoreError> {
        self.store_sender_logo_miss(domain, now)
    }
}

/// What went wrong with a logo request.
#[derive(Debug, thiserror::Error)]
pub enum LogoError {
    /// The request was malformed (a bad domain, type or size when seeding).
    #[error("{0}")]
    Invalid(String),
    /// The cache could not be read or written.
    #[error(transparent)]
    Store(#[from] StoreError),
}

/// What the cache knows about a domain, without any network.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CacheState {
    /// The cached logo, also when it is due for a refresh.
    pub logo: Option<Logo>,
    /// Whether a lookup should run: nothing cached, or the result is stale.
    pub needs_fetch: bool,
}

/// Logo lookups with caching and per-domain de-duplication.
pub struct LogoService<R: TxtResolver, H: LogoHttp> {
    /// The lookup.
    finder: LogoFinder<R, H>,
    /// One lock per domain being looked up; entries are removed when the
    /// last caller for the domain is done.
    inflight: Mutex<HashMap<String, Arc<Mutex<()>>>>,
}

/// Lock a mutex, recovering it if another thread panicked while holding it.
///
/// Input: the mutex. Returns the guard.
fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Whether a cached result is due for a new lookup.
///
/// Inputs: the cached result and the current time in Unix seconds. Returns
/// true when a hit is at least 30 days old or a miss at least 7 days old.
fn is_stale(cached: &CachedLogo, now: i64) -> bool {
    let age = now.saturating_sub(cached.fetched_at());
    match cached {
        CachedLogo::Hit { .. } => age >= REFRESH_HITS_AFTER_SECS,
        CachedLogo::Miss { .. } => age >= RETRY_MISSES_AFTER_SECS,
    }
}

/// The logo in a cached result.
///
/// Input: the cached result. Returns the logo of a hit, `None` for a miss.
fn logo_of(cached: CachedLogo) -> Option<Logo> {
    match cached {
        CachedLogo::Hit { mime, bytes, source, .. } => Some(Logo { mime, bytes, source }),
        CachedLogo::Miss { .. } => None,
    }
}

/// Whether a cached result is a BIMI logo.
///
/// Input: the cached result. Returns true for a hit from BIMI.
fn is_bimi(cached: &CachedLogo) -> bool {
    match cached {
        CachedLogo::Hit { source, .. } => match source {
            LogoSource::Bimi => true,
            LogoSource::Favicon => false,
        },
        CachedLogo::Miss { .. } => false,
    }
}

impl<R: TxtResolver, H: LogoHttp> LogoService<R, H> {
    /// Create a service.
    ///
    /// Input: the finder to run lookups with. Returns the service.
    pub fn new(finder: LogoFinder<R, H>) -> Self {
        Self { finder, inflight: Mutex::new(HashMap::new()) }
    }

    /// What the cache knows about a domain; never touches the network.
    ///
    /// Inputs: the cache, the domain (normalised again) and the current time
    /// in Unix seconds. Returns no logo and no fetch for an invalid or
    /// personal-provider domain; no logo and a fetch for an unknown domain;
    /// a fresh hit's logo without a fetch; a stale hit's logo with a fetch;
    /// a fresh miss as nothing; a stale miss as a fetch.
    pub fn cached<C: LogoCache + ?Sized>(&self, cache: &C, domain: &str, now: i64) -> Result<CacheState, LogoError> {
        let Some(domain) = normalize_domain(domain) else {
            return Ok(CacheState { logo: None, needs_fetch: false });
        };
        Ok(match cache.cached_logo(&domain)? {
            None => CacheState { logo: None, needs_fetch: true },
            Some(cached) => {
                let needs_fetch = is_stale(&cached, now);
                CacheState { logo: logo_of(cached), needs_fetch }
            }
        })
    }

    /// Look a domain's logo up, unless the cache already answers.
    ///
    /// Inputs: the cache, the domain (normalised again), the current time in
    /// Unix seconds, and whether to skip BIMI (the app could not draw the
    /// BIMI SVG and wants the favicon). Blocks on the network. Only one
    /// lookup per domain runs at a time: a second caller waits for the first
    /// and is then answered from the cache. A fresh cached result is
    /// returned without a lookup (with `skip_bimi`, a cached BIMI logo does
    /// not count). A found logo or a miss is cached; when DNS is unavailable
    /// nothing is cached and the previously cached logo, if any, is returned.
    /// Returns the logo, or `None` for a miss, an invalid or personal
    /// domain, or an offline lookup with nothing cached.
    pub fn fetch<C: LogoCache + ?Sized>(
        &self,
        cache: &C,
        domain: &str,
        now: i64,
        skip_bimi: bool,
    ) -> Result<Option<Logo>, LogoError> {
        let Some(domain) = normalize_domain(domain) else {
            return Ok(None);
        };
        let slot = Arc::clone(lock(&self.inflight).entry(domain.clone()).or_default());
        let result = {
            let _turn = lock(&slot);
            self.fetch_now(cache, &domain, now, skip_bimi)
        };
        let mut inflight = lock(&self.inflight);
        // Two references: the map's and ours. Nobody else waits, so the entry can go.
        if Arc::strong_count(&slot) == 2 {
            inflight.remove(&domain);
        }
        result
    }

    /// The body of [`LogoService::fetch`], run while holding the domain's lock.
    ///
    /// Inputs: as for `fetch`, with the domain already normalised. Returns
    /// the same.
    fn fetch_now<C: LogoCache + ?Sized>(
        &self,
        cache: &C,
        domain: &str,
        now: i64,
        skip_bimi: bool,
    ) -> Result<Option<Logo>, LogoError> {
        let cached = cache.cached_logo(domain)?;
        if let Some(entry) = &cached {
            if !is_stale(entry, now) && !(skip_bimi && is_bimi(entry)) {
                return Ok(logo_of(entry.clone()));
            }
        }
        match self.finder.find(domain, skip_bimi) {
            Outcome::Found(logo) => {
                cache.put_logo(domain, &logo, now)?;
                Ok(Some(logo))
            }
            Outcome::Missing => {
                cache.put_miss(domain, now)?;
                Ok(None)
            }
            Outcome::Unavailable => {
                let usable = cached.filter(|entry| !(skip_bimi && is_bimi(entry)));
                Ok(usable.and_then(logo_of))
            }
        }
    }

    /// The finder, for tests that inspect its fakes.
    ///
    /// Returns the finder.
    #[cfg(test)]
    pub(crate) fn finder(&self) -> &LogoFinder<R, H> {
        &self.finder
    }
}

/// Store a logo directly, without a lookup (for seeding, e.g. app snapshots).
///
/// Inputs: the cache, the domain (normalised again), the image's content
/// type (parameters allowed) and bytes, and the current time in Unix
/// seconds. The source is BIMI for `image/svg+xml` and favicon otherwise.
/// Returns [`LogoError::Invalid`] for an invalid or personal domain, a type
/// that is not `image/*`, or an empty body or one over [`MAX_LOGO_BYTES`].
pub fn seed<C: LogoCache + ?Sized>(
    cache: &C,
    domain: &str,
    mime: &str,
    bytes: Vec<u8>,
    now: i64,
) -> Result<Logo, LogoError> {
    let domain =
        normalize_domain(domain).ok_or_else(|| LogoError::Invalid(format!("{domain:?} is not a logo domain")))?;
    let mime = mime.split(';').next().unwrap_or_default().trim().to_ascii_lowercase();
    if mime.strip_prefix("image/").is_none_or(str::is_empty) {
        return Err(LogoError::Invalid(format!("{mime:?} is not an image type")));
    }
    if bytes.is_empty() || bytes.len() > MAX_LOGO_BYTES {
        return Err(LogoError::Invalid(format!("a logo must be 1 to {MAX_LOGO_BYTES} bytes")));
    }
    let source = if mime == SVG_TYPE { LogoSource::Bimi } else { LogoSource::Favicon };
    let logo = Logo { mime, bytes, source };
    cache.put_logo(&domain, &logo, now)?;
    Ok(logo)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dns::DnsError;
    use crate::http::HttpError;
    use crate::lookup::tests::{bimi, ok, FakeDns, FakeHttp, SVG};

    const DAY: i64 = 24 * 60 * 60;
    const T0: i64 = 1_800_000_000;
    const FAVICON: &str = "https://example.com/favicon.ico";

    /// A store in a temporary directory.
    ///
    /// Returns the directory guard (keep it alive) and the store.
    fn store() -> (tempfile::TempDir, Store) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        (dir, store)
    }

    /// A service over fakes.
    ///
    /// Inputs: the fake resolver and client. Returns the service.
    fn service(dns: FakeDns, http: FakeHttp) -> LogoService<FakeDns, FakeHttp> {
        LogoService::new(LogoFinder::new(dns, http))
    }

    /// Requests made so far by the service's fake client.
    ///
    /// Input: the service. Returns the count.
    fn requests(service: &LogoService<FakeDns, FakeHttp>) -> usize {
        service.finder().http.asked.lock().unwrap().len()
    }

    /// A PNG favicon logo.
    fn png() -> Logo {
        Logo { mime: "image/png".into(), bytes: b"PNG".to_vec(), source: LogoSource::Favicon }
    }

    #[test]
    fn found_logos_are_cached_and_served_without_network() {
        let (_dir, store) = store();
        let svc = service(FakeDns::default(), FakeHttp::default().with(FAVICON, ok("image/png", b"PNG")));
        assert_eq!(svc.cached(&store, "example.com", T0).unwrap(), CacheState { logo: None, needs_fetch: true });
        assert_eq!(svc.fetch(&store, "Example.com", T0, false).unwrap(), Some(png()));
        assert_eq!(svc.fetch(&store, "example.com", T0 + DAY, false).unwrap(), Some(png()));
        assert_eq!(requests(&svc), 1, "the second fetch is answered by the cache");
        assert_eq!(
            svc.cached(&store, "example.com", T0 + 29 * DAY).unwrap(),
            CacheState { logo: Some(png()), needs_fetch: false }
        );
    }

    #[test]
    fn misses_are_cached_for_seven_days() {
        let (_dir, store) = store();
        let svc = service(FakeDns::default(), FakeHttp::default());
        assert_eq!(svc.fetch(&store, "example.com", T0, false).unwrap(), None);
        assert_eq!(requests(&svc), 1);
        let just_before = T0 + RETRY_MISSES_AFTER_SECS - 1;
        assert_eq!(
            svc.cached(&store, "example.com", just_before).unwrap(),
            CacheState { logo: None, needs_fetch: false }
        );
        assert_eq!(svc.fetch(&store, "example.com", just_before, false).unwrap(), None);
        assert_eq!(requests(&svc), 1, "a fresh miss is not retried");
        let due = T0 + RETRY_MISSES_AFTER_SECS;
        assert_eq!(svc.cached(&store, "example.com", due).unwrap(), CacheState { logo: None, needs_fetch: true });
        assert_eq!(svc.fetch(&store, "example.com", due, false).unwrap(), None);
        assert_eq!(requests(&svc), 2, "exactly seven days later the miss is retried");
    }

    #[test]
    fn stale_hits_are_served_while_refreshing() {
        let (_dir, store) = store();
        store.store_sender_logo("example.com", "image/png", b"OLD", LogoSource::Favicon, T0).unwrap();
        let old = Logo { mime: "image/png".into(), bytes: b"OLD".to_vec(), source: LogoSource::Favicon };
        let svc = service(FakeDns::default(), FakeHttp::default().with(FAVICON, ok("image/png", b"PNG")));
        let fresh_until = T0 + REFRESH_HITS_AFTER_SECS - 1;
        assert_eq!(
            svc.cached(&store, "example.com", fresh_until).unwrap(),
            CacheState { logo: Some(old.clone()), needs_fetch: false }
        );
        let due = T0 + REFRESH_HITS_AFTER_SECS;
        assert_eq!(svc.cached(&store, "example.com", due).unwrap(), CacheState { logo: Some(old), needs_fetch: true });
        assert_eq!(svc.fetch(&store, "example.com", due, false).unwrap(), Some(png()));
        assert_eq!(
            svc.cached(&store, "example.com", due).unwrap(),
            CacheState { logo: Some(png()), needs_fetch: false }
        );
    }

    #[test]
    fn a_refresh_that_finds_nothing_replaces_the_logo_with_a_miss() {
        let (_dir, store) = store();
        store.store_sender_logo("example.com", "image/png", b"OLD", LogoSource::Favicon, T0).unwrap();
        let svc = service(FakeDns::default(), FakeHttp::default());
        let due = T0 + REFRESH_HITS_AFTER_SECS;
        assert_eq!(svc.fetch(&store, "example.com", due, false).unwrap(), None);
        assert_eq!(store.sender_logo("example.com").unwrap(), Some(CachedLogo::Miss { fetched_at: due }));
    }

    #[test]
    fn offline_lookups_keep_the_old_row() {
        let (_dir, store) = store();
        let offline =
            || FakeDns::default().with("default._bimi.example.com", Err(DnsError::Unavailable("offline".into())));
        let svc = service(offline(), FakeHttp::default().with(FAVICON, ok("image/png", b"PNG")));
        assert_eq!(svc.fetch(&store, "example.com", T0, false).unwrap(), None);
        assert_eq!(store.sender_logo("example.com").unwrap(), None, "nothing cached while offline");

        store.store_sender_logo("example.com", "image/png", b"OLD", LogoSource::Favicon, T0).unwrap();
        let due = T0 + REFRESH_HITS_AFTER_SECS;
        let old = svc.fetch(&store, "example.com", due, false).unwrap().unwrap();
        assert_eq!(old.bytes, b"OLD");
        assert!(matches!(store.sender_logo("example.com").unwrap(), Some(CachedLogo::Hit { fetched_at: T0, .. })));
        assert_eq!(requests(&svc), 0);
    }

    #[test]
    fn skip_bimi_replaces_a_cached_bimi_logo_with_the_favicon() {
        let (_dir, store) = store();
        let dns = FakeDns::default().with("default._bimi.example.com", bimi("https://example.com/l.svg"));
        let http = FakeHttp::default()
            .with("https://example.com/l.svg", ok("image/svg+xml", SVG))
            .with(FAVICON, ok("image/png", b"PNG"));
        let svc = service(dns, http);
        assert_eq!(svc.fetch(&store, "example.com", T0, false).unwrap().unwrap().source, LogoSource::Bimi);
        assert_eq!(svc.fetch(&store, "example.com", T0, true).unwrap(), Some(png()));
        assert_eq!(svc.fetch(&store, "example.com", T0, true).unwrap(), Some(png()), "now cached");
        assert_eq!(requests(&svc), 2);
    }

    #[test]
    fn concurrent_lookups_for_a_domain_run_once() {
        let (_dir, store) = store();
        let http = FakeHttp {
            delay: std::time::Duration::from_millis(200),
            ..FakeHttp::default().with(FAVICON, ok("image/png", b"PNG"))
        };
        let svc = service(FakeDns::default(), http);
        let results: Vec<Option<Logo>> = std::thread::scope(|scope| {
            let handles: Vec<_> =
                (0..4).map(|_| scope.spawn(|| svc.fetch(&store, "example.com", T0, false).unwrap())).collect();
            handles.into_iter().map(|handle| handle.join().unwrap()).collect()
        });
        assert!(results.iter().all(|logo| logo.as_ref() == Some(&png())), "{results:?}");
        assert_eq!(requests(&svc), 1);
        assert!(lock(&svc.inflight).is_empty(), "finished lookups leave no lock behind");
    }

    #[test]
    fn personal_and_invalid_domains_never_fetch() {
        let (_dir, store) = store();
        let svc = service(FakeDns::default(), FakeHttp::default());
        for domain in ["gmail.com", "mail.icloud.com", "not a domain", "10.0.0.1"] {
            assert_eq!(svc.cached(&store, domain, T0).unwrap(), CacheState { logo: None, needs_fetch: false });
            assert_eq!(svc.fetch(&store, domain, T0, false).unwrap(), None);
        }
        assert_eq!(svc.finder().resolver.asked.lock().unwrap().len(), 0);
        assert_eq!(requests(&svc), 0);
    }

    #[test]
    fn seeding_validates_and_stores() {
        let (_dir, store) = store();
        let svg = seed(&store, "Example.com", "image/svg+xml; charset=utf-8", SVG.to_vec(), T0).unwrap();
        assert_eq!((svg.mime.as_str(), svg.source), ("image/svg+xml", LogoSource::Bimi));
        let png = seed(&store, "other.org", "image/png", b"PNG".to_vec(), T0).unwrap();
        assert_eq!(png.source, LogoSource::Favicon);
        assert!(matches!(store.sender_logo("example.com").unwrap(), Some(CachedLogo::Hit { .. })));

        let invalid = |result: Result<Logo, LogoError>| matches!(result, Err(LogoError::Invalid(_)));
        assert!(invalid(seed(&store, "example.com", "text/html", b"x".to_vec(), T0)));
        assert!(invalid(seed(&store, "example.com", "image/", b"x".to_vec(), T0)));
        assert!(invalid(seed(&store, "example.com", "image/png", Vec::new(), T0)));
        assert!(invalid(seed(&store, "example.com", "image/png", vec![0; MAX_LOGO_BYTES + 1], T0)));
        assert!(invalid(seed(&store, "gmail.com", "image/png", b"x".to_vec(), T0)));
        assert!(seed(&store, "example.com", "image/png", vec![0; MAX_LOGO_BYTES], T0).is_ok());
    }

    #[test]
    fn http_errors_are_plain_misses() {
        let (_dir, store) = store();
        let svc = service(FakeDns::default(), FakeHttp::default().with(FAVICON, Err(HttpError::Network("x".into()))));
        assert_eq!(svc.fetch(&store, "example.com", T0, false).unwrap(), None);
        assert_eq!(store.sender_logo("example.com").unwrap(), Some(CachedLogo::Miss { fetched_at: T0 }));
    }
}
