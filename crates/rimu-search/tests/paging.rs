//! Pages read one after another hold every match once, however many there are.

use std::collections::HashSet;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

use rimu_embed::{Embedder, HashEmbedder, VectorStore};
use rimu_model::{Address, DocId, IndexDoc};
use rimu_search::{embed_missing, parse_query, GroupSets, SearchIndex, SearchMode, SearchOptions, SortOrder};

/// Matching messages in the test index: more than any fixed depth a search
/// once stopped at (2,000).
const MATCHES: u64 = 2_600;
/// Rows per page.
const PAGE: usize = 150;

/// Every order a search can be read in.
const ORDERS: [SortOrder; 3] = [SortOrder::Relevance, SortOrder::Date, SortOrder::DateAscending];

/// An index of [`MATCHES`] messages saying "topic", in two commits. Many
/// share a date (one in five has none), so pages end inside a run of equal
/// dates; ids do not follow the dates.
fn filled(dir: &std::path::Path) -> SearchIndex {
    let index = SearchIndex::open(dir).unwrap();
    for n in 0..MATCHES {
        // 7 shares no factor with 2,600: every id comes up once.
        let id = (n * 7) % MATCHES + 1;
        let date = (n % 5 != 0).then_some(1_700_000_000 + (n / 40) as i64 * 86_400);
        index
            .add(&IndexDoc {
                doc_id: id,
                account: "me@example.com".into(),
                date,
                subject: format!("topic {}", ["alpha", "beta", "gamma"][(n % 3) as usize]),
                from: vec![Address { name: None, email: Some("a@example.com".into()) }],
                to: Vec::new(),
                cc: Vec::new(),
                bcc: Vec::new(),
                size: 0,
                body: String::new(),
                attachments: Vec::new(),
            })
            .unwrap();
        if n == MATCHES / 2 {
            index.commit().unwrap();
        }
    }
    index.commit().unwrap();
    index
}

/// Read every page of `query` in `sort` order; returns the ids and dates in
/// the order shown and checks that the total never changes.
fn read_all(
    index: &SearchIndex,
    query: &str,
    sort: SortOrder,
    semantic: Option<(&dyn Embedder, &VectorStore)>,
) -> Vec<(DocId, i64)> {
    let query = parse_query(query);
    let mut out = Vec::new();
    loop {
        let opts = SearchOptions {
            mode: SearchMode::Hybrid,
            sort,
            limit: PAGE,
            offset: out.len(),
            ..SearchOptions::default()
        };
        let page = index.search_with(&query, None, semantic, &opts).unwrap();
        assert_eq!(page.total, MATCHES as usize, "{sort:?} at {}", out.len());
        out.extend(page.hits.iter().map(|hit| (hit.doc_id, hit.date.unwrap_or(0))));
        if page.hits.len() < PAGE {
            return out;
        }
    }
}

/// Check that `shown` holds every message once.
fn assert_complete(shown: &[(DocId, i64)], context: &str) {
    let distinct: HashSet<DocId> = shown.iter().map(|hit| hit.0).collect();
    assert_eq!((shown.len(), distinct.len()), (MATCHES as usize, MATCHES as usize), "{context}");
}

/// A search by words, one with only filters and an empty one are read to
/// their end in every order, and date orders stay sorted across pages.
#[test]
fn pages_reach_every_match_in_every_order() {
    let tmp = tempfile::tempdir().unwrap();
    let index = filled(&tmp.path().join("index"));
    for query in ["topic", "account:me", ""] {
        for sort in ORDERS {
            let shown = read_all(&index, query, sort, None);
            assert_complete(&shown, &format!("{query:?} {sort:?}"));
            let dates: Vec<i64> = shown.iter().map(|hit| hit.1).collect();
            let (newest_first, oldest_first) = match sort {
                SortOrder::Relevance => (query != "topic", false),
                SortOrder::Date => (true, false),
                SortOrder::DateAscending => (false, true),
            };
            assert!(!newest_first || dates.is_sorted_by(|a, b| a >= b), "{query:?} {sort:?}");
            assert!(!oldest_first || dates.is_sorted(), "{query:?} {sort:?}");
        }
    }
}

/// The same with search by meaning on, whose candidates are merged into
/// every page.
#[test]
fn pages_reach_every_match_with_search_by_meaning() {
    let tmp = tempfile::tempdir().unwrap();
    let index = filled(&tmp.path().join("index"));
    let embedder = HashEmbedder::new(8);
    let mut store = VectorStore::open(&tmp.path().join("vectors"), "hash", 8).unwrap();
    embed_missing(&index, &embedder, &mut store, &|_, _| {}, &AtomicBool::new(false), None).unwrap();
    for sort in ORDERS {
        let shown = read_all(&index, "topic", sort, Some((&embedder, &store)));
        assert_complete(&shown, &format!("{sort:?}"));
    }
}

/// Asked about some messages, a search finds the same of them as on all its
/// pages in each order, also those close in meaning, of which it takes only
/// the closest, and by date only when no message has the words.
#[test]
fn a_search_asked_about_some_messages_agrees_with_its_pages() {
    let tmp = tempfile::tempdir().unwrap();
    let index = filled(&tmp.path().join("index"));
    let embedder = HashEmbedder::new(8);
    let mut store = VectorStore::open(&tmp.path().join("vectors"), "hash", 8).unwrap();
    embed_missing(&index, &embedder, &mut store, &|_, _| {}, &AtomicBool::new(false), None).unwrap();
    let every: Vec<DocId> = (1..=MATCHES + 5).collect();
    let allow = (1..=MATCHES).filter(|id| id % 4 != 0).collect();
    let stale = Arc::new((1..=MATCHES).filter(|id| id % 10 == 1).collect());
    let mut by_meaning_alone = [0, 0];
    for query in ["alpha", "alhpa", "topic -beta", "gam", "elsewhere", "(alpha OR gamma)", "account:me", ""] {
        let query = parse_query(query);
        for semantic in [None, Some((&embedder as &dyn Embedder, &store))] {
            for (allow, sort) in [None, Some(&allow)].into_iter().flat_map(|allow| ORDERS.map(|sort| (allow, sort))) {
                let opts = SearchOptions {
                    sort,
                    limit: 2 * MATCHES as usize,
                    stale: Arc::clone(&stale),
                    ..SearchOptions::default()
                };
                let page = index.search_with(&query, allow, semantic, &opts).unwrap();
                by_meaning_alone[usize::from(sort != SortOrder::Relevance)] +=
                    page.hits.iter().filter(|hit| hit.is_meaning_only()).count();
                let expected: HashSet<DocId> = page.hits.iter().map(|hit| hit.doc_id).collect();
                let among =
                    |ids: &[DocId]| index.search_among(&query, allow, &GroupSets::default(), semantic, &opts, ids);
                assert_eq!(among(&every).unwrap(), expected, "{query:?} {sort:?}");
                for id in (1..=MATCHES + 5).step_by(97) {
                    assert_eq!(among(&[id]).unwrap().contains(&id), expected.contains(&id), "{query:?} {sort:?} {id}");
                }
            }
        }
    }
    assert!(by_meaning_alone.iter().all(|&count| count > 100), "found by meaning alone: {by_meaning_alone:?}");
}
