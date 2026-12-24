//! Finding the servers of an e-mail address from what its provider publishes.
//!
//! In order, and the first good answer is taken: the providers Rimu knows;
//! Google or Microsoft when the domain's mail exchanges are theirs; the
//! domain's own configuration file; Mozilla's provider database, for the
//! domain and then for the domain of its mail exchange; the domain's SRV
//! records; and the conventional names as a guess. The lookups run at the
//! same time under one limit, and none of them failing is an error. Only the
//! domain leaves this computer, never the address. See "Finding the servers"
//! in `docs/architecture.md`.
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

use futures_util::FutureExt;
use rimu_logo::{ascii_host, organisational_domain, UdpResolver};
use rimu_net::{HttpGet, UreqHttp};
use tokio::task::JoinSet;

use crate::hosting::{exchange_host, ExchangeHost};
use crate::setup::{google_servers, guess_servers, known_servers, microsoft_servers, ServerSettings};
use address::MailAddress;
use config_file::{published_servers, PublishedServers};
use sources::{MailDns, Wanted};

/// Limit for finding the servers, all lookups together.
const LIMIT: Duration = Duration::from_secs(5);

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
    /// Mozilla's provider database, under the domain.
    ProviderDatabase,
    /// Mozilla's provider database, under the domain of the mail exchange.
    MailExchange,
    /// The domain's SRV records.
    ServiceRecords,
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
            Search { http, dns: Arc::new(UdpResolver::system()), limit: LIMIT }.find(email).await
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

/// The lookups that run at the same time, best answer first.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Stage {
    /// Whether Google or Microsoft hosts the mail.
    Hosted,
    /// The configuration on the domain's `autoconfig` host.
    AutoconfigHost,
    /// The configuration on the domain itself.
    WellKnown,
    /// The provider database, for the domain and its mail exchange.
    Database,
    /// The SRV records.
    Records,
}

impl Stage {
    /// Every stage, in the order their answers count.
    const ALL: [Stage; 5] =
        [Stage::Hosted, Stage::AutoconfigHost, Stage::WellKnown, Stage::Database, Stage::Records];
}

/// The answers that have come so far; `None` for a stage that found nothing.
type Answers = BTreeMap<Stage, Option<FoundServers>>;

/// The answer to take now, if it is certain.
///
/// Input: the answers so far. Returns the first good one when every stage
/// before it has answered; `None` while a better one may still come.
fn certain(answers: &Answers) -> Option<&FoundServers> {
    for stage in Stage::ALL {
        if let Some(found) = answers.get(&stage)? {
            return Some(found);
        }
    }
    None
}

/// One way to look servers up: the web, the DNS and the time allowed.
struct Search {
    /// The web client.
    http: Arc<dyn HttpGet>,
    /// The DNS client.
    dns: Arc<dyn MailDns>,
    /// Limit for all lookups together.
    limit: Duration,
}

impl Search {
    /// Find the servers for an address; the body of [`find_servers`].
    ///
    /// Input: the address. Returns the first good answer in the order of
    /// [`Stage::ALL`]; when the time is up, the first of those that came.
    async fn find(&self, email: &str) -> FoundServers {
        let settled = settled(email);
        let Some(address) = MailAddress::parse(email).filter(|_| settled.source == ServersSource::Guess) else {
            return settled;
        };
        let deadline = tokio::time::Instant::now() + self.limit;
        let (wanted, _guard) = Wanted::within(self.limit);
        // Dropped on return, which ends the stages still running.
        let mut stages = self.start(&address, &wanted);
        let mut answers = Answers::new();
        while certain(&answers).is_none() {
            match tokio::time::timeout_at(deadline, stages.join_next()).await {
                Ok(Some(Ok((stage, answer)))) => {
                    answers.insert(stage, answer);
                }
                // A stage that failed has found nothing; the others go on.
                Ok(Some(Err(error))) => tracing::warn!(%error, "a lookup of mail servers failed"),
                Ok(None) | Err(_) => break,
            }
        }
        answers.into_values().flatten().next().unwrap_or(settled)
    }

    /// Start every stage.
    ///
    /// Inputs: the address and how long the answers are wanted. Returns the
    /// running stages, each ending with its answer.
    fn start(&self, address: &MailAddress, wanted: &Wanted) -> JoinSet<(Stage, Option<FoundServers>)> {
        let mut stages = JoinSet::new();
        let exchanges = {
            let (dns, domain, wanted) = (Arc::clone(&self.dns), address.domain().to_string(), wanted.clone());
            tokio::task::spawn_blocking(move || sources::exchanges(dns.as_ref(), &domain, &wanted))
                .map(Result::unwrap_or_default)
                .boxed()
                .shared()
        };
        for stage in Stage::ALL {
            let (address, wanted) = (address.clone(), wanted.clone());
            let (http, dns, exchanges) = (Arc::clone(&self.http), Arc::clone(&self.dns), exchanges.clone());
            stages.spawn(async move {
                let answer = match stage {
                    Stage::Hosted => hosted(&address, &exchanges.await),
                    Stage::AutoconfigHost => {
                        let [url, _] = sources::own_files(address.domain());
                        configured(&http, url, &address, &wanted, ServersSource::MailDomain).await
                    }
                    Stage::WellKnown => {
                        let [_, url] = sources::own_files(address.domain());
                        configured(&http, url, &address, &wanted, ServersSource::MailDomain).await
                    }
                    Stage::Database => {
                        let url = sources::database_file(address.domain());
                        match configured(&http, url, &address, &wanted, ServersSource::ProviderDatabase).await {
                            Some(listed) => Some(listed),
                            None => listed_by_exchange(&http, &address, &exchanges.await, &wanted).await,
                        }
                    }
                    Stage::Records => sources::service_records(dns, address.domain(), &wanted)
                        .await
                        .servers()
                        .map(|servers| found(&address, servers, None, ServersSource::ServiceRecords)),
                };
                (stage, answer)
            });
        }
        stages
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
