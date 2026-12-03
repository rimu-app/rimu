//! The daily check of the tracker list.
//!
//! One check: GET the configured URL (conditional when the stored copy came
//! from the same URL and has validators), follow at most
//! [`MAX_REDIRECTS`] `https:` redirects, and accept a 2xx body only when it
//! is UTF-8, at most [`MAX_LIST_BYTES`], parses completely as format
//! [`FORMAT_VERSION`], and names at least half as many vendors as the
//! bundled list (so a truncated or emptied file is refused). An accepted
//! list is stored and, when newer than the bundled one, used for the next
//! renders. Every other outcome leaves the list in use alone.

use std::sync::Arc;

use kitte_net::{HttpError, HttpGet, HttpReply, HttpRequest};
use kitte_render::trackers::{FORMAT_VERSION, MAX_LIST_BYTES};
use kitte_render::{ListSource, SharedTrackerList, TrackerList};
use kitte_store::{CachedTrackerList, Store, StoreError};
use url::Url;

use crate::dates::date_to_unix;

/// A list is checked again once the last check is this old (one day).
pub const CHECK_INTERVAL_SECS: i64 = 24 * 60 * 60;
/// Redirects followed for one check.
const MAX_REDIRECTS: usize = 3;
/// The `Accept` header of a list request.
const ACCEPT_TEXT: &str = "text/plain, */*;q=0.1";

/// The outcome of [`Refresher::refresh`], for the app's log.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Refresh {
    /// No URL is configured; nothing was done.
    NotConfigured,
    /// The list was checked less than a day ago; nothing was done.
    NotDue {
        /// When it was last checked, Unix seconds.
        checked_at: i64,
    },
    /// A newer list was downloaded and is now in use.
    Updated {
        /// Vendors in the new list.
        vendors: usize,
        /// URL patterns in the new list.
        patterns: usize,
        /// Its revision.
        revision: u64,
    },
    /// The server has nothing newer than the list in use.
    Unchanged {
        /// The revision in use.
        revision: u64,
    },
    /// The check failed; the list in use is unchanged.
    Failed {
        /// Why, in one line.
        reason: String,
    },
}

/// What the app can show about the list in use.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrackerListInfo {
    /// Vendors in the list in use.
    pub vendors: usize,
    /// URL patterns in the list in use.
    pub patterns: usize,
    /// Its revision.
    pub revision: u64,
    /// Where it came from.
    pub source: ListSource,
    /// When it was updated, Unix seconds: the download time for a
    /// downloaded list, midnight UTC of the list's own date for the bundled
    /// one.
    pub updated_at: i64,
    /// When the list was last checked, if ever.
    pub checked_at: Option<i64>,
    /// The most recent check failed: when (Unix seconds) and why.
    pub failure: Option<(i64, String)>,
}

/// Checks the list over an HTTP client.
pub struct Refresher<H: HttpGet> {
    /// One-hop GETs.
    http: H,
}

impl<H: HttpGet> Refresher<H> {
    /// Create a refresher.
    ///
    /// Input: the HTTP client. Returns the refresher.
    pub fn new(http: H) -> Self {
        Self { http }
    }

    /// Check the list if it is due, and use a newer one.
    ///
    /// Inputs: the store, the shared list holder, the URL (`None` when not
    /// configured) and the current time in Unix seconds. Blocks for up to a
    /// few seconds per request. Returns [`Refresh::NotConfigured`] without
    /// a URL and [`Refresh::NotDue`] within a day of the last check (no
    /// network then); otherwise the check's outcome, which is also recorded
    /// in the store (a failure until the next success).
    pub fn refresh(&self, store: &Store, shared: &SharedTrackerList, url: Option<&str>, now: i64) -> Refresh {
        let Some(url) = url else {
            return Refresh::NotConfigured;
        };
        let previous = match store.tracker_list_check() {
            Ok(previous) => previous,
            Err(error) => return Refresh::Failed { reason: format!("store: {error}") },
        };
        if let Some(check) = &previous {
            if now.saturating_sub(check.checked_at) < CHECK_INTERVAL_SECS && now >= check.checked_at {
                return Refresh::NotDue { checked_at: check.checked_at };
            }
        }
        let same_url = previous.as_ref().filter(|check| check.url == url && check.list.is_some());
        let mut request = HttpRequest::new(url, ACCEPT_TEXT, MAX_LIST_BYTES);
        request.if_none_match = same_url.and_then(|check| check.etag.clone());
        request.if_modified_since = same_url.and_then(|check| check.last_modified.clone());
        let outcome = self.check(store, shared, request, now);
        let recorded = match &outcome {
            Refresh::Updated { .. } => Ok(()),
            Refresh::Unchanged { .. } => store.mark_tracker_list_checked(url, now, None),
            Refresh::Failed { reason } => store.mark_tracker_list_checked(url, now, Some(reason)),
            Refresh::NotConfigured | Refresh::NotDue { .. } => Ok(()),
        };
        match recorded {
            Ok(()) => outcome,
            Err(error) => Refresh::Failed { reason: format!("store: {error}") },
        }
    }

    /// Fetch, validate, store and swap in.
    ///
    /// Inputs: the store, the holder, the first request and the time.
    /// Returns [`Refresh::Updated`] (already stored), [`Refresh::Unchanged`]
    /// or [`Refresh::Failed`].
    fn check(&self, store: &Store, shared: &SharedTrackerList, first: HttpRequest, now: i64) -> Refresh {
        let original_url = first.url.clone();
        let mut request = first;
        for _ in 0..=MAX_REDIRECTS {
            let reply = match self.http.get(&request) {
                Ok(reply) => reply,
                Err(error @ (HttpError::Refused(_) | HttpError::TooLarge | HttpError::Network(_))) => {
                    return Refresh::Failed { reason: error.to_string() };
                }
            };
            match reply.status {
                301 | 302 | 303 | 307 | 308 => {
                    let next = reply
                        .location
                        .as_deref()
                        .and_then(|location| Url::parse(&request.url).ok()?.join(location).ok())
                        .filter(|next| next.scheme() == "https");
                    let Some(next) = next else {
                        return Refresh::Failed { reason: format!("bad redirect from {}", request.url) };
                    };
                    request.url = next.to_string();
                }
                304 => return Refresh::Unchanged { revision: shared.current().0.revision() },
                200..=299 => return accept(store, shared, &original_url, reply, now),
                // Open-ended: every other status is a failure.
                status => return Refresh::Failed { reason: format!("HTTP {status}") },
            }
        }
        Refresh::Failed { reason: format!("more than {MAX_REDIRECTS} redirects") }
    }
}

/// Validate a downloaded body, store it and use it.
///
/// Inputs: the store, the holder, the configured URL, the 2xx reply
/// (body and validators) and the time. Returns [`Refresh::Updated`] when the list
/// differs from the one in use and is now used, [`Refresh::Unchanged`]
/// when it is the same revision or not newer than the bundled list
/// (stored either way, for the validators), or [`Refresh::Failed`] for
/// an invalid list (not stored).
fn accept(store: &Store, shared: &SharedTrackerList, url: &str, reply: HttpReply, now: i64) -> Refresh {
    let HttpReply { body, etag, last_modified, .. } = reply;
    let list = match validate(body) {
        Ok(list) => list,
        Err(reason) => return Refresh::Failed { reason },
    };
    let (in_use, _) = shared.current();
    let cached = CachedTrackerList { body: list.1, revision: list.0.revision(), fetched_at: now };
    if let Err(error) = store.store_tracker_list(url, &cached, etag.as_deref(), last_modified.as_deref()) {
        return Refresh::Failed { reason: format!("store: {error}") };
    }
    let list = Arc::new(list.0);
    if list.revision() == in_use.revision() {
        return Refresh::Unchanged { revision: in_use.revision() };
    }
    let (vendors, patterns, revision) = (list.vendor_count(), list.pattern_count(), list.revision());
    match shared.offer_downloaded(list) {
        ListSource::Downloaded => Refresh::Updated { vendors, patterns, revision },
        ListSource::Bundled => Refresh::Unchanged { revision: in_use.revision() },
    }
}

/// Check a downloaded list.
///
/// Input: the body. Returns the parsed list and its text, or why it is
/// refused: too large, not UTF-8, not format [`FORMAT_VERSION`], broken, or
/// fewer than half the bundled list's vendors.
fn validate(body: Vec<u8>) -> Result<(TrackerList, String), String> {
    if body.len() > MAX_LIST_BYTES {
        return Err(format!("the list is larger than {MAX_LIST_BYTES} bytes"));
    }
    let text = String::from_utf8(body).map_err(|_| "the list is not UTF-8 text".to_string())?;
    let list = TrackerList::parse(&text).map_err(|error| format!("invalid list (format {FORMAT_VERSION}): {error}"))?;
    let minimum = TrackerList::bundled().vendor_count().div_ceil(2).max(1);
    if list.vendor_count() < minimum {
        return Err(format!("the list names {} vendors, fewer than {minimum}", list.vendor_count()));
    }
    Ok((list, text))
}

/// Describe the list in use.
///
/// Inputs: the store and the holder. Returns the counts, revision, source,
/// update time, last check and last failure, or the store's error.
pub fn info(store: &Store, shared: &SharedTrackerList) -> Result<TrackerListInfo, StoreError> {
    let (list, source) = shared.current();
    let check = store.tracker_list_check()?;
    let fetched_at = check.as_ref().and_then(|check| check.list.as_ref()).map(|cached| cached.fetched_at);
    let updated_at = match (source, fetched_at) {
        (ListSource::Downloaded, Some(fetched_at)) => fetched_at,
        (ListSource::Downloaded, None) | (ListSource::Bundled, _) => date_to_unix(list.updated()).unwrap_or(0),
    };
    Ok(TrackerListInfo {
        vendors: list.vendor_count(),
        patterns: list.pattern_count(),
        revision: list.revision(),
        source,
        updated_at,
        checked_at: check.as_ref().map(|check| check.checked_at),
        failure: check.and_then(|check| check.failure),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use kitte_net::HttpReply;
    use std::collections::HashMap;
    use std::sync::Mutex;

    const URL: &str = "https://lists.example/trackers.txt";
    const DAY: i64 = CHECK_INTERVAL_SECS;
    const T0: i64 = 1_800_000_000;

    /// An HTTP client with canned replies that records every request.
    #[derive(Default)]
    struct FakeHttp {
        /// Replies by URL, used in turn (the last one repeats); a missing
        /// URL is a 404.
        replies: Mutex<HashMap<String, Vec<Result<HttpReply, HttpError>>>>,
        /// Requests made, in order.
        asked: Mutex<Vec<HttpRequest>>,
    }

    impl FakeHttp {
        /// Queue a reply.
        ///
        /// Inputs: the URL and the reply. Returns the client.
        fn with(self, url: &str, reply: Result<HttpReply, HttpError>) -> Self {
            self.replies.lock().unwrap().entry(url.to_string()).or_default().push(reply);
            self
        }

        /// The requests made so far.
        ///
        /// Returns a copy.
        fn asked(&self) -> Vec<HttpRequest> {
            self.asked.lock().unwrap().clone()
        }
    }

    impl HttpGet for &FakeHttp {
        /// Record the request and answer from the queue.
        fn get(&self, request: &HttpRequest) -> Result<HttpReply, HttpError> {
            self.asked.lock().unwrap().push(request.clone());
            let mut replies = self.replies.lock().unwrap();
            match replies.get_mut(&request.url) {
                Some(queue) if queue.len() > 1 => queue.remove(0),
                Some(queue) => queue[0].clone(),
                None => Ok(HttpReply { status: 404, ..HttpReply::default() }),
            }
        }
    }

    /// A valid list text with `vendors` vendors.
    ///
    /// Inputs: the revision and the vendor count. Returns the text.
    fn list_text(revision: u64, vendors: usize) -> String {
        let mut text = format!("kitte-tracker-list 1\nrevision {revision}\nupdated 2027-01-02\n");
        for i in 0..vendors {
            text.push_str(&format!("vendor V{i}\nmatch v{i}.example/o\n"));
        }
        text
    }

    /// A 200 reply with a body and an ETag.
    ///
    /// Inputs: the body and the ETag. Returns the reply.
    fn ok(body: &str, etag: &str) -> Result<HttpReply, HttpError> {
        Ok(HttpReply { status: 200, etag: Some(etag.into()), body: body.as_bytes().to_vec(), ..HttpReply::default() })
    }

    /// A fresh store.
    ///
    /// Returns the directory guard and the store.
    fn store() -> (tempfile::TempDir, Store) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(dir.path()).unwrap();
        (dir, store)
    }

    /// A revision newer than the bundled list's.
    ///
    /// Input: how much newer. Returns the revision.
    fn newer(by: u64) -> u64 {
        TrackerList::bundled().revision() + by
    }

    #[test]
    fn nothing_happens_without_a_url() {
        let (_dir, store) = store();
        let http = FakeHttp::default();
        let refresh = Refresher::new(&http).refresh(&store, &SharedTrackerList::bundled(), None, T0);
        assert_eq!(refresh, Refresh::NotConfigured);
        assert!(http.asked().is_empty());
        assert_eq!(store.tracker_list_check().unwrap(), None);
    }

    #[test]
    fn a_newer_list_is_validated_stored_and_used_then_checked_daily_and_conditionally() {
        let (_dir, store) = store();
        let shared = SharedTrackerList::bundled();
        let http = FakeHttp::default()
            .with(URL, ok(&list_text(newer(1), 30), "\"v1\""))
            .with(URL, Ok(HttpReply { status: 304, ..HttpReply::default() }));
        let refresher = Refresher::new(&http);

        let updated = refresher.refresh(&store, &shared, Some(URL), T0);
        assert_eq!(updated, Refresh::Updated { vendors: 30, patterns: 30, revision: newer(1) });
        let (list, source) = shared.current();
        assert_eq!((list.revision(), source), (newer(1), ListSource::Downloaded));
        assert_eq!(list.vendor_for("https://v3.example/o/1"), Some("V3"));
        assert_eq!(http.asked()[0].accept, ACCEPT_TEXT);
        assert_eq!(http.asked()[0].max_bytes, MAX_LIST_BYTES);

        assert_eq!(refresher.refresh(&store, &shared, Some(URL), T0 + DAY - 1), Refresh::NotDue { checked_at: T0 });
        assert_eq!(http.asked().len(), 1, "at most once a day");

        let unchanged = refresher.refresh(&store, &shared, Some(URL), T0 + DAY);
        assert_eq!(unchanged, Refresh::Unchanged { revision: newer(1) });
        assert_eq!(http.asked()[1].if_none_match.as_deref(), Some("\"v1\""), "conditional request");

        let info = info(&store, &shared).unwrap();
        assert_eq!(
            info,
            TrackerListInfo {
                vendors: 30,
                patterns: 30,
                revision: newer(1),
                source: ListSource::Downloaded,
                updated_at: T0,
                checked_at: Some(T0 + DAY),
                failure: None,
            }
        );
    }

    #[test]
    fn invalid_lists_and_failures_change_nothing_and_are_remembered_until_a_success() {
        let bundled = TrackerList::bundled();
        let too_few = list_text(newer(1), 2);
        let other_format = list_text(newer(1), 30).replace("kitte-tracker-list 1", "kitte-tracker-list 2");
        let cases: Vec<(Result<HttpReply, HttpError>, &str)> = vec![
            (ok("<html>not a list</html>", "e"), "invalid list"),
            (ok(&other_format, "e"), "invalid list"),
            (ok(&too_few, "e"), "fewer than"),
            (ok(&format!("{}vendor Broken\n", list_text(newer(1), 30)), "e"), "invalid list"),
            (Ok(HttpReply { status: 200, body: vec![0xff, 0xfe], ..HttpReply::default() }), "not UTF-8"),
            (Ok(HttpReply { status: 500, ..HttpReply::default() }), "HTTP 500"),
            (Err(HttpError::TooLarge), "larger"),
            (Err(HttpError::Network("offline".into())), "offline"),
            (Err(HttpError::Refused("not https".into())), "refused"),
            (
                Ok(HttpReply { status: 302, location: Some("http://lists.example/x".into()), ..HttpReply::default() }),
                "bad redirect",
            ),
        ];
        for (reply, expected) in cases {
            let (_dir, store) = store();
            let shared = SharedTrackerList::bundled();
            let http = FakeHttp::default().with(URL, reply);
            let refresh = Refresher::new(&http).refresh(&store, &shared, Some(URL), T0);
            let Refresh::Failed { reason } = refresh else { panic!("{expected}: {refresh:?}") };
            assert!(reason.contains(expected), "{reason} should mention {expected}");
            assert!(Arc::ptr_eq(&shared.current().0, &bundled), "still the bundled list");
            let info = info(&store, &shared).unwrap();
            assert_eq!(info.failure, Some((T0, reason)));
            assert_eq!((info.source, info.checked_at), (ListSource::Bundled, Some(T0)));
            assert_eq!(store.tracker_list_check().unwrap().unwrap().list, None, "nothing stored");
        }

        let (_dir, store) = store();
        let shared = SharedTrackerList::bundled();
        let http = FakeHttp::default()
            .with(URL, Err(HttpError::Network("offline".into())))
            .with(URL, ok(&list_text(newer(2), 30), "e"));
        let refresher = Refresher::new(&http);
        assert!(matches!(refresher.refresh(&store, &shared, Some(URL), T0), Refresh::Failed { .. }));
        assert!(matches!(refresher.refresh(&store, &shared, Some(URL), T0 + DAY), Refresh::Updated { .. }));
        assert_eq!(info(&store, &shared).unwrap().failure, None, "cleared by the success");
    }

    #[test]
    fn a_list_not_newer_than_the_bundled_one_is_kept_but_not_used() {
        let (_dir, store) = store();
        let shared = SharedTrackerList::bundled();
        let bundled = TrackerList::bundled();
        let old = list_text(bundled.revision() - 1, 30);
        let http = FakeHttp::default().with(URL, ok(&old, "e"));
        let refresh = Refresher::new(&http).refresh(&store, &shared, Some(URL), T0);
        assert_eq!(refresh, Refresh::Unchanged { revision: bundled.revision() });
        assert_eq!(shared.current().1, ListSource::Bundled);
        let info = info(&store, &shared).unwrap();
        assert_eq!(info.updated_at, date_to_unix(bundled.updated()).unwrap(), "the bundled list's own date");
    }

    #[test]
    fn https_redirects_are_followed_and_validators_only_apply_to_the_same_url() {
        let (_dir, store) = store();
        let shared = SharedTrackerList::bundled();
        let moved = "https://cdn.lists.example/t.txt";
        let http = FakeHttp::default()
            .with(URL, Ok(HttpReply { status: 302, location: Some(moved.into()), ..HttpReply::default() }))
            .with(moved, ok(&list_text(newer(1), 30), "\"m\""));
        let refresher = Refresher::new(&http);
        assert!(matches!(refresher.refresh(&store, &shared, Some(URL), T0), Refresh::Updated { .. }));
        assert_eq!(http.asked()[1].url, moved);

        let other = "https://other.example/t.txt";
        let _ = refresher.refresh(&store, &shared, Some(other), T0 + DAY);
        let last = http.asked().last().cloned().unwrap();
        assert_eq!((last.url.as_str(), last.if_none_match), (other, None), "no validators for another URL");
    }
}
