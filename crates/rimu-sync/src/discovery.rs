//! Finding the servers of an e-mail address from what its provider publishes.
//!
//! In order, and the first good answer is taken: the providers Rimu knows;
//! Google or Microsoft when the domain's mail exchanges are theirs; the
//! domain's own configuration file; the domain's SRV records; Mozilla's
//! provider database, for the domain and then for the domain of its mail
//! exchange; and the conventional names as a guess. None of the lookups
//! failing is an error. Only the domain leaves this computer, never the
//! address. See "Finding the servers" in `docs/architecture.md`.
//!
//! What the domain says itself is looked up first, all at the same time. The
//! database belongs to a third party, so it is asked only when the domain's
//! own sources gave nothing or their time is over: a domain that publishes
//! its settings is not made known to Mozilla.
//!
//! What is found is a proposal to show in the form: it signs in nowhere, and
//! it may name servers of anyone (DNS answers are not signed), so the user
//! sees the servers before a password is sent.

mod address;
mod config_file;
mod service_records;
mod sources;

use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::Duration;

use futures_util::future::{BoxFuture, Shared};
use futures_util::FutureExt;
use rimu_logo::{ascii_host, organisational_domain, UdpResolver};
use rimu_net::{HttpGet, UreqHttp};
use tokio::task::JoinSet;
use tokio::time::Instant;

use crate::hosting::{exchange_host, ExchangeHost};
use crate::setup::{google_servers, guess_servers, known_servers, microsoft_servers, ServerSettings};
use address::MailAddress;
use config_file::{published_servers, PublishedServers};
use sources::{MailDns, Wanted};

/// Limit for finding the servers, all lookups together.
const LIMIT: Duration = Duration::from_secs(5);
/// The part of [`LIMIT`] the domain's own sources have, so that a website
/// that hangs leaves time for the provider database.
const OWN_LIMIT: Duration = Duration::from_secs(3);

/// Where the servers of an address were found.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ServersSource {
    /// Rimu's own list of providers.
    KnownProvider,
    /// The domain's mail exchanges are Google's: Gmail's servers.
    GoogleHosted,
    /// The domain's mail exchanges are Microsoft's: Outlook's servers.
    MicrosoftHosted,
    /// The configuration file the domain itself publishes.
    MailDomain,
    /// The domain's SRV records.
    ServiceRecords,
    /// Mozilla's provider database, under the domain.
    ProviderDatabase,
    /// Mozilla's provider database, under the domain of the mail exchange.
    MailExchange,
    /// Nothing was found: the conventional names, which may not exist.
    Guess,
}

/// The servers found for an address, for the user to confirm.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FoundServers {
    /// The servers.
    pub servers: ServerSettings,
    /// The user name to sign in with when it is not the address.
    pub username: Option<String>,
    /// Where they were found.
    pub source: ServersSource,
    /// Whether either server is neither the address's domain nor a name
    /// under it. Usual for hosted mail, but it means the password goes to
    /// somebody else than the domain, so the user should see to whom.
    pub outside_domain: bool,
}

/// Find the servers for an e-mail address.
///
/// Input: the address. Known providers are answered at once; otherwise the
/// lookups take at most five seconds. Returns the best answer that came, the
/// guess of [`guess_servers`] when none did or the address is not complete.
/// Nothing is signed in to and nothing is stored. Dropping the future ends
/// the search: a request under way still ends by itself within seconds, and
/// no other is made.
pub async fn find_servers(email: &str) -> FoundServers {
    match MailAddress::parse(email) {
        // Asked here too, so that a known provider needs no client.
        Some(address) if known_servers(address.domain()).is_none() => {
            let http = Arc::new(UreqHttp::new());
            let dns = Arc::new(UdpResolver::system());
            Search { http, dns, own_limit: OWN_LIMIT, limit: LIMIT }.find(email).await
        }
        Some(_) | None => settled(email),
    }
}

/// What is known about an address without any lookup.
///
/// Input: the address. Returns its known provider's servers or the guess.
fn settled(email: &str) -> FoundServers {
    if let Some(address) = MailAddress::parse(email) {
        if let Some(servers) = known_servers(address.domain()) {
            return found(&address, servers, None, ServersSource::KnownProvider);
        }
    }
    FoundServers { servers: guess_servers(email), username: None, source: ServersSource::Guess, outside_domain: false }
}

/// Put an answer together.
///
/// Inputs: the address, the servers, the user name when it is not the
/// address, and where they were found. Returns the answer.
fn found(
    address: &MailAddress,
    servers: ServerSettings,
    username: Option<String>,
    source: ServersSource,
) -> FoundServers {
    let own = |host: &str| address.has_host(&host.to_ascii_lowercase());
    let outside_domain = !own(&servers.imap.host) || !own(&servers.smtp.host);
    FoundServers { servers, username, source, outside_domain }
}

/// What a domain says about its servers itself, best answer first. These
/// lookups run at the same time.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum OwnSource {
    /// Whether Google or Microsoft hosts the mail (MX records).
    Hosted,
    /// The configuration file at one of [`sources::own_files`], by its place there.
    File(usize),
    /// The SRV records.
    Records,
}

impl OwnSource {
    /// Every source, in the order their answers count.
    const ALL: [OwnSource; 5] =
        [OwnSource::Hosted, OwnSource::File(0), OwnSource::File(1), OwnSource::File(2), OwnSource::Records];
}

/// The answers that have come so far; `None` for a source that has nothing.
type Answers = BTreeMap<OwnSource, Option<FoundServers>>;

/// The answer to take now, if it is certain.
///
/// Input: the answers so far. Returns the first good one when every source
/// before it has answered; `None` while a better one may still come.
fn certain(answers: &Answers) -> Option<&FoundServers> {
    for source in OwnSource::ALL {
        if let Some(found) = answers.get(&source)? {
            return Some(found);
        }
    }
    None
}

/// The mail exchanges of the domain, asked for once and used twice.
type Exchanges = Shared<BoxFuture<'static, Vec<String>>>;

/// One way to look servers up: the web, the DNS and the time allowed.
struct Search {
    /// The web client.
    http: Arc<dyn HttpGet>,
    /// The DNS client.
    dns: Arc<dyn MailDns>,
    /// Limit for the domain's own sources, within `limit`.
    own_limit: Duration,
    /// Limit for all lookups together.
    limit: Duration,
}

impl Search {
    /// Find the servers for an address; the body of [`find_servers`].
    ///
    /// Input: the address. Returns the best answer of the domain's own
    /// sources, else the provider database's, else the guess. The database
    /// is not asked before the first have all found nothing or their time is
    /// over.
    async fn find(&self, email: &str) -> FoundServers {
        let settled = settled(email);
        let Some(address) = MailAddress::parse(email).filter(|_| settled.source == ServersSource::Guess) else {
            return settled;
        };
        let deadline = Instant::now() + self.limit;
        let (wanted, _guard) = Wanted::within(self.limit);
        let (own_wanted, own_guard) = Wanted::within(self.own_limit);
        let exchanges = self.exchanges(&address, &own_wanted);
        if let Some(own) = self.own_answer(&address, &exchanges, &own_wanted).await {
            return own;
        }
        drop(own_guard);
        let listed = self.listed(&address, &exchanges, &wanted);
        tokio::time::timeout_at(deadline, listed).await.ok().flatten().unwrap_or(settled)
    }

    /// Ask for the mail exchanges of the domain.
    ///
    /// Inputs: the address and how long the answer is wanted. Returns the
    /// question under way; its answer is empty when there are none.
    fn exchanges(&self, address: &MailAddress, wanted: &Wanted) -> Exchanges {
        let (dns, domain, wanted) = (Arc::clone(&self.dns), address.domain().to_string(), wanted.clone());
        tokio::task::spawn_blocking(move || sources::exchanges(dns.as_ref(), &domain, &wanted))
            .map(Result::unwrap_or_default)
            .boxed()
            .shared()
    }

    /// What the domain says itself.
    ///
    /// Inputs: the address, its domain's mail exchanges and how long the
    /// answers are wanted. Waits for at most `own_limit`. Returns the first
    /// good answer in the order of [`OwnSource::ALL`], when the time is up
    /// the first of those that came; `None` when there is none.
    async fn own_answer(&self, address: &MailAddress, exchanges: &Exchanges, wanted: &Wanted) -> Option<FoundServers> {
        let deadline = Instant::now() + self.own_limit;
        // Dropped on return, which ends the lookups still running.
        let mut lookups = JoinSet::new();
        for source in OwnSource::ALL {
            let (address, wanted, exchanges) = (address.clone(), wanted.clone(), exchanges.clone());
            let (http, dns) = (Arc::clone(&self.http), Arc::clone(&self.dns));
            lookups.spawn(async move {
                let answer = match source {
                    OwnSource::Hosted => hosted(&address, &exchanges.await),
                    OwnSource::File(place) => {
                        let url = sources::own_files(address.domain())[place].clone();
                        configured(&http, url, &address, &wanted, ServersSource::MailDomain).await
                    }
                    OwnSource::Records => sources::service_records(dns, address.domain(), &wanted)
                        .await
                        .servers()
                        .map(|servers| found(&address, servers, None, ServersSource::ServiceRecords)),
                };
                (source, answer)
            });
        }
        let mut answers = Answers::new();
        while certain(&answers).is_none() {
            match tokio::time::timeout_at(deadline, lookups.join_next()).await {
                Ok(Some(Ok((source, answer)))) => {
                    answers.insert(source, answer);
                }
                // A lookup that failed has found nothing; the others go on.
                Ok(Some(Err(error))) => tracing::warn!(%error, "a lookup of mail servers failed"),
                Ok(None) | Err(_) => break,
            }
        }
        answers.into_values().flatten().next()
    }

    /// What the provider database lists, for the domain or else for its mail
    /// exchange's.
    ///
    /// Inputs: the address, its domain's mail exchanges and how long the
    /// answer is wanted. Returns `None` when neither is listed.
    async fn listed(&self, address: &MailAddress, exchanges: &Exchanges, wanted: &Wanted) -> Option<FoundServers> {
        let url = sources::database_file(address.domain());
        match configured(&self.http, url, address, wanted, ServersSource::ProviderDatabase).await {
            Some(listed) => Some(listed),
            None => listed_by_exchange(&self.http, address, &exchanges.clone().await, wanted).await,
        }
    }
}

/// The servers of an address whose mail Google or Microsoft hosts.
///
/// Inputs: the address and its domain's mail exchanges. Returns `None` when
/// they are somebody else's.
fn hosted(address: &MailAddress, exchanges: &[String]) -> Option<FoundServers> {
    let (servers, source) = match exchange_host(exchanges)? {
        ExchangeHost::Google => (google_servers(), ServersSource::GoogleHosted),
        ExchangeHost::Microsoft => (microsoft_servers(), ServersSource::MicrosoftHosted),
    };
    Some(found(address, servers, None, source))
}

/// The servers a configuration file on the web names.
///
/// Inputs: the web client, the file's URL, the address, how long the answer
/// is wanted and what the file is as a source. Returns `None` when there is
/// no usable file.
async fn configured(
    http: &Arc<dyn HttpGet>,
    url: String,
    address: &MailAddress,
    wanted: &Wanted,
    source: ServersSource,
) -> Option<FoundServers> {
    let (http, wanted, reader) = (Arc::clone(http), wanted.clone(), address.clone());
    let reading = tokio::task::spawn_blocking(move || {
        published_servers(&sources::fetch(http.as_ref(), &url, &wanted)?, &reader)
    });
    let PublishedServers { servers, username } = reading.await.ok()??;
    Some(found(address, servers, username, source))
}

/// The servers the provider database lists for a domain's mail exchange.
///
/// Inputs: the web client, the address, its domain's mail exchanges, best
/// first, and how long the answer is wanted. Looks for the best exchange's
/// name without its first label and then for its organisational domain, as
/// Thunderbird does; not for the mail domain again. Returns `None` when
/// neither is listed.
async fn listed_by_exchange(
    http: &Arc<dyn HttpGet>,
    address: &MailAddress,
    exchanges: &[String],
    wanted: &Wanted,
) -> Option<FoundServers> {
    let exchange = ascii_host(exchanges.first()?)?;
    let parent = exchange.split_once('.').and_then(|(_, parent)| ascii_host(parent));
    let organisation = organisational_domain(&exchange);
    let mut domains: Vec<String> = parent.into_iter().chain([organisation]).collect();
    domains.dedup();
    for domain in domains.into_iter().filter(|domain| domain != address.domain()) {
        let url = sources::database_file(&domain);
        if let Some(listed) = configured(http, url, address, wanted, ServersSource::MailExchange).await {
            return Some(listed);
        }
    }
    None
}

#[cfg(test)]
mod tests;
