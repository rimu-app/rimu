//! A parsed tracker list and the URL matching against it.
//!
//! Matching is cheap and bounded: the URL is parsed once (WHATWG rules, so
//! the host is lower-cased, IDNA-encoded and the path has its dot segments
//! resolved), then each suffix of the host (`a.b.example.com`,
//! `b.example.com`, `example.com`, `com`) is looked up in a hash map, and
//! only the few rules stored under a suffix are compared, by plain string
//! prefix and substring tests. No pattern language is read from the list.

use std::collections::HashMap;
use std::sync::{Arc, OnceLock};

use url::{Host, Url};

use super::parse::{parse, ListError};

/// The list compiled into the app (`trackers/trackers.txt`).
pub const BUNDLED_TRACKER_LIST: &str = include_str!("../../trackers/trackers.txt");

/// One `match` line, stored under its host suffix.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Rule {
    /// The path must start with this (empty: any path). Case-sensitive.
    pub(crate) path_prefix: String,
    /// When present, the path and query (`/p?q`) must contain this.
    pub(crate) contains: Option<String>,
    /// Index into [`TrackerList::vendors`].
    pub(crate) vendor: usize,
}

/// Known email trackers: vendor names and URL patterns.
///
/// Built with [`TrackerList::parse`] or [`TrackerList::bundled`]; never
/// changes afterwards, so it is shared behind an [`Arc`].
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct TrackerList {
    /// The list revision; a larger number is a newer list.
    pub(crate) revision: u64,
    /// The list date, `YYYY-MM-DD`.
    pub(crate) updated: String,
    /// Vendor display names, in file order.
    pub(crate) vendors: Vec<String>,
    /// Rules by host suffix.
    pub(crate) by_host: HashMap<String, Vec<Rule>>,
    /// Number of `match` lines.
    pub(crate) pattern_count: usize,
}

impl TrackerList {
    /// Parse a list in Shide's format (see [`crate::trackers`]).
    ///
    /// Input: the file text. Returns the list, or why it was refused.
    pub fn parse(text: &str) -> Result<Self, ListError> {
        parse(text)
    }

    /// The list compiled into this build, parsed once and shared.
    ///
    /// Returns the same [`Arc`] on every call. Panics only if the bundled
    /// file is invalid, which the crate's tests rule out.
    pub fn bundled() -> Arc<TrackerList> {
        static BUNDLED: OnceLock<Arc<TrackerList>> = OnceLock::new();
        Arc::clone(BUNDLED.get_or_init(|| {
            Arc::new(TrackerList::parse(BUNDLED_TRACKER_LIST).expect("the bundled tracker list is valid"))
        }))
    }

    /// The revision: a whole number that grows with every published list.
    ///
    /// Returns it.
    pub fn revision(&self) -> u64 {
        self.revision
    }

    /// The date of the list, `YYYY-MM-DD`.
    ///
    /// Returns it.
    pub fn updated(&self) -> &str {
        &self.updated
    }

    /// How many vendors the list names.
    ///
    /// Returns the count.
    pub fn vendor_count(&self) -> usize {
        self.vendors.len()
    }

    /// How many URL patterns (`match` lines) the list has.
    ///
    /// Returns the count.
    pub fn pattern_count(&self) -> usize {
        self.pattern_count
    }

    /// The vendor whose pattern matches a URL.
    ///
    /// Input: an absolute `http:` or `https:` URL, or a protocol-relative
    /// `//host/...` one (read as `https:`). The host must be a name (IP
    /// literals never match). Each suffix of the host is looked up, longest
    /// first; under a suffix, a rule matches when the path starts with its
    /// prefix and, if it has a `contains` text, the path and query contain
    /// it. Returns the first matching vendor's display name, or `None`
    /// (also for anything that does not parse as such a URL).
    pub fn vendor_for(&self, url: &str) -> Option<&str> {
        let (parsed, host) = parse_remote(url)?;
        let path = parsed.path();
        let path_and_query = match parsed.query() {
            Some(query) => format!("{path}?{query}"),
            None => path.to_string(),
        };
        let mut suffix = host.as_str();
        loop {
            if let Some(rules) = self.by_host.get(suffix) {
                let hit = rules.iter().find(|rule| {
                    path.starts_with(&rule.path_prefix)
                        && rule.contains.as_deref().is_none_or(|needle| path_and_query.contains(needle))
                });
                if let Some(rule) = hit {
                    return self.vendors.get(rule.vendor).map(String::as_str);
                }
            }
            suffix = suffix.split_once('.')?.1;
        }
    }
}

/// Parse a remote image URL and take its host name.
///
/// Input: an absolute `http:`/`https:` URL or a protocol-relative one (read
/// as `https:`). Returns the parsed URL and its lower-case host name without
/// a trailing dot, or `None` for another scheme, an IP literal or text that
/// does not parse.
fn parse_remote(url: &str) -> Option<(Url, String)> {
    let trimmed = url.trim();
    let parsed = if trimmed.starts_with("//") {
        Url::parse(&format!("https:{trimmed}")).ok()?
    } else {
        Url::parse(trimmed).ok()?
    };
    match parsed.scheme() {
        "http" | "https" => {}
        // Open-ended: every other scheme never reaches the network as an image.
        _ => return None,
    }
    let host = match parsed.host()? {
        Host::Domain(name) => name.trim_end_matches('.').to_string(),
        Host::Ipv4(_) | Host::Ipv6(_) => return None,
    };
    Some((parsed, host))
}

/// The host of a remote URL, as shown to the user for a blocked tracker.
///
/// Input: an `http:`/`https:` or protocol-relative URL. Returns the
/// lower-case host (an IP literal as written by the URL parser), or `None`
/// when the text has no such host.
pub(crate) fn host_of(url: &str) -> Option<String> {
    let trimmed = url.trim();
    let parsed = if trimmed.starts_with("//") {
        Url::parse(&format!("https:{trimmed}")).ok()?
    } else {
        Url::parse(trimmed).ok()?
    };
    match parsed.scheme() {
        "http" | "https" => parsed.host_str().map(|host| host.trim_end_matches('.').to_string()),
        // Open-ended: other schemes have no host worth showing.
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A list with a few patterns, for matching tests.
    ///
    /// Returns the parsed list.
    fn sample() -> TrackerList {
        TrackerList::parse(
            "shide-tracker-list 1\nrevision 7\nupdated 2026-12-01\n\
             vendor Mailchimp\nmatch list-manage.com/track/open\n\
             vendor Whole host\nmatch pixel.example\n\
             vendor Needle\nmatch mail.example.org/o contains id=\n\
             vendor Deep\nmatch t.mail.example.org\n",
        )
        .unwrap()
    }

    #[test]
    fn host_suffix_and_path_prefix() {
        let list = sample();
        let vendor = |url: &str| list.vendor_for(url).map(str::to_string);
        assert_eq!(vendor("https://us1.list-manage.com/track/open.php?u=1").as_deref(), Some("Mailchimp"));
        assert_eq!(vendor("http://list-manage.com/track/open").as_deref(), Some("Mailchimp"));
        assert_eq!(vendor("HTTPS://US1.LIST-MANAGE.COM/track/open").as_deref(), Some("Mailchimp"), "host case");
        assert_eq!(vendor("//x.list-manage.com/track/open"), Some("Mailchimp".into()), "protocol-relative");
        assert_eq!(vendor("https://list-manage.com.:443/a/../track/open"), Some("Mailchimp".into()), "normalised");
        assert_eq!(vendor("https://list-manage.com/track/click"), None, "other path");
        assert_eq!(vendor("https://list-manage.com/TRACK/open"), None, "paths are case-sensitive");
        assert_eq!(vendor("https://notlist-manage.com/track/open"), None, "label boundary");
        assert_eq!(vendor("https://list-manage.com.evil.example/track/open"), None, "suffix, not substring");
        assert_eq!(vendor("https://a.pixel.example/"), Some("Whole host".into()));
        assert_eq!(vendor("https://pixel.example"), Some("Whole host".into()));
        assert_eq!(vendor("https://mail.example.org/o/1?id=2"), Some("Needle".into()));
        assert_eq!(vendor("https://mail.example.org/o/1?x=2"), None, "needle missing");
        assert_eq!(vendor("https://a.t.mail.example.org/x"), Some("Deep".into()));
        assert_eq!(vendor("ftp://pixel.example/"), None);
        assert_eq!(vendor("data:image/png;base64,AAA"), None);
        assert_eq!(vendor("https://1.2.3.4/track/open"), None);
        assert_eq!(vendor("not a url"), None);
        assert_eq!(host_of("HTTPS://A.Example./x").as_deref(), Some("a.example"));
        assert_eq!(host_of("//b.example/x").as_deref(), Some("b.example"));
        assert_eq!(host_of("http://1.2.3.4/p.gif").as_deref(), Some("1.2.3.4"));
        assert_eq!(host_of("data:image/png,x"), None);
    }

    #[test]
    fn the_bundled_list_parses_and_names_vendors() {
        let list = TrackerList::bundled();
        assert!(list.vendor_count() >= 20 && list.pattern_count() >= 70, "{list:?}");
        assert!(list.revision() >= 2026120100);
        assert_eq!(list.vendor_for("https://us5.list-manage.com/track/open.php?u=a&id=b"), Some("Mailchimp"));
        assert_eq!(list.vendor_for("https://u123.ct.sendgrid.net/wf/open?upn=x"), Some("SendGrid"));
        assert_eq!(list.vendor_for("https://cdn.example.com/logo.png"), None);
        assert!(Arc::ptr_eq(&list, &TrackerList::bundled()), "parsed once");
    }
}
