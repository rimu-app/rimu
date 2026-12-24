//! Which domain a sender's logo is looked up for.

use url::Host;

use crate::providers::is_personal_provider;

/// Second-level labels that, under a two-letter country TLD, form a public
/// suffix of their own (`co.uk`, `com.au`, `ne.jp`).
const SECOND_LEVEL_SUFFIXES: &[&str] = &["co", "com", "net", "org", "ac", "gov", "edu", "ne", "or"];

/// The domain to look a sender's logo up for.
///
/// Input: an e-mail address. Takes the part after the last `@` and
/// normalises it with [`normalize_domain`]. Returns `None` when there is no
/// `@` or the domain is empty, invalid, an IP literal, or belongs to a
/// personal mail provider.
pub fn logo_domain(email: &str) -> Option<String> {
    let (_, domain) = email.rsplit_once('@')?;
    normalize_domain(domain)
}

/// Normalise a lookup domain.
///
/// Input: a domain as given (any case, maybe with a trailing dot or an
/// internationalised name). Trims it, lower-cases it, drops a trailing dot,
/// converts an IDN to its ASCII (`xn--`) form and reduces it to its
/// organisational domain (`mail.example.com` becomes `example.com`), so
/// that subdomains are never looked up. Returns `None` when the
/// result is empty, an IP literal, not a valid host name (letters, digits,
/// hyphens and dots; at least two labels; labels of 1 to 63 characters that
/// neither start nor end with a hyphen; at most 253 characters), or a
/// personal mail provider.
pub fn normalize_domain(domain: &str) -> Option<String> {
    let ascii = ascii_host(domain)?;
    if is_personal_provider(&ascii) {
        return None;
    }
    // Only the organisational domain is ever looked up. A sender could
    // otherwise use a different subdomain for every recipient and learn from
    // the logo request who displayed their mail, and from which address.
    let organisation = organisational_domain(&ascii);
    if is_personal_provider(&organisation) {
        return None;
    }
    Some(organisation)
}

/// A host name in the form it is looked up and compared.
///
/// Input: a name as given (any case, maybe with a trailing dot or
/// international). Returns it trimmed, lower-cased, without the trailing
/// dot and in ASCII (`xn--`); `None` when it is empty, an IP address or not
/// a valid host name of at least two labels (letters, digits, hyphens and
/// dots; labels of 1 to 63 characters that neither start nor end with a
/// hyphen; at most 253 characters).
pub fn ascii_host(name: &str) -> Option<String> {
    let trimmed = name.trim().trim_end_matches('.');
    if trimmed.is_empty() || trimmed.starts_with('[') {
        return None;
    }
    let ascii = match Host::parse(trimmed).ok()? {
        Host::Domain(name) => name.to_ascii_lowercase(),
        Host::Ipv4(_) | Host::Ipv6(_) => return None,
    };
    is_hostname(&ascii).then_some(ascii)
}

/// Whether a lower-cased ASCII string is a plain DNS host name.
///
/// Input: the candidate. Returns true for at least two labels of letters,
/// digits and hyphens, each 1 to 63 long and not starting or ending with a
/// hyphen, with a total length of at most 253 and a top-level label that is
/// not all digits.
fn is_hostname(name: &str) -> bool {
    if name.len() > 253 {
        return false;
    }
    let labels: Vec<&str> = name.split('.').collect();
    let valid_labels = labels.iter().all(|label| {
        (1..=63).contains(&label.len())
            && !label.starts_with('-')
            && !label.ends_with('-')
            && label.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
    });
    let tld_is_numeric = labels.last().is_some_and(|tld| tld.bytes().all(|b| b.is_ascii_digit()));
    labels.len() >= 2 && valid_labels && !tld_is_numeric
}

/// The organisational domain of a host name, kept deliberately simple.
///
/// Input: a lower-cased domain. Returns its last two labels, or its last
/// three when the top-level label has two letters (a country) and the label
/// before it is a common second-level suffix (`co`, `com`, `net`, `org`,
/// `ac`, `gov`, `edu`, `ne`, `or`), as in `example.co.uk`. A domain with no
/// more labels than that is returned as is. This is not the Public Suffix
/// List: rarer suffixes (`*.pvt.k12.ma.us`) just yield a broader domain.
pub fn organisational_domain(domain: &str) -> String {
    let labels: Vec<&str> = domain.split('.').collect();
    let count = labels.len();
    let keep = if count >= 3 && labels[count - 1].len() == 2 && SECOND_LEVEL_SUFFIXES.contains(&labels[count - 2]) {
        3
    } else {
        2
    };
    labels[count.saturating_sub(keep)..].join(".")
}

/// The domains to try for a lookup, most specific first.
///
/// Input: a normalised domain. Returns the domain itself, then its
/// organisational domain when that differs (`mail.example.co.uk`, then
/// `example.co.uk`).
pub fn candidates(domain: &str) -> Vec<String> {
    let org = organisational_domain(domain);
    if org == domain {
        vec![domain.to_string()]
    } else {
        vec![domain.to_string(), org]
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn domains_come_from_the_last_at_sign() {
        assert_eq!(logo_domain("News <news@Mail.Example.COM.>").as_deref(), None, "angle brackets are not stripped");
        assert_eq!(logo_domain("news@Mail.Example.COM.").as_deref(), Some("example.com"), "subdomains are dropped");
        assert_eq!(logo_domain("\"a@b\"@example.org ").as_deref(), Some("example.org"));
        assert_eq!(logo_domain("no-at-sign.com"), None);
        assert_eq!(logo_domain("someone@"), None);
        assert_eq!(logo_domain("someone@ . "), None);
    }

    #[test]
    fn invalid_hosts_and_ip_literals_are_refused() {
        for bad in [
            "localhost",
            "exa mple.com",
            "-bad.com",
            "bad-.com",
            "under_score.com",
            "a..b.com",
            "127.0.0.1",
            "[::1]",
            "[IPv6:::1]",
            "0x7f.1",
            "example.123",
            &format!("{}.com", "a".repeat(64)),
        ] {
            assert_eq!(normalize_domain(bad), None, "{bad}");
        }
        assert_eq!(normalize_domain(&format!("{}.com", "a".repeat(63))).map(|d| d.len()), Some(67));
    }

    #[test]
    fn international_names_become_ascii() {
        assert_eq!(normalize_domain("Bücher.example").as_deref(), Some("xn--bcher-kva.example"));
        assert_eq!(logo_domain("info@пример.рф").as_deref(), Some("xn--e1afmkfd.xn--p1ai"));
    }

    #[test]
    fn host_names_keep_their_subdomain() {
        assert_eq!(ascii_host(" IMAP.Gmail.com. ").as_deref(), Some("imap.gmail.com"));
        assert_eq!(ascii_host("почта.пример.рф").as_deref(), Some("xn--80a1acny.xn--e1afmkfd.xn--p1ai"));
        for bad in ["", ".", "localhost", "10.0.0.1", "[::1]", "a_b.example.org", "a.example:993", "a.example/x"] {
            assert_eq!(ascii_host(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn personal_providers_have_no_logo_domain() {
        assert_eq!(logo_domain("friend@gmail.com"), None);
        assert_eq!(logo_domain("friend@yahoo.co.uk"), None);
        assert_eq!(logo_domain("billing@paypal.com").as_deref(), Some("paypal.com"));
    }

    #[test]
    fn organisational_domains() {
        assert_eq!(organisational_domain("example.com"), "example.com");
        assert_eq!(organisational_domain("mail.news.example.com"), "example.com");
        assert_eq!(organisational_domain("mail.example.co.uk"), "example.co.uk");
        assert_eq!(organisational_domain("shop.example.com.au"), "example.com.au");
        assert_eq!(organisational_domain("a.example.ne.jp"), "example.ne.jp");
        assert_eq!(organisational_domain("co.uk"), "co.uk");
        assert_eq!(organisational_domain("mail.co.example"), "co.example", "suffix rule needs a country TLD");
    }

    #[test]
    fn candidates_go_from_specific_to_organisational() {
        assert_eq!(candidates("example.com"), vec!["example.com"]);
        assert_eq!(candidates("mail.example.co.uk"), vec!["mail.example.co.uk", "example.co.uk"]);
    }
}
