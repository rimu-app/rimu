//! A semantic candidate beyond the keyword list still counts as a keyword hit.

use shide_embed::{Embedder, HashEmbedder, VectorStore};
use shide_model::{Address, IndexDoc};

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
