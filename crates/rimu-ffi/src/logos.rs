//! Sender avatars across the bridge: company logos by sender domain.
//!
//! The app asks [`sender_logo_domain`] which domain a sender's logo belongs
//! to (none for people at personal mail providers), reads the cache with
//! [`Rimu::sender_logo`], and runs [`Rimu::fetch_sender_logo`] off the main
//! thread when the cache says so. See "Sender logos" in
//! `docs/architecture.md`.

use rimu_logo::{CacheState, Logo, LogoService, LogoSource, UdpResolver, UreqHttp};

use crate::{unix_now, Result, Rimu};

/// The logo service the bridge uses: system DNS and the real HTTPS client.
pub(crate) type SenderLogos = LogoService<UdpResolver, UreqHttp>;

/// Build the logo service for a [`Rimu`] object.
///
/// Returns a service that asks the nameservers in `/etc/resolv.conf` and
/// fetches over HTTPS; it does nothing until asked.
pub(crate) fn sender_logos() -> SenderLogos {
    LogoService::new(rimu_logo::LogoFinder::new(UdpResolver::system(), UreqHttp::new()))
}

/// Where a sender logo came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SenderLogoSource {
    /// The SVG named by the domain's BIMI record.
    Bimi,
    /// The site's favicon.
    Favicon,
}

impl From<LogoSource> for SenderLogoSource {
    /// Convert the store's source.
    fn from(source: LogoSource) -> Self {
        match source {
            LogoSource::Bimi => SenderLogoSource::Bimi,
            LogoSource::Favicon => SenderLogoSource::Favicon,
        }
    }
}

/// A company logo for a sender domain.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SenderLogo {
    /// The lookup domain, lower-case ASCII.
    pub domain: String,
    /// Media type, e.g. `image/svg+xml`, `image/png`, `image/x-icon`.
    pub mime: String,
    /// The image bytes (at most 512 KiB).
    pub bytes: Vec<u8>,
    /// Where it came from.
    pub source: SenderLogoSource,
}

impl SenderLogo {
    /// Wrap a logo with its domain.
    ///
    /// Inputs: the normalised domain and the logo. Returns the record.
    fn new(domain: &str, logo: Logo) -> Self {
        SenderLogo { domain: domain.to_string(), mime: logo.mime, bytes: logo.bytes, source: logo.source.into() }
    }
}

/// What the cache knows about a sender domain.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SenderLogoState {
    /// The cached logo, also when it is due for a refresh.
    pub logo: Option<SenderLogo>,
    /// Whether the app should call `fetch_sender_logo`: nothing cached, or
    /// the cached result is old.
    pub needs_fetch: bool,
}

/// The domain to show a company logo for, from a sender's address.
///
/// Input: the address. Returns the lower-cased ASCII domain, or `None` when
/// the address has no valid domain, the domain is an IP literal, or it
/// belongs to a personal mail provider (whose senders get initials).
#[uniffi::export]
pub fn sender_logo_domain(email: String) -> Option<String> {
    rimu_logo::logo_domain(&email)
}

#[uniffi::export]
impl Rimu {
    /// Whether the account's provider vouches for a message's sender: the
    /// logo of a sender it does not vouch for is not shown.
    ///
    /// Input: the message. Returns false for mail in Junk, a message opened
    /// from a file and a sender nobody checked; an error when the message is
    /// gone.
    pub fn is_sender_verified(&self, message_id: u64) -> Result<bool> {
        Ok(self.core.is_sender_verified(message_id)?)
    }

    /// The cached logo of a sender domain; never touches the network.
    ///
    /// Input: the domain (normalised again: trimmed, lower-cased). Returns
    /// the cached logo and whether a fetch is due; an invalid or
    /// personal-provider domain gives no logo and no fetch.
    pub fn sender_logo(&self, domain: String) -> Result<SenderLogoState> {
        let Some(domain) = rimu_logo::normalize_domain(&domain) else {
            return Ok(SenderLogoState { logo: None, needs_fetch: false });
        };
        let CacheState { logo, needs_fetch } = self.logos.cached(self.core.store(), &domain, unix_now())?;
        Ok(SenderLogoState { logo: logo.map(|logo| SenderLogo::new(&domain, logo)), needs_fetch })
    }

    /// Look a sender domain's logo up over the network, unless the cache is fresh.
    ///
    /// Inputs: the domain (normalised again) and whether to skip BIMI and
    /// take the favicon (when the app could not draw the BIMI SVG). Blocks
    /// for up to a few seconds, so call it off the main thread; concurrent
    /// calls for one domain run one lookup. Returns the logo, or `None` for
    /// no logo, an invalid or personal-provider domain (no network then), or
    /// an offline lookup with nothing cached.
    pub fn fetch_sender_logo(&self, domain: String, skip_bimi: bool) -> Result<Option<SenderLogo>> {
        let Some(domain) = rimu_logo::normalize_domain(&domain) else {
            return Ok(None);
        };
        let logo = self.logos.fetch(self.core.store(), &domain, unix_now(), skip_bimi)?;
        Ok(logo.map(|logo| SenderLogo::new(&domain, logo)))
    }

    /// Put a logo in the cache directly, for development and snapshots.
    ///
    /// Inputs: the domain, the image's media type and its bytes. The source
    /// is BIMI for `image/svg+xml` and favicon otherwise. Returns an
    /// `Invalid` error for an invalid or personal-provider domain, a type
    /// that is not `image/*`, or an empty or over-512-KiB image.
    pub fn store_sender_logo(&self, domain: String, mime: String, bytes: Vec<u8>) -> Result<()> {
        rimu_logo::seed(self.core.store(), &domain, &mime, bytes, unix_now())?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::RimuError;

    #[test]
    fn logos_are_read_from_the_cache_and_seeded() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        assert_eq!(sender_logo_domain("News <x>".into()), None);
        assert_eq!(sender_logo_domain("billing@Mail.PayPal.com".into()).as_deref(), Some("paypal.com"));
        assert_eq!(sender_logo_domain("friend@gmail.com".into()), None);

        let none = SenderLogoState { logo: None, needs_fetch: false };
        assert_eq!(rimu.sender_logo("gmail.com".into()).unwrap(), none);
        assert_eq!(rimu.fetch_sender_logo("icloud.com".into(), false).unwrap(), None, "no network for people");
        assert_eq!(rimu.sender_logo("example.com".into()).unwrap(), SenderLogoState { logo: None, needs_fetch: true });

        rimu.store_sender_logo(" Example.com ".into(), "image/svg+xml".into(), b"<svg/>".to_vec()).unwrap();
        let state = rimu.sender_logo("EXAMPLE.COM".into()).unwrap();
        let logo = SenderLogo {
            domain: "example.com".into(),
            mime: "image/svg+xml".into(),
            bytes: b"<svg/>".to_vec(),
            source: SenderLogoSource::Bimi,
        };
        assert_eq!(state, SenderLogoState { logo: Some(logo.clone()), needs_fetch: false });
        assert_eq!(rimu.fetch_sender_logo("example.com".into(), false).unwrap(), Some(logo), "fresh: from the cache");

        rimu.store_sender_logo("example.org".into(), "image/png".into(), b"PNG".to_vec()).unwrap();
        let png = rimu.sender_logo("example.org".into()).unwrap().logo.unwrap();
        assert_eq!(png.source, SenderLogoSource::Favicon);

        for (domain, mime, bytes) in
            [("example.com", "text/html", b"x".to_vec()), ("gmail.com", "image/png", b"x".to_vec())]
        {
            let refused = rimu.store_sender_logo(domain.into(), mime.into(), bytes);
            assert!(matches!(refused, Err(RimuError::Invalid { .. })), "{refused:?}");
        }
    }

    #[test]
    fn logos_are_not_counted_as_mail_storage() {
        let dir = tempfile::tempdir().unwrap();
        let rimu = Rimu::open(dir.path().to_string_lossy().into_owned(), false).unwrap();
        let before = rimu.storage_stats().unwrap().bytes;
        rimu.store_sender_logo("example.com".into(), "image/png".into(), vec![7; 400 * 1024]).unwrap();
        let after = rimu.storage_stats().unwrap().bytes;
        assert!(after < before + 200 * 1024, "before {before}, after {after}");
    }
}
