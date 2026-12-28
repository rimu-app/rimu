//! Two-group relevance order, the meaning-only flag, paging and corrected words.

use std::collections::BTreeSet;
use std::sync::atomic::AtomicBool;

use rimu_embed::{Embedder, HashEmbedder, VectorStore};
use rimu_model::{Address, DocId, IndexDoc};
use rimu_search::{
    embed_missing, parse_query, Correction, Hit, SearchIndex, SearchMode, SearchOptions, SearchResults, SortOrder,
};

/// 2024-10-14T10:00:00Z.
const BASE_DATE: i64 = 1_728_900_000;
/// One day in seconds.
const DAY: i64 = 86_400;

/// Build an [`IndexDoc`] dated `BASE_DATE + id` days, with only a subject and a body.
fn msg(id: DocId, subject: &str, body: &str) -> IndexDoc {
    IndexDoc {
        doc_id: id,
        account: "work@example.com".into(),
        date: Some(BASE_DATE + id as i64 * DAY),
        subject: subject.into(),
        from: vec![Address { name: None, email: Some("anna@acme.com".into()) }],
        to: vec![Address { name: None, email: Some("me@example.com".into()) }],
        cc: Vec::new(),
        bcc: Vec::new(),
        size: 0,
        body: body.into(),
        attachments: Vec::new(),
    }
}

/// A temp index with its embedder and vector store.
struct Fixture {
    /// Keeps the directory alive.
    _tmp: tempfile::TempDir,
    /// The index under test.
    index: SearchIndex,
    /// One-bucket hash embedder: texts are similar exactly when their token
    /// signs agree, which makes "found by meaning" controllable.
    embedder: HashEmbedder,
    /// Embeddings of the indexed documents.
    store: VectorStore,
}

impl Fixture {
    /// Index `docs` and embed them all.
    fn new(docs: &[IndexDoc]) -> Self {
        let tmp = tempfile::tempdir().unwrap();
        let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
        for d in docs {
            index.add(d).unwrap();
        }
        index.commit().unwrap();
        let embedder = HashEmbedder::new(1);
        let mut store = VectorStore::open(&tmp.path().join("vectors"), "hash", 1).unwrap();
        embed_missing(&index, &embedder, &mut store, &|_, _| {}, &AtomicBool::new(false), None).unwrap();
        Self { _tmp: tmp, index, embedder, store }
    }

    /// Run `query` with the given mode, order and window.
    fn search(&self, query: &str, mode: SearchMode, sort: SortOrder, limit: usize, offset: usize) -> SearchResults {
        let opts = SearchOptions { mode, sort, limit, offset, ..SearchOptions::default() };
        let sem = Some((&self.embedder as &dyn Embedder, &self.store));
        self.index.search_with(&parse_query(query), None, sem, &opts).unwrap()
    }

    /// Hybrid relevance search returning every hit.
    fn all(&self, query: &str) -> SearchResults {
        self.search(query, SearchMode::Hybrid, SortOrder::Relevance, 100, 0)
    }
}

/// Ids of `hits` in order.
fn ids(hits: &[Hit]) -> Vec<DocId> {
    hits.iter().map(|h| h.doc_id).collect()
}

/// Single words whose embedding equals the one of `reference` (so they are
/// found by meaning for a query of `reference`) yet are far from it in spelling.
fn lookalikes(embedder: &HashEmbedder, reference: &str, count: usize) -> Vec<&'static str> {
    let target = embedder.embed_query(reference).unwrap();
    let pool = ["zebra", "mango", "quartz", "harbor", "lantern", "meadow", "walnut", "pebble", "saddle", "ferret"];
    let found: Vec<&str> =
        pool.into_iter().filter(|w| embedder.embed_query(w).unwrap() == target).take(count).collect();
    assert_eq!(found.len(), count, "pool too small for the embedder");
    found
}

/// Keyword ids and meaning-only ids of the standard corpus, and the fixture.
///
/// Keyword hits for `invoice`: 1 (also similar by meaning), 2 (plural form),
/// 3 (another form of the word), 4 (long text). Meaning-only:
/// the look-alike words, ids 10, 11 and 12, all newer than the keyword hits.
fn standard() -> (Fixture, Vec<DocId>, Vec<DocId>) {
    let embedder = HashEmbedder::new(1);
    let words = lookalikes(&embedder, "invoice", 3);
    let mut docs = vec![
        msg(1, "invoice", ""),
        msg(2, "Your invoices", "monthly"),
        msg(3, "Reminder", "the invoicing is late"),
        msg(4, "Other", "an invoice with many other words about nothing in particular at all"),
    ];
    for (i, w) in words.iter().enumerate() {
        docs.push(msg(10 + i as DocId, w, ""));
    }
    (Fixture::new(&docs), vec![1, 2, 3, 4], vec![10, 11, 12])
}

/// Every keyword hit comes before every meaning-only hit by relevance, the
/// flags are right, and a message found both ways is in the keyword group.
#[test]
fn relevance_puts_keyword_hits_before_meaning_only_hits() {
    let (fx, keyword, meaning) = standard();
    let res = fx.all("invoice");
    let order = ids(&res.hits);
    let split = res.hits.iter().position(Hit::is_meaning_only).expect("a meaning-only hit");
    assert!(res.hits[split..].iter().all(Hit::is_meaning_only), "{order:?}");
    assert_eq!(order[..split].iter().copied().collect::<BTreeSet<_>>(), keyword.iter().copied().collect());
    assert_eq!(order[split..].iter().copied().collect::<BTreeSet<_>>(), meaning.iter().copied().collect());
    // Message 1 matches by keyword and by meaning: keyword group.
    let both = res.hits.iter().find(|h| h.doc_id == 1).unwrap();
    assert!(!both.is_meaning_only());
    assert_eq!(both.matched.len(), 2);
    assert_eq!(res.total, keyword.len() + meaning.len());
}

/// By date, messages found by meaning alone do not come between those that
/// have the words, on any page, and are not counted.
#[test]
fn date_orders_list_only_keyword_hits_when_there_are_any() {
    let (fx, keyword, _) = standard();
    for (sort, expected) in [(SortOrder::Date, [4, 3, 2, 1]), (SortOrder::DateAscending, [1, 2, 3, 4])] {
        let whole = fx.search("invoice", SearchMode::Hybrid, sort, 100, 0);
        assert_eq!(ids(&whole.hits), expected, "{sort:?}");
        assert!(!whole.hits.iter().any(Hit::is_meaning_only), "{sort:?}");
        assert_eq!(whole.total, keyword.len(), "{sort:?}");
        for (offset, id) in expected.into_iter().enumerate() {
            let page = fx.search("invoice", SearchMode::Hybrid, sort, 1, offset);
            assert_eq!((ids(&page.hits), page.total), (vec![id], keyword.len()), "{sort:?} at {offset}");
        }
        let past = fx.search("invoice", SearchMode::Hybrid, sort, 10, keyword.len());
        assert_eq!((past.hits.len(), past.total), (0, keyword.len()), "{sort:?} past the end");
    }
}

/// By date, a search whose words no message has lists those found by meaning.
#[test]
fn date_orders_list_meaning_hits_when_no_word_matches() {
    let (fx, _, meaning) = standard();
    // Close to the look-alikes and in none of the messages.
    let word = lookalikes(&fx.embedder, "invoice", 4)[3];
    let newest = fx.search(word, SearchMode::Hybrid, SortOrder::Date, 100, 0);
    assert!(!newest.hits.is_empty() && newest.hits.iter().all(Hit::is_meaning_only));
    assert_eq!(newest.total, newest.hits.len());
    assert!(newest.hits.is_sorted_by(|a, b| a.date >= b.date));
    let found: BTreeSet<DocId> = newest.hits.iter().map(|hit| hit.doc_id).collect();
    assert!(meaning.iter().all(|id| found.contains(id)), "{found:?}");
    let oldest = fx.search(word, SearchMode::Hybrid, SortOrder::DateAscending, 100, 0);
    assert_eq!(ids(&oldest.hits), newest.hits.iter().rev().map(|hit| hit.doc_id).collect::<Vec<_>>());
}

/// Keyword-only mode never reports meaning-only hits.
#[test]
fn lexical_mode_has_only_keyword_hits() {
    let (fx, keyword, _) = standard();
    let res = fx.search("invoice", SearchMode::Lexical, SortOrder::Relevance, 100, 0);
    assert!(res.hits.iter().all(|h| !h.is_meaning_only()));
    assert_eq!(res.total, keyword.len());
}

/// Pages of any size concatenate to the one big page, across the group
/// boundary, and the total counts both groups.
#[test]
fn paging_is_stable_across_the_group_boundary() {
    let (fx, keyword, meaning) = standard();
    let whole = ids(&fx.all("invoice").hits);
    assert_eq!(whole.len(), keyword.len() + meaning.len());
    for size in [1, 2, 3] {
        let mut joined = Vec::new();
        let mut offset = 0;
        loop {
            let page = fx.search("invoice", SearchMode::Hybrid, SortOrder::Relevance, size, offset);
            assert_eq!(page.total, keyword.len() + meaning.len(), "size {size} offset {offset}");
            if page.hits.is_empty() {
                break;
            }
            offset += page.hits.len();
            joined.extend(ids(&page.hits));
        }
        assert_eq!(joined, whole, "page size {size}");
    }
}

/// A word typed with a typo is reported with its original case and the
/// indexed word used; the typo still finds the message.
#[test]
fn a_typo_is_reported_with_its_correction() {
    let (fx, ..) = standard();
    let res = fx.search("Invoce", SearchMode::Lexical, SortOrder::Relevance, 100, 0);
    assert_eq!(res.corrections, vec![Correction { typed: "Invoce".into(), used: "invoice".into() }]);
    assert!(!res.hits.is_empty());
}

/// Of two words one edit away, the one of the same length (letters swapped
/// or mistyped) is reported, even when a shorter word is more common.
#[test]
fn a_swapped_letter_beats_a_dropped_letter() {
    let fx = Fixture::new(&[
        msg(1, "Progress test", ""),
        msg(2, "A set of notes", ""),
        msg(3, "Another set", ""),
        msg(4, "Set three", ""),
    ]);
    let res = fx.search("tset", SearchMode::Lexical, SortOrder::Relevance, 100, 0);
    assert_eq!(res.corrections, vec![Correction { typed: "tset".into(), used: "test".into() }]);
}

/// Exact words, words being typed, quoted words, operator values and
/// excluded words are never corrected.
#[test]
fn words_that_are_not_corrected_are_not_reported() {
    let (fx, ..) = standard();
    let corrections = |q: &str| fx.search(q, SearchMode::Lexical, SortOrder::Relevance, 100, 0).corrections;
    assert!(corrections("invoice").is_empty(), "exact word");
    assert!(corrections("invo").is_empty(), "word being typed completes");
    assert!(corrections("subject:invoce").is_empty(), "operator value");
    assert!(corrections("invoice -invoce").is_empty(), "excluded word");
}

/// Two typos give two pairs, in query order, without duplicates.
#[test]
fn two_typos_give_two_pairs_in_query_order() {
    let (fx, ..) = standard();
    let res = fx.search("reminder invoce reminder invoce", SearchMode::Lexical, SortOrder::Relevance, 100, 0);
    assert_eq!(res.corrections, vec![Correction { typed: "invoce".into(), used: "invoice".into() }]);
    let res = fx.search("remindr invoce", SearchMode::Lexical, SortOrder::Relevance, 100, 0);
    let pairs: Vec<(&str, &str)> = res.corrections.iter().map(|c| (c.typed.as_str(), c.used.as_str())).collect();
    assert_eq!(pairs, vec![("remindr", "reminder"), ("invoce", "invoice")]);
}

/// A quoted single word is searched literally: no hits, no correction.
#[test]
fn a_quoted_word_is_literal() {
    let (fx, ..) = standard();
    let quoted = fx.search("\"invoce\"", SearchMode::Lexical, SortOrder::Relevance, 100, 0);
    assert!(quoted.corrections.is_empty());
    assert!(quoted.hits.is_empty(), "no message contains the literal word");
    let plain = fx.search("invoce", SearchMode::Lexical, SortOrder::Relevance, 100, 0);
    assert!(!plain.hits.is_empty());
    assert_eq!(plain.corrections, vec![Correction { typed: "invoce".into(), used: "invoice".into() }]);
}

/// Semantic mode and queries without text report no corrections.
#[test]
fn no_corrections_without_the_keyword_retriever() {
    let (fx, ..) = standard();
    assert!(fx.search("invoce", SearchMode::Semantic, SortOrder::Relevance, 100, 0).corrections.is_empty());
    assert!(fx.search("before:2030", SearchMode::Hybrid, SortOrder::Relevance, 100, 0).corrections.is_empty());
}

/// Alike messages come newest first by relevance: equal in words and equal
/// in meaning, so both rankings put the newer first and the fused order
/// follows. A message that is also close in meaning still rises above word
/// matches that are not.
#[test]
fn the_newer_of_alike_messages_wins_and_meaning_still_lifts() {
    let body = "Your application is ready for collection of passport: VFS E-ICR counter.";
    let mut docs = vec![
        msg(1, "VFS Global Notification", body),
        msg(2, "VFS Global Notification", body),
        msg(3, "VFS Global Notification", body),
    ];
    docs.push(msg(10, "Weekly notes", "Nothing about visas here."));
    let fx = Fixture::new(&docs);
    let hits = fx.all("vfs").hits;
    let keyword: Vec<DocId> = hits.iter().filter(|h| !h.is_meaning_only()).map(|h| h.doc_id).collect();
    assert_eq!(keyword, vec![3, 2, 1], "newest first among the equal matches");

    // Hybrid order is the fused one: for the standard corpus it differs from
    // the keyword-only order only by what meaning adds, never dropping a hit.
    let (standard, keyword, _) = standard();
    let hybrid: Vec<DocId> =
        standard.all("invoice").hits.iter().filter(|h| !h.is_meaning_only()).map(|h| h.doc_id).collect();
    let mut sorted = hybrid.clone();
    sorted.sort_unstable();
    let mut expected = keyword.clone();
    expected.sort_unstable();
    assert_eq!(sorted, expected);
    assert_eq!(hybrid[0], 1, "the hit found both ways leads");
}
