//! Personal mail providers: their senders are people, not companies.
//!
//! A sender at one of these domains gets initials and is never looked up, so
//! no lookup ever reveals that the user hears from someone with, say, a Gmail
//! address. This is the one list; edit it here.

use crate::domain::organisational_domain;

/// Personal mail domains, matched exactly and with any subdomain
/// (`mail.example.com` matches `example.com`).
const PERSONAL_DOMAINS: &[&str] = &[
    // Google
    "gmail.com",
    "googlemail.com",
    // Apple
    "icloud.com",
    "me.com",
    "mac.com",
    // Microsoft
    "outlook.com",
    "hotmail.com",
    "live.com",
    "msn.com",
    // Yahoo and AOL (yahoo.<tld> is in PERSONAL_FAMILIES)
    "ymail.com",
    "rocketmail.com",
    "aol.com",
    // Proton
    "proton.me",
    "protonmail.com",
    "protonmail.ch",
    "pm.me",
    // German, Russian and other regional webmail (gmx.<tld> and
    // yandex.<tld> are in PERSONAL_FAMILIES)
    "web.de",
    "mail.ru",
    "bk.ru",
    "list.ru",
    "inbox.ru",
    "ya.ru",
    "rambler.ru",
    // Independent providers
    "fastmail.com",
    "fastmail.fm",
    "hey.com",
    "tutanota.com",
    "tuta.io",
    "zohomail.com",
    // Asia
    "qq.com",
    "163.com",
    "126.com",
    "naver.com",
    // Europe
    "seznam.cz",
    "libero.it",
    "orange.fr",
    "free.fr",
    "t-online.de",
    // Internet service providers
    "comcast.net",
    "verizon.net",
    "att.net",
    "btinternet.com",
];

/// Providers that are personal under every top-level domain they own:
/// the organisational domain's first label (`yahoo` in `yahoo.co.uk`).
const PERSONAL_FAMILIES: &[&str] = &["yahoo", "gmx", "yandex"];

/// Whether a domain belongs to a personal mail provider.
///
/// Input: a lower-cased ASCII domain. Returns true when it equals or is a
/// subdomain of an entry in [`PERSONAL_DOMAINS`], or when its organisational
/// domain is `<family>.<suffix>` for a name in [`PERSONAL_FAMILIES`]
/// (`yahoo.com`, `mail.yahoo.co.uk`, `gmx.net`, `yandex.ru`).
pub fn is_personal_provider(domain: &str) -> bool {
    let listed = PERSONAL_DOMAINS
        .iter()
        .any(|entry| domain == *entry || domain.strip_suffix(entry).is_some_and(|rest| rest.ends_with('.')));
    if listed {
        return true;
    }
    let org = organisational_domain(domain);
    let first = org.split('.').next().unwrap_or_default();
    PERSONAL_FAMILIES.contains(&first)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn listed_domains_and_subdomains_are_personal() {
        for domain in ["gmail.com", "mail.gmail.com", "pm.me", "t-online.de", "x.y.icloud.com", "btinternet.com"] {
            assert!(is_personal_provider(domain), "{domain}");
        }
    }

    #[test]
    fn families_match_any_suffix() {
        for domain in
            ["yahoo.com", "yahoo.co.uk", "mail.yahoo.co.jp", "gmx.net", "gmx.de", "yandex.ru", "yandex.com.tr"]
        {
            assert!(is_personal_provider(domain), "{domain}");
        }
    }

    #[test]
    fn company_domains_are_not_personal() {
        for domain in ["example.com", "notgmail.com", "gmail.com.evil.io", "yahoo.example.com", "paypal.co.uk"] {
            assert!(!is_personal_provider(domain), "{domain}");
        }
    }
}
