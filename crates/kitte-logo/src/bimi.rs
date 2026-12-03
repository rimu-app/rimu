//! BIMI DNS records (`default._bimi.<domain>` TXT).
//!
//! Only the version and the logo location are read; the evidence document
//! (`a=`, a Verified Mark Certificate) is not checked, so a logo here is what
//! the domain claims, the same trust a favicon gets.

use url::Url;

/// What one BIMI record says about the logo.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BimiRecord {
    /// The record names an absolute `https:` logo URL.
    Logo(String),
    /// The record has no usable logo: `l=` is empty (the domain declines to
    /// show one), missing, or not an absolute `https:` URL.
    NoLogo,
}

/// Parse one BIMI TXT record.
///
/// Input: the record text (character-strings already joined). Tags are split
/// on `;`, trimmed, and read as `key=value`; the first tag must be
/// `v=BIMI1` (key and value in any case). The `l=` value may list several
/// URLs separated by commas; the first is taken. Returns `None` when the
/// text is not a BIMI record, otherwise what it says about the logo.
pub fn parse_record(text: &str) -> Option<BimiRecord> {
    let mut tags = text.split(';').map(str::trim).filter(|tag| !tag.is_empty());
    let (key, value) = tags.next()?.split_once('=')?;
    if !key.trim().eq_ignore_ascii_case("v") || !value.trim().eq_ignore_ascii_case("BIMI1") {
        return None;
    }
    let location = tags
        .filter_map(|tag| tag.split_once('='))
        .find(|(key, _)| key.trim().eq_ignore_ascii_case("l"))
        .map(|(_, value)| value.split(',').next().unwrap_or_default().trim());
    match location.and_then(https_url) {
        Some(url) => Some(BimiRecord::Logo(url)),
        None => Some(BimiRecord::NoLogo),
    }
}

/// Pick the BIMI record among the TXT records of a name.
///
/// Input: every TXT record found at `default._bimi.<domain>`. Returns the
/// first one that parses as BIMI ([`parse_record`]), or `None` when none
/// does.
pub fn find_record(records: &[String]) -> Option<BimiRecord> {
    records.iter().find_map(|record| parse_record(record))
}

/// Accept an absolute `https:` URL with a host.
///
/// Input: the `l=` value. Returns the URL in its normalised form, or `None`
/// for an empty, relative, malformed or non-HTTPS value.
fn https_url(value: &str) -> Option<String> {
    let url = Url::parse(value).ok()?;
    (url.scheme() == "https" && url.host_str().is_some_and(|host| !host.is_empty())).then(|| url.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Shorthand for a found logo.
    fn logo(url: &str) -> Option<BimiRecord> {
        Some(BimiRecord::Logo(url.to_string()))
    }

    #[test]
    fn valid_records_name_their_logo() {
        assert_eq!(parse_record("v=BIMI1; l=https://example.com/logo.svg"), logo("https://example.com/logo.svg"));
        assert_eq!(
            parse_record("v=BIMI1; l=https://example.com/logo.svg; a=https://example.com/vmc.pem"),
            logo("https://example.com/logo.svg")
        );
    }

    #[test]
    fn spaces_and_case_do_not_matter() {
        assert_eq!(parse_record("  V = bimi1 ;  L = https://Example.com/a.svg ; "), logo("https://example.com/a.svg"));
    }

    #[test]
    fn the_version_tag_must_come_first() {
        assert_eq!(parse_record("l=https://example.com/a.svg"), None);
        assert_eq!(parse_record("l=https://example.com/a.svg; v=BIMI1"), None);
        assert_eq!(parse_record("v=BIMI2; l=https://example.com/a.svg"), None);
        assert_eq!(parse_record("v=spf1 -all"), None);
        assert_eq!(parse_record(""), None);
    }

    #[test]
    fn empty_missing_or_insecure_locations_have_no_logo() {
        assert_eq!(parse_record("v=BIMI1; l=;"), Some(BimiRecord::NoLogo));
        assert_eq!(parse_record("v=BIMI1;"), Some(BimiRecord::NoLogo));
        assert_eq!(parse_record("v=BIMI1; l=http://example.com/a.svg"), Some(BimiRecord::NoLogo));
        assert_eq!(parse_record("v=BIMI1; l=/a.svg"), Some(BimiRecord::NoLogo));
    }

    #[test]
    fn the_first_of_several_locations_is_taken() {
        assert_eq!(
            parse_record("v=BIMI1; l=https://a.example/1.svg,https://b.example/2.svg"),
            logo("https://a.example/1.svg")
        );
    }

    #[test]
    fn the_bimi_record_is_picked_among_others() {
        let records =
            vec!["google-site-verification=abc".to_string(), "v=BIMI1; l=https://x.example/l.svg".to_string()];
        assert_eq!(find_record(&records), logo("https://x.example/l.svg"));
        assert_eq!(find_record(&["v=spf1 -all".to_string()]), None);
        assert_eq!(find_record(&[]), None);
    }
}
