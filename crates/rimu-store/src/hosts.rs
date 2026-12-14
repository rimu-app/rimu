//! Deciding which mail service a server host belongs to.
//!
//! One rule for every place that asks "is this Gmail's host": a host
//! belongs to a domain when it is the domain or a name under it, compared
//! label by label, so `imap.notgmail.com` and `gmail.com.evil.example` are
//! not Gmail's.

/// The domains whose hosts are Gmail's.
const GMAIL_DOMAINS: &[&str] = &["gmail.com", "googlemail.com"];

/// Whether a host is a domain or a proper subdomain of it.
///
/// Inputs: the host as typed or stored and the domain, lower-case without
/// a trailing dot. The host is trimmed of surrounding whitespace, lowercased
/// (ASCII) and loses one trailing dot. Returns true when it equals the
/// domain or ends with `.` followed by the domain; false otherwise,
/// including for an empty host.
pub fn host_is_or_under(host: &str, domain: &str) -> bool {
    let host = host.trim().to_ascii_lowercase();
    let host = host.strip_suffix('.').unwrap_or(&host);
    host == domain || host.strip_suffix(domain).is_some_and(|head| head.ends_with('.') && head.len() > 1)
}

/// Whether a host is one of Gmail's (`gmail.com`, `googlemail.com` or a
/// host under either).
///
/// Input: the host as typed or stored. Returns the result of
/// [`host_is_or_under`] for either domain.
pub fn is_gmail_host(host: &str) -> bool {
    GMAIL_DOMAINS.iter().any(|domain| host_is_or_under(host, domain))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Gmail's hosts in any case and with a trailing dot are Gmail's; names
    /// that only share letters with them are not.
    #[test]
    fn only_gmails_own_hosts_are_gmail() {
        for host in ["imap.gmail.com", "gmail.com", "IMAP.GMAIL.COM.", "imap.googlemail.com", " smtp.gmail.com "] {
            assert!(is_gmail_host(host), "{host}");
        }
        for host in [
            "notgmail.com",
            "imap.notgmail.com",
            "gmail.com.evil.example",
            "imap.gmail.com.evil.example",
            "mygmail.co",
            ".gmail.com",
            "",
            ".",
        ] {
            assert!(!is_gmail_host(host), "{host:?}");
        }
    }

    /// The domain itself and names under it match; a longer label does not.
    #[test]
    fn a_host_is_or_is_under_a_domain_by_whole_labels() {
        assert!(host_is_or_under("outlook.com", "outlook.com"));
        assert!(host_is_or_under("a.b.outlook.com", "outlook.com"));
        assert!(!host_is_or_under("hotoutlook.com", "outlook.com"));
        assert!(!host_is_or_under("outlook.com.example", "outlook.com"));
    }
}
