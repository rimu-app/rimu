//! Removing tracking parameters from links the user opens.
//!
//! Marketing mail decorates links with query parameters that identify the
//! campaign, the click or the recipient (`utm_source`, `fbclid`, `mc_eid`,
//! ...). [`clean_link`] removes the well-known ones before a link is handed
//! to the browser. It is deliberately narrow so it never breaks a link:
//!
//! * only `http:` and `https:` URLs are touched;
//! * only the query is edited; scheme, host, path, fragment and every other
//!   parameter stay byte for byte, in their order and encoding;
//! * a parameter is removed only when its name (percent-decoded, compared
//!   without regard to ASCII case) is in [`TRACKING_PARAMETERS`] or starts
//!   with one of [`TRACKING_PARAMETER_PREFIXES`];
//! * redirects are never unwrapped, and a URL with nothing to remove is
//!   returned unchanged.
//!
//! The parameter names live here, in one place, and not in the downloadable
//! tracker list: a list update must not be able to change where links go.

/// Query parameter names removed from opened links (compared without regard
/// to ASCII case). Each is a click, campaign or recipient identifier with no
/// effect on the page shown.
pub const TRACKING_PARAMETERS: &[&str] = &[
    // Google Ads / Analytics click and campaign ids.
    "gclid",
    "gclsrc",
    "dclid",
    "gbraid",
    "wbraid",
    "_gl",
    "srsltid",
    // Meta, Microsoft, Yandex, TikTok, X, LinkedIn click ids.
    "fbclid",
    "igshid",
    "msclkid",
    "yclid",
    "ttclid",
    "twclid",
    "li_fat_id",
    // Mailchimp recipient and campaign ids.
    "mc_eid",
    "mc_cid",
    // HubSpot.
    "_hsenc",
    "_hsmi",
    "__hstc",
    "__hssc",
    "__hsfp",
    "hsctatracking",
    // Marketo, Vero, Omeda, Adobe, Klaviyo, MailerLite, Openstat.
    "mkt_tok",
    "vero_id",
    "vero_conv",
    "oly_enc_id",
    "oly_anon_id",
    "s_cid",
    "_kx",
    "ml_subscriber",
    "ml_subscriber_hash",
    "_openstat",
];

/// Name prefixes of removed parameters: Google Analytics campaign tags
/// (`utm_source`, `utm_medium`, `utm_campaign`, `utm_term`, `utm_content`,
/// `utm_id` and the rest).
pub const TRACKING_PARAMETER_PREFIXES: &[&str] = &["utm_"];

/// A link after [`clean_link`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CleanedLink {
    /// The link to open: the input without tracking parameters, or the
    /// input itself when nothing was removed.
    pub url: String,
    /// The removed parameter names as written in the link, in order.
    pub removed: Vec<String>,
}

/// Remove tracking parameters from a link.
///
/// Input: the URL as the web view reports it. Returns the URL without the
/// parameters named in [`TRACKING_PARAMETERS`] or starting with a prefix in
/// [`TRACKING_PARAMETER_PREFIXES`], and the names removed. A URL that is not
/// `http:`/`https:`, has no query, or has no such parameter comes back
/// unchanged with nothing removed. When every parameter goes, the `?` goes
/// too; the fragment is always kept.
pub fn clean_link(url: &str) -> CleanedLink {
    let unchanged = || CleanedLink { url: url.to_string(), removed: Vec::new() };
    let scheme_end = url.find(':').unwrap_or(0);
    let scheme = &url[..scheme_end];
    if !(scheme.eq_ignore_ascii_case("http") || scheme.eq_ignore_ascii_case("https")) {
        return unchanged();
    }
    let fragment_start = url.find('#').unwrap_or(url.len());
    let Some(query_start) = url[..fragment_start].find('?') else {
        return unchanged();
    };
    let query = &url[query_start + 1..fragment_start];
    let mut kept: Vec<&str> = Vec::new();
    let mut removed = Vec::new();
    for pair in query.split('&') {
        let name = pair.split_once('=').map_or(pair, |(name, _)| name);
        if is_tracking_parameter(name) {
            removed.push(name.to_string());
        } else {
            kept.push(pair);
        }
    }
    if removed.is_empty() {
        return unchanged();
    }
    let mut cleaned = String::with_capacity(url.len());
    cleaned.push_str(&url[..query_start]);
    if kept.iter().any(|pair| !pair.is_empty()) {
        cleaned.push('?');
        cleaned.push_str(&kept.join("&"));
    }
    cleaned.push_str(&url[fragment_start..]);
    CleanedLink { url: cleaned, removed }
}

/// A text with the web addresses written in it cleaned by [`clean_link`].
///
/// Input: the text. An address runs to the next white space, quotation mark
/// or angle bracket. Returns the text, unchanged but for those addresses.
pub(crate) fn clean_links_in(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    loop {
        let start = ["http://", "https://"].iter().filter_map(|scheme| rest.find(scheme)).min();
        let Some(start) = start else {
            return out + rest;
        };
        let address = &rest[start..];
        let end = address.find(|c: char| c.is_whitespace() || matches!(c, '<' | '>' | '"')).unwrap_or(address.len());
        out.push_str(&rest[..start]);
        out.push_str(&clean_link(&address[..end]).url);
        rest = &address[end..];
    }
}

/// Whether a query parameter name is a known tracking parameter.
///
/// Input: the name as written (it may be percent-encoded or use `+`).
/// Returns true when, decoded and lower-cased, it is listed or starts with a
/// listed prefix.
fn is_tracking_parameter(raw_name: &str) -> bool {
    let name = percent_decode(raw_name).to_ascii_lowercase();
    TRACKING_PARAMETERS.contains(&name.as_str())
        || TRACKING_PARAMETER_PREFIXES.iter().any(|prefix| name.starts_with(prefix))
}

/// Percent-decode a query name for comparison only.
///
/// Input: the raw name. Returns it with `%XX` escapes decoded (malformed
/// ones kept) and `+` read as a space; invalid UTF-8 is replaced.
fn percent_decode(raw: &str) -> String {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hex = |b: u8| (b as char).to_digit(16);
        match bytes[i] {
            b'%' if i + 2 < bytes.len() => match (hex(bytes[i + 1]), hex(bytes[i + 2])) {
                (Some(high), Some(low)) => {
                    out.push((high * 16 + low) as u8);
                    i += 3;
                    continue;
                }
                (_, _) => out.push(b'%'),
            },
            b'+' => out.push(b' '),
            other => out.push(other),
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Clean a URL and return the URL and removed names.
    ///
    /// Input: the URL. Returns the pair.
    fn clean(url: &str) -> (String, Vec<String>) {
        let cleaned = clean_link(url);
        (cleaned.url, cleaned.removed)
    }

    #[test]
    fn tracking_parameters_are_removed_and_the_rest_kept_byte_for_byte() {
        assert_eq!(
            clean("https://shop.example/p/1?utm_source=news&id=42&fbclid=AbC&q=a%20b+c&UTM_Medium=email#Top?utm_x=1"),
            (
                "https://shop.example/p/1?id=42&q=a%20b+c#Top?utm_x=1".to_string(),
                vec!["utm_source".to_string(), "fbclid".into(), "UTM_Medium".into()]
            )
        );
        assert_eq!(
            clean("http://a.example/?mc_eid=1&mc_cid=2"),
            ("http://a.example/".to_string(), vec!["mc_eid".to_string(), "mc_cid".into()])
        );
        assert_eq!(clean("https://a.example/x?_hsenc=p2&_hsmi=9#frag").0, "https://a.example/x#frag");
        assert_eq!(clean("https://a.example/x?utm%5Fsource=1&b").0, "https://a.example/x?b", "encoded name");
        assert_eq!(clean("HTTPS://a.example/?gclid=1&&b=2").0, "HTTPS://a.example/?&b=2", "empty pairs kept");
        assert_eq!(clean("https://a.example/?gclid").0, "https://a.example/", "name without value");
    }

    #[test]
    fn links_without_tracking_parameters_are_unchanged() {
        for url in [
            "https://a.example/path?id=1&utm=2&source=x&ref=y&cid=3&trk=4#utm_source=x",
            "https://a.example/?q=%zz&x=%",
            "https://a.example/#?utm_source=1",
            "https://a.example/",
            "mailto:a@example.com?subject=hi&utm_source=x",
            "ftp://a.example/?utm_source=x",
            "javascript:alert(1)?utm_source=x",
            "https://redirect.example/?url=https%3A%2F%2Fb.example%2F%3Futm_source%3Dx",
            "not a url ?utm_source=x",
        ] {
            assert_eq!(clean(url), (url.to_string(), vec![]), "{url}");
        }
    }

    #[test]
    fn names_are_decoded_for_comparison_only() {
        assert_eq!(percent_decode("utm%5Fsource"), "utm_source");
        assert_eq!(percent_decode("a%2"), "a%2");
        assert_eq!(percent_decode("%"), "%");
        assert_eq!(percent_decode("a+b"), "a b");
    }
}
