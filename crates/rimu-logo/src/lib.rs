//! Sender avatars: company logos looked up by the sender's domain.
//!
//! A sender at a company domain gets that company's logo: the SVG named by
//! the domain's BIMI DNS record, or else the site's favicon. Senders at
//! personal mail providers (Gmail, iCloud, ...) are people and are never
//! looked up. Results, including "nothing found", are cached in the store.
//! See "Sender logos" in `docs/architecture.md` for what leaves the machine.
//!
//! - [`domain`]: which domain to look up, and the organisational fallback.
//! - [`providers`]: the personal mail providers.
//! - [`bimi`], [`dns`]: BIMI records over a small DNS client.
//! - [`http`]: logo GETs over the shared HTTPS client (`rimu-net`).
//! - [`lookup`]: the lookup order and acceptance rules.
//! - [`service`]: the cache policy and per-domain de-duplication.

pub mod bimi;
pub mod dns;
pub mod domain;
pub mod http;
pub mod lookup;
pub mod providers;
pub mod service;

pub use dns::{DnsError, SrvRecord, TxtResolver, UdpResolver};
pub use domain::{ascii_host, candidates, logo_domain, normalize_domain, organisational_domain};
pub use http::{HttpError, HttpReply, LogoHttp, UreqHttp, MAX_LOGO_BYTES};
pub use lookup::{LogoFinder, Outcome};
pub use providers::is_personal_provider;
pub use rimu_store::LogoSource;
pub use service::{
    seed, CacheState, LogoCache, LogoError, LogoService, REFRESH_HITS_AFTER_SECS, RETRY_MISSES_AFTER_SECS,
};

/// A logo image.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Logo {
    /// Media type without parameters, e.g. `image/svg+xml` or `image/png`.
    pub mime: String,
    /// The image bytes (at most [`MAX_LOGO_BYTES`]).
    pub bytes: Vec<u8>,
    /// Where it came from.
    pub source: LogoSource,
}
