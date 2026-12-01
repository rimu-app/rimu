//! Where the tracker list is downloaded from.
//!
//! The list file lives in Shide's repository
//! (`crates/shide-render/trackers/trackers.txt`). Until the repository is
//! public there is no URL, so [`TRACKER_LIST_URL`] is `None` and refreshes
//! do nothing. To turn refreshes on, set it to the raw `https:` URL of that
//! file, for example
//! `Some("https://raw.githubusercontent.com/<owner>/shide/main/crates/shide-render/trackers/trackers.txt")`.
//!
//! For testing, the environment variable [`URL_OVERRIDE_ENV`] overrides it
//! (any `https:` URL; the usual destination checks still apply).

/// The URL of the published list; `None` until the repository is public.
pub const TRACKER_LIST_URL: Option<&str> = None;

/// Environment variable whose non-empty value replaces [`TRACKER_LIST_URL`].
pub const URL_OVERRIDE_ENV: &str = "SHIDE_TRACKER_LIST_URL";

/// The URL to refresh from.
///
/// Input: the override's value, if set (the caller reads the environment,
/// so this stays testable). Returns the trimmed override when it is not
/// empty, else [`TRACKER_LIST_URL`], else `None` (refresh is off).
pub fn configured_url(override_value: Option<String>) -> Option<String> {
    override_value
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty())
        .or_else(|| TRACKER_LIST_URL.map(str::to_string))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_override_wins_when_set() {
        assert_eq!(
            configured_url(Some(" https://lists.example/t.txt ".into())).as_deref(),
            Some("https://lists.example/t.txt")
        );
        assert_eq!(configured_url(Some("  ".into())).as_deref(), TRACKER_LIST_URL);
        assert_eq!(configured_url(None).as_deref(), TRACKER_LIST_URL);
    }
}
