//! Tests of the search with a made-up web and DNS.

use std::collections::HashMap;
use std::sync::Mutex;

use rimu_logo::{DnsError, SrvRecord};
use rimu_net::{HttpError, HttpReply, HttpRequest};
use rimu_store::ImapSecurity;

use super::*;

/// The address most tests look for; its local part must never be sent.
const ANNA: &str = "Anna.Secret@Example.org";
/// The domain's own three places.
const DRAFT: &str = "https://autoconfig.example.org/.well-known/client-autoconfig.xml";
const OWN: &str = "https://autoconfig.example.org/mail/config-v1.1.xml";
const WELL_KNOWN: &str = "https://example.org/.well-known/autoconfig/mail/config-v1.1.xml";
/// The provider database's entry for the domain.
const DATABASE: &str = "https://autoconfig.thunderbird.net/v1.1/example.org";

/// A web and a DNS that answer from lists and note every question.
#[derive(Default)]
struct Internet {
    /// Replies by URL; any other URL is answered 404.
    pages: HashMap<String, HttpReply>,
    /// Hosts whose answers take this long.
    slow: Option<(&'static str, Duration)>,
    /// Mail exchanges by domain.
    mx: HashMap<String, Vec<String>>,
    /// SRV records by name.
    srv: HashMap<String, Vec<SrvRecord>>,
    /// The headers and URLs, and the DNS names, that were asked for.
    asked: Mutex<Vec<String>>,
}

impl HttpGet for Internet {
    /// Answer from the list.
    fn get(&self, request: &HttpRequest) -> Result<HttpReply, HttpError> {
        self.asked.lock().unwrap().push(request.url.clone());
        if let Some((host, delay)) = self.slow {
            if request.url.contains(host) {
                std::thread::sleep(delay);
            }
        }
        Ok(self.pages.get(&request.url).cloned().unwrap_or(HttpReply { status: 404, ..Default::default() }))
    }
}

impl MailDns for Internet {
    /// Answer from the list.
    fn mx(&self, domain: &str, _limit: Duration) -> Result<Vec<String>, DnsError> {
        self.asked.lock().unwrap().push(domain.to_string());
        self.mx.get(domain).cloned().ok_or(DnsError::NoRecords)
    }

    /// Answer from the list.
    fn srv(&self, name: &str, _limit: Duration) -> Result<Vec<SrvRecord>, DnsError> {
        self.asked.lock().unwrap().push(name.to_string());
        self.srv.get(name).cloned().ok_or(DnsError::NoRecords)
    }
}

impl Internet {
    /// Put a configuration file at a URL.
    ///
    /// Inputs: the URL, the host of both its servers and the user name.
    fn with_file(mut self, url: &str, host: &str, username: &str) -> Self {
        let server = |element: &str, kind: &str, port: u16| {
            format!(
                "<{element} type=\"{kind}\"><hostname>{host}</hostname><port>{port}</port>\
                 <socketType>SSL</socketType><username>{username}</username>\
                 <authentication>password-cleartext</authentication></{element}>"
            )
        };
        let body = format!(
            "<clientConfig version=\"1.1\"><emailProvider id=\"x\">{}{}</emailProvider></clientConfig>",
            server("incomingServer", "imap", 993),
            server("outgoingServer", "smtp", 465)
        );
        self.pages.insert(url.to_string(), HttpReply { status: 200, body: body.into_bytes(), ..Default::default() });
        self
    }

    /// Redirect one URL to another.
    fn with_redirect(mut self, from: &str, to: &str) -> Self {
        let reply = HttpReply { status: 301, location: Some(to.to_string()), ..Default::default() };
        self.pages.insert(from.to_string(), reply);
        self
    }

    /// Give the domain its mail exchanges.
    fn with_mx(mut self, hosts: &[&str]) -> Self {
        self.mx.insert("example.org".to_string(), hosts.iter().map(|host| host.to_string()).collect());
        self
    }

    /// Give the domain SRV records for STARTTLS on one host.
    fn with_srv(mut self, host: &str) -> Self {
        for (service, port) in [("_imap", 143), ("_submission", 587)] {
            let record = SrvRecord { priority: 0, weight: 0, port, target: host.to_string() };
            self.srv.insert(format!("{service}._tcp.example.org"), vec![record]);
        }
        self
    }

    /// Search for an address's servers here.
    ///
    /// Inputs: the address and the limit in milliseconds, three fifths of it
    /// for the domain's own sources. Returns what was found and what was
    /// asked for by shortly after.
    async fn find_within(self, email: &str, limit: u64) -> (FoundServers, Vec<String>) {
        let internet = Arc::new(self);
        let limit = Duration::from_millis(limit);
        let search = Search { http: internet.clone(), dns: internet.clone(), own_limit: limit * 3 / 5, limit };
        let found = search.find(email).await;
        tokio::time::sleep(Duration::from_millis(50)).await;
        let asked = internet.asked.lock().unwrap().clone();
        (found, asked)
    }

    /// Search for [`ANNA`]'s servers with time to spare.
    async fn find(self) -> FoundServers {
        self.find_within(ANNA, 20_000).await.0
    }
}

/// The IMAP host and the source of an answer.
fn summary(found: &FoundServers) -> (&str, ServersSource) {
    (found.servers.imap.host.as_str(), found.source)
}

/// What was asked of the provider database, in order.
///
/// Input: everything that was asked for. Returns the domains.
fn asked_database(asked: &[String]) -> Vec<&str> {
    asked.iter().filter_map(|url| url.strip_prefix("https://autoconfig.thunderbird.net/v1.1/")).collect()
}

/// Each source is taken when those before it have nothing: the same
/// internet, losing its best source step by step.
#[tokio::test(flavor = "multi_thread")]
async fn the_first_good_answer_in_order_is_taken() {
    let with = |stages: usize| {
        let mut internet = Internet::default();
        internet = internet.with_mx(&[if stages >= 7 { "aspmx.l.google.com" } else { "mx1.eu.hoster.example" }]);
        if stages >= 1 {
            let url = "https://autoconfig.thunderbird.net/v1.1/hoster.example";
            internet = internet.with_file(url, "imap.hoster.example", "%EMAILADDRESS%");
        }
        if stages >= 2 {
            internet = internet.with_file(DATABASE, "listed.example.org", "%EMAILADDRESS%");
        }
        if stages >= 3 {
            internet = internet.with_srv("srv.example.org");
        }
        for (stage, url, host) in
            [(4, WELL_KNOWN, "known.example.org"), (5, OWN, "own.example.org"), (6, DRAFT, "draft.example.org")]
        {
            if stages >= stage {
                internet = internet.with_file(url, host, "%EMAILADDRESS%");
            }
        }
        internet
    };
    let expected = [
        ("imap.example.org", ServersSource::Guess, false),
        ("imap.hoster.example", ServersSource::MailExchange, true),
        ("listed.example.org", ServersSource::ProviderDatabase, false),
        ("srv.example.org", ServersSource::ServiceRecords, false),
        ("known.example.org", ServersSource::MailDomain, false),
        ("own.example.org", ServersSource::MailDomain, false),
        ("draft.example.org", ServersSource::MailDomain, false),
        ("imap.gmail.com", ServersSource::GoogleHosted, true),
    ];
    for (stages, (host, source, outside)) in expected.into_iter().enumerate() {
        let (found, asked) = with(stages).find_within(ANNA, 20_000).await;
        assert_eq!(summary(&found), (host, source), "{stages}");
        // A domain that says it itself is never made known to the database.
        let database: &[&str] = match stages {
            0 | 1 => &["example.org", "eu.hoster.example", "hoster.example"],
            2 => &["example.org"],
            // Deliberate fallback: every later stage has a source of the domain's own.
            _ => &[],
        };
        assert_eq!(asked_database(&asked), database, "{stages}");
        assert_eq!(found.outside_domain, outside, "{stages}");
        assert_eq!(found.username, None, "{stages}");
    }
    let found = with(3).find().await;
    assert_eq!((found.servers.imap.port, found.servers.imap.security), (143, ImapSecurity::StartTls));
    assert_eq!(found.servers.smtp.port, 587);
}

#[tokio::test(flavor = "multi_thread")]
async fn microsoft_hosted_mail_gets_outlooks_servers() {
    let internet = Internet::default().with_mx(&["example-org.mail.protection.outlook.com"]);
    let found = internet.with_file(OWN, "own.example.org", "").find().await;
    assert_eq!((found.servers, found.source), (microsoft_servers(), ServersSource::MicrosoftHosted));
}

/// Nothing sent names the person: neither the local part nor an `@` nor a query.
#[tokio::test(flavor = "multi_thread")]
async fn only_the_domain_is_ever_sent() {
    let (found, asked) = Internet::default().with_mx(&["mx.hoster.example"]).find_within(ANNA, 20_000).await;
    assert_eq!(found.source, ServersSource::Guess);
    let mut asked = asked;
    asked.sort();
    let mut expected = vec![
        "_imap._tcp.example.org",
        "_imaps._tcp.example.org",
        "_submission._tcp.example.org",
        "_submissions._tcp.example.org",
        "example.org",
        DRAFT,
        OWN,
        DATABASE,
        "https://autoconfig.thunderbird.net/v1.1/hoster.example",
        WELL_KNOWN,
    ];
    expected.sort_unstable();
    assert_eq!(asked, expected);
}

/// The user name is put together here, from the address as typed.
#[tokio::test(flavor = "multi_thread")]
async fn a_published_user_name_is_filled_in() {
    let found = Internet::default().with_file(OWN, "own.example.org", "%EMAILLOCALPART%").find().await;
    assert_eq!(found.username.as_deref(), Some("Anna.Secret"));
}

#[tokio::test(flavor = "multi_thread")]
async fn known_providers_and_unfinished_addresses_need_no_lookup() {
    for (email, host, source) in [
        ("me@gmail.com", "imap.gmail.com", ServersSource::KnownProvider),
        (" Me@iCloud.com ", "imap.mail.me.com", ServersSource::KnownProvider),
        ("me@example", "imap.example", ServersSource::Guess),
        ("me", "imap.", ServersSource::Guess),
    ] {
        let (found, asked) = Internet::default().find_within(email, 20_000).await;
        assert_eq!(summary(&found), (host, source), "{email}");
        assert_eq!(found.servers, guess_servers(email));
        assert!(asked.is_empty(), "{email}: {asked:?}");
        // The real search answers these without any lookup as well.
        assert_eq!(find_servers(email).await, found);
    }
}

/// A domain that is its own mail exchange, or whose entry exists, is asked
/// for once; an exchange under a longer name is asked for in both forms.
#[tokio::test(flavor = "multi_thread")]
async fn the_exchanges_domain_is_asked_for_only_when_needed() {
    let (_, asked) = Internet::default().with_mx(&["mx.example.org"]).find_within(ANNA, 20_000).await;
    assert_eq!(asked_database(&asked), ["example.org"]);
    let (_, asked) = Internet::default().with_mx(&["mx1.eu.hoster.example"]).find_within(ANNA, 20_000).await;
    assert_eq!(asked_database(&asked), ["example.org", "eu.hoster.example", "hoster.example"]);
    let listed = Internet::default().with_mx(&["mx.hoster.example"]).with_file(DATABASE, "listed.example.org", "");
    let (_, asked) = listed.find_within(ANNA, 20_000).await;
    assert_eq!(asked_database(&asked), ["example.org"]);
}

#[tokio::test(flavor = "multi_thread")]
async fn redirects_stay_encrypted() {
    let moved = Internet::default().with_redirect(OWN, "https://www.hoster.example/conf.xml").with_file(
        "https://www.hoster.example/conf.xml",
        "imap.hoster.example",
        "",
    );
    let found = moved.find().await;
    assert_eq!(summary(&found), ("imap.hoster.example", ServersSource::MailDomain));
    assert!(found.outside_domain);
    let clear = Internet::default().with_redirect(OWN, "http://www.hoster.example/conf.xml").with_file(
        "http://www.hoster.example/conf.xml",
        "imap.hoster.example",
        "",
    );
    assert_eq!(clear.find().await.source, ServersSource::Guess);
}

/// An `autoconfig` host that takes a second and a half and then redirects.
fn with_slow_site() -> Internet {
    let mut internet = Internet::default().with_redirect(OWN, "https://later.example.org/conf.xml");
    internet.slow = Some(("//autoconfig.example.org", Duration::from_millis(1500)));
    internet
}

/// When a better source of the domain does not answer in time, the best that
/// did is taken, still without asking the database.
#[tokio::test(flavor = "multi_thread")]
async fn a_source_that_does_not_answer_does_not_hold_the_others() {
    let internet = with_slow_site().with_srv("srv.example.org").with_file(DATABASE, "listed.example.org", "");
    let started = std::time::Instant::now();
    let (found, asked) = internet.find_within(ANNA, 1000).await;
    assert_eq!(summary(&found), ("srv.example.org", ServersSource::ServiceRecords));
    assert!(asked_database(&asked).is_empty(), "{asked:?}");
    assert!(started.elapsed() < Duration::from_millis(1400), "{:?}", started.elapsed());
}

/// A website that hangs uses up only its own share of the time.
#[tokio::test(flavor = "multi_thread")]
async fn a_slow_site_leaves_time_for_the_database() {
    let started = std::time::Instant::now();
    let (found, _) = with_slow_site().with_file(DATABASE, "listed.example.org", "").find_within(ANNA, 1000).await;
    assert_eq!(summary(&found), ("listed.example.org", ServersSource::ProviderDatabase));
    let took = started.elapsed();
    assert!(took >= Duration::from_millis(600) && took < Duration::from_millis(1400), "{took:?}");
    assert!(OWN_LIMIT < LIMIT && LIMIT == Duration::from_secs(5));
}

/// All lookups together keep to the limit when the database hangs as well.
#[tokio::test(flavor = "multi_thread")]
async fn a_slow_database_ends_in_the_guess() {
    let mut internet = Internet::default().with_file(DATABASE, "listed.example.org", "");
    internet.slow = Some(("//autoconfig.", Duration::from_millis(1500)));
    let started = std::time::Instant::now();
    let (found, asked) = internet.find_within(ANNA, 1000).await;
    assert_eq!(found.source, ServersSource::Guess);
    assert_eq!(asked_database(&asked), ["example.org"]);
    assert!(started.elapsed() < Duration::from_millis(1400), "{:?}", started.elapsed());
}

/// A search nobody waits for any more follows no redirect and does not go on
/// to the database.
#[tokio::test(flavor = "multi_thread")]
async fn a_dropped_search_asks_for_nothing_more() {
    let net = Arc::new(with_slow_site());
    let limit = Duration::from_secs(20);
    let search = Search { http: net.clone(), dns: net.clone(), own_limit: limit, limit };
    assert!(tokio::time::timeout(Duration::from_millis(300), search.find(ANNA)).await.is_err());
    tokio::time::sleep(Duration::from_millis(1800)).await;
    let asked = net.asked.lock().unwrap().clone();
    assert!(asked.iter().any(|url| url == OWN) && !asked.iter().any(|url| url.contains("later")), "{asked:?}");
    assert!(asked_database(&asked).is_empty(), "{asked:?}");
}
