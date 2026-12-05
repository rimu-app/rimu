//! Recognising domains whose mail is hosted by Google.
//!
//! A custom domain (for example a Google Workspace one) can have its mail run
//! by Google; such an account needs Gmail's servers and an app password. The
//! domain's MX records tell: they point at hosts under `google.com` or
//! `googlemail.com`. The lookup is best effort and never an error: anything
//! that goes wrong counts as "not Google".

use std::time::Duration;

use rimu_logo::UdpResolver;

/// Limit for the whole MX lookup across the system's nameservers.
const LOOKUP_TIMEOUT: Duration = Duration::from_secs(3);

/// Host suffixes (with the leading dot) of Google's mail exchanges.
const GOOGLE_MX_SUFFIXES: &[&str] = &[".google.com", ".googlemail.com"];

/// Domains known to be Google's without a lookup.
const GOOGLE_DOMAINS: &[&str] = &["gmail.com", "googlemail.com"];

/// What an address tells before any network lookup.
#[derive(Debug, Clone, PartialEq, Eq)]
enum Shortcut {
    /// The answer is already known.
    Known(bool),
    /// The domain (trimmed, lowercase, non-empty) has to be looked up.
    Lookup(String),
}

/// Decide what can be said about an address without the network.
///
/// Input: an e-mail address. Takes the part after the last `@`, trimmed and
/// lowercased. Returns `Known(false)` when there is no `@` or the domain is
/// empty, `Known(true)` for Gmail's own domains, otherwise `Lookup(domain)`.
fn classify(email: &str) -> Shortcut {
    let Some((_, domain)) = email.rsplit_once('@') else {
        return Shortcut::Known(false);
    };
    let domain = domain.trim().to_lowercase();
    if domain.is_empty() {
        Shortcut::Known(false)
    } else if GOOGLE_DOMAINS.contains(&domain.as_str()) {
        Shortcut::Known(true)
    } else {
        Shortcut::Lookup(domain)
    }
}

/// Whether a mail exchange host belongs to Google.
///
/// Input: an MX host name; case is ignored, as are surrounding whitespace and
/// one trailing dot. Returns true when it ends with `.google.com` or
/// `.googlemail.com` (the bare domains themselves do not count).
fn is_google_mail_exchange(host: &str) -> bool {
    let host = host.trim().to_lowercase();
    let host = host.strip_suffix('.').unwrap_or(&host);
    GOOGLE_MX_SUFFIXES.iter().any(|suffix| host.ends_with(suffix))
}

/// Look up a domain's MX records and check them against Google's.
///
/// Input: a domain. The lookup is `rimu-logo`'s blocking DNS client (the
/// system's nameservers, UDP), run on a blocking thread and limited to
/// [`LOOKUP_TIMEOUT`]. Returns true when any exchange host is Google's;
/// false for no records or any failure.
async fn lookup_is_google(domain: String) -> bool {
    let lookup = tokio::task::spawn_blocking(move || UdpResolver::system().mx(&domain, LOOKUP_TIMEOUT));
    match lookup.await {
        Ok(Ok(hosts)) => hosts.iter().any(|host| is_google_mail_exchange(host)),
        Ok(Err(_)) | Err(_) => false,
    }
}

/// Whether an address's domain gets its mail through Google.
///
/// Input: an e-mail address. `gmail.com` and `googlemail.com` are true
/// without a lookup; any other domain is true when one of its MX records
/// points at Google. Returns false for a malformed address, for any lookup
/// failure and when the lookup takes longer than three seconds. Never panics.
pub async fn mail_hosted_by_google(email: &str) -> bool {
    match classify(email) {
        Shortcut::Known(answer) => answer,
        Shortcut::Lookup(domain) => {
            tokio::time::timeout(LOOKUP_TIMEOUT, lookup_is_google(domain)).await.unwrap_or(false)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn google_exchanges_match() {
        for host in [
            "aspmx.l.google.com",
            "alt1.aspmx.l.google.com.",
            "smtp.google.com",
            "ASPMX.L.GOOGLE.COM",
            "aspmx2.googlemail.com",
            "  aspmx.l.google.com \n",
        ] {
            assert!(is_google_mail_exchange(host), "{host}");
        }
    }

    #[test]
    fn other_exchanges_do_not_match() {
        for host in ["google.com", "notgoogle.com", "google.com.evil.example", "mx.example.org", ""] {
            assert!(!is_google_mail_exchange(host), "{host}");
        }
    }

    #[test]
    fn gmail_domains_are_known_without_lookup() {
        assert_eq!(classify("me@gmail.com"), Shortcut::Known(true));
        assert_eq!(classify("me@googlemail.com"), Shortcut::Known(true));
        assert_eq!(classify(" Someone@GMAIL.com "), Shortcut::Known(true));
    }

    #[test]
    fn other_domains_are_looked_up() {
        assert_eq!(classify("me@example.org"), Shortcut::Lookup("example.org".to_string()));
        assert_eq!(classify("a@b@Example.ORG"), Shortcut::Lookup("example.org".to_string()));
    }

    #[test]
    fn malformed_addresses_are_not_google() {
        assert_eq!(classify("no-at-sign"), Shortcut::Known(false));
        assert_eq!(classify("me@"), Shortcut::Known(false));
        assert_eq!(classify(""), Shortcut::Known(false));
    }
}
