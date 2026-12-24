//! Where published settings come from: the web and the DNS.
//!
//! Only the domain is ever sent. The configuration files are asked for
//! without the `emailaddress` parameter some clients add, so a provider that
//! needs it answers for the domain or not at all.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use rimu_logo::{DnsError, SrvRecord, UdpResolver};
use rimu_net::{get_following, HttpGet, HttpRequest};

use super::service_records::ServiceRecords;

/// Mozilla's database of mail providers, by domain.
const PROVIDER_DATABASE: &str = "https://autoconfig.thunderbird.net/v1.1/";
/// Largest configuration file read; real ones have a few kilobytes.
const MAX_FILE: usize = 128 * 1024;
/// Most redirects followed for one file.
const MAX_REDIRECTS: usize = 3;
/// What is asked for.
const ACCEPT: &str = "text/xml, application/xml";

/// The DNS questions that finding servers needs.
pub(crate) trait MailDns: Send + Sync {
    /// The mail exchange hosts of a domain, best first.
    ///
    /// Inputs: the domain and the time allowed. Blocks for at most that long.
    fn mx(&self, domain: &str, limit: Duration) -> Result<Vec<String>, DnsError>;

    /// The SRV records of a name.
    ///
    /// Inputs: the name and the time allowed. Blocks for at most that long.
    fn srv(&self, name: &str, limit: Duration) -> Result<Vec<SrvRecord>, DnsError>;
}

impl MailDns for UdpResolver {
    /// As [`UdpResolver::mx`].
    fn mx(&self, domain: &str, limit: Duration) -> Result<Vec<String>, DnsError> {
        UdpResolver::mx(self, domain, limit)
    }

    /// As [`UdpResolver::srv`].
    fn srv(&self, name: &str, limit: Duration) -> Result<Vec<SrvRecord>, DnsError> {
        UdpResolver::srv(self, name, limit)
    }
}

/// How long the answers of one search are wanted.
#[derive(Debug, Clone)]
pub(crate) struct Wanted {
    /// When the search is over.
    until: Instant,
    /// Set when it ended early.
    over: Arc<AtomicBool>,
}

impl Wanted {
    /// Wanted for a time from now on.
    ///
    /// Input: the time. Returns the mark and a guard: when that is dropped,
    /// nothing is wanted any more.
    pub(crate) fn within(limit: Duration) -> (Self, WantedGuard) {
        let over = Arc::new(AtomicBool::new(false));
        (Self { until: Instant::now() + limit, over: Arc::clone(&over) }, WantedGuard(over))
    }

    /// The time left; zero once the search is over.
    fn left(&self) -> Duration {
        if self.over.load(Ordering::Relaxed) {
            return Duration::ZERO;
        }
        self.until.saturating_duration_since(Instant::now())
    }
}

/// Ends a search when it is dropped.
#[derive(Debug)]
pub(crate) struct WantedGuard(Arc<AtomicBool>);

impl Drop for WantedGuard {
    /// Say that no answer is wanted any more.
    fn drop(&mut self) {
        self.0.store(true, Ordering::Relaxed);
    }
}

/// The places a domain itself may publish its configuration at, best first.
///
/// Input: the domain. Returns the URLs: the one the current draft
/// (draft-ietf-mailmaint-autoconfig-07, 1.1) requires, then the two it calls
/// deprecated but deployed.
pub(crate) fn own_files(domain: &str) -> [String; 3] {
    [
        format!("https://autoconfig.{domain}/.well-known/client-autoconfig.xml"),
        format!("https://autoconfig.{domain}/mail/config-v1.1.xml"),
        format!("https://{domain}/.well-known/autoconfig/mail/config-v1.1.xml"),
    ]
}

/// Where Mozilla's provider database has a domain's configuration.
///
/// Input: the domain. Returns the URL.
pub(crate) fn database_file(domain: &str) -> String {
    format!("{PROVIDER_DATABASE}{domain}")
}

/// Fetch a configuration file.
///
/// Inputs: the client, the URL and how long the answer is wanted. Blocks.
/// Returns the body of a 200 reply; `None` for anything else.
pub(crate) fn fetch(http: &dyn HttpGet, url: &str, wanted: &Wanted) -> Option<Vec<u8>> {
    let request = HttpRequest::new(url, ACCEPT, MAX_FILE);
    match get_following(http, &request, MAX_REDIRECTS, &|| !wanted.left().is_zero()) {
        Ok(reply) if reply.status == 200 => Some(reply.body),
        Ok(reply) => {
            tracing::debug!(url, status = reply.status, "no published mail configuration");
            None
        }
        Err(error) => {
            tracing::debug!(url, %error, "no published mail configuration");
            None
        }
    }
}

/// The mail exchange hosts of a domain.
///
/// Inputs: the DNS, the domain and how long the answer is wanted. Blocks.
/// Returns the hosts, best first; none when there are none or no answer.
pub(crate) fn exchanges(dns: &dyn MailDns, domain: &str, wanted: &Wanted) -> Vec<String> {
    dns.mx(domain, wanted.left()).unwrap_or_default()
}

/// The SRV records that name a domain's mail servers.
///
/// Inputs: the DNS, the domain and how long the answers are wanted. Asks
/// the four questions at once, each on a blocking thread. Returns the
/// records; a service without an answer has none.
pub(crate) async fn service_records(dns: Arc<dyn MailDns>, domain: &str, wanted: &Wanted) -> ServiceRecords {
    let ask = |service: &str| {
        let (dns, name, wanted) = (Arc::clone(&dns), format!("{service}._tcp.{domain}"), wanted.clone());
        let asking = tokio::task::spawn_blocking(move || dns.srv(&name, wanted.left()));
        async move { asking.await.ok().and_then(Result::ok).unwrap_or_default() }
    };
    let (imaps, imap, submissions, submission) =
        tokio::join!(ask("_imaps"), ask("_imap"), ask("_submissions"), ask("_submission"));
    ServiceRecords { imaps, imap, submissions, submission }
}
