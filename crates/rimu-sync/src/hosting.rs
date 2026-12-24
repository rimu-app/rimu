//! Recognising domains whose mail is hosted by Google or by Microsoft.
//!
//! A custom domain (for example a Google Workspace one) can have its mail run
//! by Google; such an account needs Gmail's servers and an app password. The
//! domain's MX records tell: they point at hosts under `google.com` or
//! `googlemail.com`. A domain on Microsoft 365 has MX records under
//! `outlook.com` (`*.mail.protection.outlook.com`); such an account needs
//! sign-in with Microsoft, which Rimu does not have yet. The lookup is best
//! effort and never an error: anything that goes wrong counts as "no".

use std::time::Duration;

use rimu_logo::UdpResolver;

/// Limit for the whole MX lookup across the system's nameservers.
const LOOKUP_TIMEOUT: Duration = Duration::from_secs(3);

/// Host suffixes (with the leading dot) of Google's mail exchanges.
const GOOGLE_MX_SUFFIXES: &[&str] = &[".google.com", ".googlemail.com"];

/// Domains known to be Google's without a lookup.
const GOOGLE_DOMAINS: &[&str] = &["gmail.com", "googlemail.com"];

/// Host suffixes (with the leading dot) of Microsoft's mail exchanges:
/// Microsoft 365 (`*.mail.protection.outlook.com`) and Outlook.com
/// (`*.olc.protection.outlook.com`), both under `.outlook.com`.
const MICROSOFT_MX_SUFFIXES: &[&str] = &[".mail.protection.outlook.com", ".olc.protection.outlook.com", ".outlook.com"];

/// Domains known to be Microsoft's without a lookup.
const MICROSOFT_DOMAINS: &[&str] = &["outlook.com", "hotmail.com", "live.com", "msn.com"];

/// A mail host recognised by its domains and its MX records.
#[derive(Debug, Clone, Copy)]
struct MailHost {
    /// Domains known to be this host's without a lookup.
    domains: &'static [&'static str],
    /// Suffixes (with the leading dot) of this host's mail exchanges.
    mx_suffixes: &'static [&'static str],
}

/// Google: Gmail and Google Workspace.
const GOOGLE: MailHost = MailHost { domains: GOOGLE_DOMAINS, mx_suffixes: GOOGLE_MX_SUFFIXES };

/// Microsoft: Outlook.com and Microsoft 365.
const MICROSOFT: MailHost = MailHost { domains: MICROSOFT_DOMAINS, mx_suffixes: MICROSOFT_MX_SUFFIXES };

/// Who runs a domain's mail exchanges, when it is one Rimu treats specially.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ExchangeHost {
    /// Google (Gmail, Google Workspace).
    Google,
    /// Microsoft (Outlook.com, Microsoft 365).
    Microsoft,
}

/// Who runs the mail exchanges of a domain.
///
/// Input: the exchange hosts. Returns Google or Microsoft when any of them
/// is theirs (Google first, as the app asks), `None` for anyone else.
pub(crate) fn exchange_host(exchanges: &[String]) -> Option<ExchangeHost> {
    let any_of = |mail_host: &MailHost| exchanges.iter().any(|host| is_mail_exchange_of(mail_host, host));
    if any_of(&GOOGLE) {
        Some(ExchangeHost::Google)
    } else if any_of(&MICROSOFT) {
        Some(ExchangeHost::Microsoft)
    } else {
        None
    }
}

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
/// Inputs: the mail host asked about and an e-mail address. Takes the part
/// after the last `@`, trimmed and lowercased. Returns `Known(false)` when
/// there is no `@` or the domain is empty, `Known(true)` for the host's own
/// domains (Gmail's for Google), otherwise `Lookup(domain)`.
fn classify(mail_host: &MailHost, email: &str) -> Shortcut {
    let Some((_, domain)) = email.rsplit_once('@') else {
        return Shortcut::Known(false);
    };
    let domain = domain.trim().to_lowercase();
    if domain.is_empty() {
        Shortcut::Known(false)
    } else if mail_host.domains.contains(&domain.as_str()) {
        Shortcut::Known(true)
    } else {
        Shortcut::Lookup(domain)
    }
}

/// Whether a mail exchange host belongs to a mail host.
///
/// Inputs: the mail host and an MX host name; case is ignored, as are
/// surrounding whitespace and one trailing dot. Returns true when the name
/// ends with one of the host's suffixes (for Google `.google.com` or
/// `.googlemail.com`; the bare domains themselves do not count).
fn is_mail_exchange_of(mail_host: &MailHost, host: &str) -> bool {
    let host = host.trim().to_lowercase();
    let host = host.strip_suffix('.').unwrap_or(&host);
    mail_host.mx_suffixes.iter().any(|suffix| host.ends_with(suffix))
}

/// Look up a domain's MX records and check them against a mail host's.
///
/// Inputs: the mail host and a domain. The lookup is `rimu-logo`'s blocking
/// DNS client (the system's nameservers, UDP), run on a blocking thread and
/// limited to [`LOOKUP_TIMEOUT`]. Returns true when any exchange host is the
/// mail host's; false for no records or any failure.
async fn lookup_is(mail_host: MailHost, domain: String) -> bool {
    let lookup = tokio::task::spawn_blocking(move || UdpResolver::system().mx(&domain, LOOKUP_TIMEOUT));
    match lookup.await {
        Ok(Ok(hosts)) => hosts.iter().any(|host| is_mail_exchange_of(&mail_host, host)),
        Ok(Err(_)) | Err(_) => false,
    }
}

/// Whether an address's domain gets its mail through a mail host.
///
/// Inputs: the mail host and an e-mail address. The host's own domains are
/// true without a lookup; any other domain is true when one of its MX
/// records points at the host. Returns false for a malformed address, for
/// any lookup failure and when the lookup takes longer than three seconds.
async fn mail_hosted_by(mail_host: MailHost, email: &str) -> bool {
    match classify(&mail_host, email) {
        Shortcut::Known(answer) => answer,
        Shortcut::Lookup(domain) => {
            tokio::time::timeout(LOOKUP_TIMEOUT, lookup_is(mail_host, domain)).await.unwrap_or(false)
        }
    }
}

/// Whether an address's domain gets its mail through Google.
///
/// Input: an e-mail address. `gmail.com` and `googlemail.com` are true
/// without a lookup; any other domain is true when one of its MX records
/// points at Google. Returns false for a malformed address, for any lookup
/// failure and when the lookup takes longer than three seconds. Never panics.
pub async fn mail_hosted_by_google(email: &str) -> bool {
    mail_hosted_by(GOOGLE, email).await
}

/// Whether an address's domain gets its mail through Microsoft (Outlook.com
/// or Microsoft 365).
///
/// Input: an e-mail address. `outlook.com`, `hotmail.com`, `live.com` and
/// `msn.com` are true without a lookup; any other domain is true when one of
/// its MX records ends in `.mail.protection.outlook.com`,
/// `.olc.protection.outlook.com` or `.outlook.com`. Returns false for a
/// malformed address, for any lookup failure and when the lookup takes
/// longer than three seconds. Never panics.
pub async fn mail_hosted_by_microsoft(email: &str) -> bool {
    mail_hosted_by(MICROSOFT, email).await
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
            assert!(is_mail_exchange_of(&GOOGLE, host), "{host}");
        }
    }

    #[test]
    fn other_exchanges_do_not_match() {
        for host in ["google.com", "notgoogle.com", "google.com.evil.example", "mx.example.org", ""] {
            assert!(!is_mail_exchange_of(&GOOGLE, host), "{host}");
        }
    }

    #[test]
    fn gmail_domains_are_known_without_lookup() {
        assert_eq!(classify(&GOOGLE, "me@gmail.com"), Shortcut::Known(true));
        assert_eq!(classify(&GOOGLE, "me@googlemail.com"), Shortcut::Known(true));
        assert_eq!(classify(&GOOGLE, " Someone@GMAIL.com "), Shortcut::Known(true));
    }

    #[test]
    fn other_domains_are_looked_up() {
        assert_eq!(classify(&GOOGLE, "me@example.org"), Shortcut::Lookup("example.org".to_string()));
        assert_eq!(classify(&GOOGLE, "a@b@Example.ORG"), Shortcut::Lookup("example.org".to_string()));
    }

    #[test]
    fn malformed_addresses_are_not_google() {
        assert_eq!(classify(&GOOGLE, "no-at-sign"), Shortcut::Known(false));
        assert_eq!(classify(&GOOGLE, "me@"), Shortcut::Known(false));
        assert_eq!(classify(&GOOGLE, ""), Shortcut::Known(false));
    }

    #[test]
    fn microsoft_exchanges_match() {
        for host in [
            "example-org.mail.protection.outlook.com",
            "hotmail-com.olc.protection.outlook.com.",
            "EXAMPLE-ORG.MAIL.PROTECTION.OUTLOOK.COM",
            "  example-org.mail.protection.outlook.com \n",
            "mx1.outlook.com",
        ] {
            assert!(is_mail_exchange_of(&MICROSOFT, host), "{host}");
        }
    }

    #[test]
    fn other_exchanges_are_not_microsoft() {
        for host in ["outlook.com", "notoutlook.com", "outlook.com.evil.example", "aspmx.l.google.com", ""] {
            assert!(!is_mail_exchange_of(&MICROSOFT, host), "{host}");
        }
    }

    #[test]
    fn microsoft_domains_are_known_without_lookup() {
        for email in ["me@outlook.com", "me@hotmail.com", "me@live.com", " Someone@MSN.com "] {
            assert_eq!(classify(&MICROSOFT, email), Shortcut::Known(true), "{email}");
        }
        assert_eq!(classify(&MICROSOFT, "me@gmail.com"), Shortcut::Lookup("gmail.com".to_string()));
        assert_eq!(classify(&GOOGLE, "me@outlook.com"), Shortcut::Lookup("outlook.com".to_string()));
        assert_eq!(classify(&MICROSOFT, "me@"), Shortcut::Known(false));
    }
}
