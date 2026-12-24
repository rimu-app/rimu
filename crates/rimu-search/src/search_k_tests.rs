//! A semantic candidate beyond the keyword list still counts as a keyword hit.

use rimu_embed::{Embedder, HashEmbedder, VectorStore};
use rimu_model::{Address, IndexDoc};

use super::*;
use crate::parse_query;

/// Five messages all matching `invoice` both ways, with a keyword depth of
/// one: the four that the keyword list does not hold are found as semantic
/// candidates and must be recognised as keyword hits by the membership check.
#[test]
fn semantic_candidates_beyond_the_keyword_list_are_keyword_hits() {
    let tmp = tempfile::tempdir().unwrap();
    let index = SearchIndex::open(&tmp.path().join("index")).unwrap();
    for id in 1..=5u64 {
        let doc = IndexDoc {
            doc_id: id,
            account: "a@example.com".into(),
            date: Some(1_700_000_000 + id as i64),
            subject: "invoice".into(),
            from: vec![Address { name: None, email: Some("x@example.com".into()) }],
            to: Vec::new(),
            cc: Vec::new(),
            bcc: Vec::new(),
            size: 0,
            body: String::new(),
            attachments: Vec::new(),
        };
        index.add(&doc).unwrap();
    }
    index.commit().unwrap();
    let embedder = HashEmbedder::new(8);
    let mut store = VectorStore::open(&tmp.path().join("vectors"), "hash", 8).unwrap();
    crate::embed_missing(&index, &embedder, &mut store, &|_, _| {}, &std::sync::atomic::AtomicBool::new(false), None)
        .unwrap();
    let sem = Some((&embedder as &dyn Embedder, &store));

    let opts = SearchOptions { limit: 1, ..SearchOptions::default() };
    let res = index.search_inner(&parse_query("invoice"), None, sem, &opts, 1).unwrap();
    assert_eq!(res.total, 5, "no candidate is counted as meaning-only");
    assert!(!res.hits[0].is_meaning_only());
    // Over the whole list: every hit is a keyword hit, found both ways.
    let opts = SearchOptions { limit: 1, offset: 4, ..SearchOptions::default() };
    let res = index.search_inner(&parse_query("invoice"), None, sem, &opts, 1).unwrap();
    assert_eq!(res.hits.len(), 1);
    assert!(!res.hits[0].is_meaning_only());
    assert_eq!(res.hits[0].matched.len(), 2);
}

/// Near ties are found from the best score of a run, not on a fixed grid:
/// two scores 3% apart are one run wherever they fall, and the newer wins.
#[test]
fn near_ties_do_not_depend_on_where_the_scores_fall() {
    let addr = DocAddress::new(0, 0);
    // (id, score, date): 1 and 2 are 3% apart, 3 is clearly worse, 4 and 5 tie exactly.
    let mut hits: Vec<Retrieved> =
        vec![(1, addr, 2.10, 100), (2, addr, 2.04, 900), (3, addr, 1.50, 999), (4, addr, 1.0, 5), (5, addr, 1.0, 7)];
    prefer_recent_among_near_ties(&mut hits, NearTie::Keyword);
    assert_eq!(hits.iter().map(|h| h.0).collect::<Vec<_>>(), vec![2, 1, 3, 5, 4]);

    // A slow slide of small steps is not one run: each run is measured from its best score.
    let mut slide: Vec<Retrieved> = (0..10).map(|i| (i as u64, addr, 2.0 * 0.95f32.powi(i), i as i64)).collect();
    prefer_recent_among_near_ties(&mut slide, NearTie::Keyword);
    assert_eq!(slide.first().map(|h| h.0), Some(1), "only the scores within the ratio of the best join it");
    assert_eq!(slide.last().map(|h| h.0), Some(8), "the last run is 8 and 9, newer first");

    // Similarities: within 0.01 of the run's best is a near tie.
    let mut close: Vec<Retrieved> = vec![(1, addr, 0.812, 100), (2, addr, 0.806, 900), (3, addr, 0.79, 999)];
    prefer_recent_among_near_ties(&mut close, NearTie::Meaning);
    assert_eq!(close.iter().map(|h| h.0).collect::<Vec<_>>(), vec![2, 1, 3]);
}
